// kernel.cuh - Ember's CUDA path tracer: two-level BVH, triangles + spheres, motion blur, thin-lens
// hexagonal bokeh, procedural materials, and many-light sampling (resampled importance sampling over a
// global power alias table mixed with a spatial near-light grid).
//
// renderKernel<Scene> is a template over the Scene's device hooks, all optional static __device__
// members of the Scene type (the kernel skips a hook the Scene does not have):
//   V3   environment(Ray r, float time, bool countEmit)   what a ray that leaves the geometry sees
//   void pattern(int id, const Mat& M, int mat, Surf& s, bool tri, const M34& F, float time)
//                                                         the Scene's Patterns (ids from P_SCENE up)
//   V3   shadowTint(int mat, const Mat& M, float u, float v, V3 tr)
//                                                         a shadow ray's tint through a see-through
//                                                         surface (M_THIN or MF_SEETHRU) of a Scene
//                                                         Pattern, e.g. where it is opaque (u, v: its uv)
//   void surface(Surf& s, Rnd& R)                         last say on a hit before it is lit
// A Scene that loads an Environment map (Model::envMap) can read it in `environment` with
//   V3   envRadiance(V3 dir)   the map's radiance along world direction dir (times its scale; 0 if no map or --lights drops it)
// With a map and no `environment` hook, rays that miss see the map.  With the hook, the hook wins what a ray sees;
// the map still lights the Scene (it is a light, sampled like the others), so a hook that wants to show the map as
// well adds envRadiance(r.d) only when countEmit is true, exactly as for any light that is sampled directly.
// The Scene's parameters are a block it defines (at most sizeof(Params::scene) bytes), uploaded with
// Params; the hooks read them with sceneParams<S>().
#pragma once
#include <type_traits>
#include "types.h"

#define PI 3.14159265f
#define INF 1e30f

struct LightGrid { V3 lo; float cell; int nx, ny, nz, K; const int* idx; const int* cnt; const unsigned* mask; int maskWords; };
#ifdef __CUDACC__
__constant__ Params P;
__constant__ LightGrid G;
__device__ unsigned int emberNaNSamples;   // samples whose NaN radiance was zeroed this frame (read by run.h after the passes)
#else
inline Params P;
inline LightGrid G;
inline unsigned int emberNaNSamples = 0;
#endif

// ------------------------------------------------------------------ random numbers / noise
struct Rnd { unsigned s; __device__ float f() { s = s * 747796405u + 2891336453u; unsigned w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; w = (w >> 22u) ^ w; return float(w >> 8) * (1.0f / 16777216.0f); } };
HD unsigned hcell(int x, int y, int z) { return pcg(unsigned(x) * 73856093u ^ pcg(unsigned(y) * 19349663u ^ pcg(unsigned(z) * 83492791u))); }
__device__ float vnoise(V3 p) {
  float ix = floorf(p.x), iy = floorf(p.y), iz = floorf(p.z);
  float fx = p.x - ix, fy = p.y - iy, fz = p.z - iz;
  fx = fx * fx * (3 - 2 * fx); fy = fy * fy * (3 - 2 * fy); fz = fz * fz * (3 - 2 * fz);
  int x = (int)ix, y = (int)iy, z = (int)iz;
  auto h = [&](int a, int b, int c) { return float(hcell(x + a, y + b, z + c) >> 8) * (1.0f / 16777216.0f); };
  float a = lerpf(lerpf(h(0, 0, 0), h(1, 0, 0), fx), lerpf(h(0, 1, 0), h(1, 1, 0), fx), fy);
  float b = lerpf(lerpf(h(0, 0, 1), h(1, 0, 1), fx), lerpf(h(0, 1, 1), h(1, 1, 1), fx), fy);
  return lerpf(a, b, fz);
}
__device__ float fbm(V3 p, int oct) {
  float s = 0, a = 0.5f;
  for (int i = 0; i < oct; i++) { s += a * vnoise(p); p = p * 2.03f + v3(17.1f, 3.7f, 9.2f); a *= 0.5f; }
  return s;
}

// ------------------------------------------------------------------ intersection
struct Ray { V3 o, d; };
struct Hit { float t; int inst, prim; float u, v; bool pass; };   // pass: a shadow ray went through a see-through surface
struct Surf;
// which of the Scene's optional hooks exist
#define EMBER_HOOK(name, ...) \
  template <class S, class = void> struct has_##name : std::false_type {}; \
  template <class S> struct has_##name<S, std::void_t<decltype(S::name(__VA_ARGS__))>> : std::true_type {};
EMBER_HOOK(environment, std::declval<Ray>(), 0.f, true)
EMBER_HOOK(pattern, 0, std::declval<const Mat&>(), 0, std::declval<Surf&>(), true, std::declval<const M34&>(), 0.f)
EMBER_HOOK(shadowTint, 0, std::declval<const Mat&>(), 0.f, 0.f, V3())
EMBER_HOOK(surface, std::declval<Surf&>(), std::declval<Rnd&>())
#undef EMBER_HOOK
template <class S> __device__ __forceinline__ const S& sceneParams() { return *reinterpret_cast<const S*>(P.scene); }

__device__ __forceinline__ bool triHit(const Tri& T, V3 o, V3 d, float tmax, float& t, float& u, float& v) {
  V3 p = cross(d, T.e2);
  float det = dot(T.e1, p);
  if (fabsf(det) < 1e-14f) return false;
  float inv = 1.0f / det;
  V3 s = o - T.v0;
  u = dot(s, p) * inv;
  if (u < 0 || u > 1) return false;
  V3 q = cross(s, T.e1);
  v = dot(d, q) * inv;
  if (v < 0 || u + v > 1) return false;
  t = dot(T.e2, q) * inv;
  return t > 1e-5f && t < tmax;
}
__device__ __forceinline__ bool sphHit(const Sph& S, V3 o, V3 d, float tmax, float& t) {
  V3 oc = o - S.c;
  float a = dot(d, d), b = dot(oc, d), c = dot(oc, oc) - S.r * S.r;
  float disc = b * b - a * c;
  if (disc < 0) return false;
  float sq = sqrtf(disc);
  float t0 = (-b - sq) / a, t1 = (-b + sq) / a;
  t = t0 > 1e-5f ? t0 : t1;
  return t > 1e-5f && t < tmax;
}
__device__ __forceinline__ void instMats(const Inst& I, float time, M34& F, M34& Iv) {
  // f0/f1 are the poses at shutter open/close: blend by the fraction of the shutter, not by absolute time
  if (I.flags & 1) { float u = P.shutter > 0 ? fminf(fmaxf((time - P.time0) / P.shutter, 0.f), 1.f) : 0.f; F = mlerp(I.f0, I.f1, u); Iv = mlerp(I.i0, I.i1, u); }
  else { F = I.f0; Iv = I.i0; }
}
// ---- 4-wide BVH traversal. A stack entry is a node index (>= 0) or a leaf reference (< 0, leafRef).
#define BLAS_STACK 64
#define TLAS_STACK 64
// entry distance of one child box, or INF on a miss. nod = -o * id, so each slab is one fma
__device__ __forceinline__ float slab(float lx, float hx, float ly, float hy, float lz, float hz, V3 id, V3 nod, float tmax) {
  const float t0x = fmaf(lx, id.x, nod.x), t1x = fmaf(hx, id.x, nod.x);
  const float t0y = fmaf(ly, id.y, nod.y), t1y = fmaf(hy, id.y, nod.y);
  const float t0z = fmaf(lz, id.z, nod.z), t1z = fmaf(hz, id.z, nod.z);
  const float a = fmaxf(fmaxf(fminf(t0x, t1x), fminf(t0y, t1y)), fmaxf(fminf(t0z, t1z), 1e-5f));
  const float b = fminf(fminf(fmaxf(t0x, t1x), fmaxf(t0y, t1y)), fminf(fmaxf(t0z, t1z), tmax));
  return a <= b ? a : INF;
}
#define CSWAP(i, j) if (t##j < t##i) { float tt = t##i; t##i = t##j; t##j = tt; int cc = c##i; c##i = c##j; c##j = cc; }
// test the four children of node `ni` and descend: the nearest hit child (closest-hit mode sorts them;
// shadow rays take any order) becomes `cur`, the others go on the stack, nearest on top.
// Returns false when no child is hit (the caller pops).
template <int MODE>
__device__ __forceinline__ bool visit4(const Node4* nodes, int ni, V3 id, V3 nod, float tmax, int* stack, int& sp, int& cur) {
  const float4* q = reinterpret_cast<const float4*>(nodes + ni);
  const float4 lx = __ldg(q), hx = __ldg(q + 1), ly = __ldg(q + 2), hy = __ldg(q + 3), lz = __ldg(q + 4), hz = __ldg(q + 5);
  const int4 ch = __ldg(reinterpret_cast<const int4*>(q + 6));
  int c0 = ch.x, c1 = ch.y, c2 = ch.z, c3 = ch.w;
  float t0 = c0 != N4_EMPTY ? slab(lx.x, hx.x, ly.x, hy.x, lz.x, hz.x, id, nod, tmax) : INF;
  float t1 = c1 != N4_EMPTY ? slab(lx.y, hx.y, ly.y, hy.y, lz.y, hz.y, id, nod, tmax) : INF;
  float t2 = c2 != N4_EMPTY ? slab(lx.z, hx.z, ly.z, hy.z, lz.z, hz.z, id, nod, tmax) : INF;
  float t3 = c3 != N4_EMPTY ? slab(lx.w, hx.w, ly.w, hy.w, lz.w, hz.w, id, nod, tmax) : INF;
  if (MODE == 0) { CSWAP(0, 1) CSWAP(2, 3) CSWAP(0, 2) CSWAP(1, 3) CSWAP(1, 2) }
  bool have = false;
  // farthest first: the last child taken is the nearest, and it is visited next
  if (t3 < INF) { cur = c3; have = true; }
  if (t2 < INF) { if (have) stack[sp++] = cur; cur = c2; have = true; }
  if (t1 < INF) { if (have) stack[sp++] = cur; cur = c1; have = true; }
  if (t0 < INF) { if (have) stack[sp++] = cur; cur = c0; have = true; }
  return have;
}
#undef CSWAP
__device__ __forceinline__ V3 safeInv(V3 d) {
  return v3(1.0f / (fabsf(d.x) > 1e-12f ? d.x : 1e-12f), 1.0f / (fabsf(d.y) > 1e-12f ? d.y : 1e-12f), 1.0f / (fabsf(d.z) > 1e-12f ? d.z : 1e-12f));
}
__device__ __forceinline__ Tri loadTri(int i) {
  const float4* q = reinterpret_cast<const float4*>(P.tris + i);
  const float4 a = __ldg(q), b = __ldg(q + 1), c = __ldg(q + 2);
  Tri T; T.v0 = v3(a.x, a.y, a.z); T.flags = __float_as_int(a.w); T.e1 = v3(b.x, b.y, b.z); T.e2 = v3(c.x, c.y, c.z); T.pad1 = T.pad2 = 0;
  return T;
}
// traverse one BLAS in object space. mode 0: closest hit; mode 1: shadow (returns transmittance in T)
template <int MODE, class SC>
__device__ bool traceBlas(int bi, V3 o, V3 d, float& tmax, Hit& h, int inst, V3& T) {
  const Blas B = P.blas[bi];
  const V3 id = safeInv(d), nod = v3(-o.x * id.x, -o.y * id.y, -o.z * id.z);
  int stack[BLAS_STACK]; int sp = 0; int cur = B.node; bool any = false;
  while (true) {
    if (cur >= 0) {
      if (visit4<MODE>(P.nodes, cur, id, nod, tmax, stack, sp, cur)) continue;
    } else {
      const int e = ~cur, first = e >> 4, count = (e & 15) + 1;
      for (int pi = first; pi < first + count; pi++) {
        float t, u = 0, v = 0; bool hit; int flags = TF_SHADOW_PASS;
        if (B.type == 0) { const Tri tr = loadTri(pi); flags = tr.flags; hit = triHit(tr, o, d, tmax, t, u, v); }
        else hit = sphHit(P.sphs[pi], o, d, tmax, t);
        if (!hit) continue;
        if (MODE == 0) { tmax = t; h.t = t; h.inst = inst; h.prim = pi; h.u = u; h.v = v; any = true; }
        else {
          if (!(flags & TF_SHADOW_PASS)) { T = v3(0); return true; }   // its material cannot pass a shadow ray
          int m = B.type == 0 ? P.tris_s[pi].mat : P.sphs[pi].mat;
          const Mat& M = P.mats[m];
          // what a shadow ray may pass (the triangle flag is set from the same rule, run.h mayPassShadow): an additive
          // emitter freely; a thin pane (M_THIN) or any material marked MF_SEETHRU, tinted by b, and by the Scene's
          // shadowTint() where its Pattern blocks part of the surface; every other surface is opaque
          if (M.type == M_ADDITIVE) continue;
          if (M.type == M_THIN || (M.flags & MF_SEETHRU)) {
            V3 tr = M.b;
            if constexpr (has_shadowTint<SC>::value)
              if (M.pattern >= P_SCENE && B.type == 0) {   // the Scene's own pattern may block some of it
                const TriS& S = P.tris_s[pi]; float w = 1 - u - v;
                tr = SC::shadowTint(m, M, S.u0 * w + S.u1 * u + S.u2 * v, S.v0 * w + S.v1 * u + S.v2 * v, tr);
              }
            h.pass = true; T = T * tr; if (maxc(T) < 0.02f) return true; continue;
          }
          if (B.type == 1 && pi == h.prim) continue;  // the light's own sphere
          T = v3(0); return true;
        }
      }
    }
    if (sp == 0) break;
    cur = stack[--sp];
  }
  return any;
}
// the inverse transform of an instance at `time` (object space from world space)
__device__ __forceinline__ M34 instInv(const Inst& I, float time) {
  if (I.flags & 1) { float u = P.shutter > 0 ? fminf(fmaxf((time - P.time0) / P.shutter, 0.f), 1.f) : 0.f; return mlerp(I.i0, I.i1, u); }
  return I.i0;
}
template <int MODE, class SC>
__device__ bool traceAll(Ray r, float time, float tmax, Hit& h, V3& T) {
  const V3 id = safeInv(r.d), nod = v3(-r.o.x * id.x, -r.o.y * id.y, -r.o.z * id.z);
  int stack[TLAS_STACK]; int sp = 0; int cur = 0; bool any = false;
  while (true) {
    if (cur >= 0) {
      if (visit4<MODE>(P.tlas, cur, id, nod, tmax, stack, sp, cur)) continue;
    } else {
      const int e = ~cur, first = e >> 4, count = (e & 15) + 1;
      for (int k = first; k < first + count; k++) {
        const int ii = P.tlasIdx[k];
        const Inst& I = P.inst[ii];
        const M34 Iv = instInv(I, time);
        V3 o = xfP(Iv, r.o), d = xfV(Iv, r.d);
        if (traceBlas<MODE, SC>(I.blas, o, d, tmax, h, ii, T)) { any = true; if (MODE == 1 && maxc(T) <= 0) return true; }
      }
    }
    if (sp == 0) break;
    cur = stack[--sp];
  }
  return any;
}
template <class SC> __device__ __forceinline__ bool trace(Ray r, float time, Hit& h) { V3 T; h.t = INF; return traceAll<0, SC>(r, time, INF, h, T); }
// shadow: returns transmittance; skipPrim = sphere prim of the target light (or -1).  seeThru: the ray went through
// a thin pane or an MF_SEETHRU surface, which a path's scattered ray does not (or not with that weight) pass straight
template <class SC> __device__ __forceinline__ V3 shadow(Ray r, float time, float tmax, int skipPrim, bool& seeThru) {
  Hit h; h.prim = skipPrim; h.pass = false; V3 T = v3(1);
  traceAll<1, SC>(r, time, tmax, h, T);
  seeThru = h.pass;
  return T;
}
template <class SC> __device__ __forceinline__ V3 shadow(Ray r, float time, float tmax, int skipPrim) { bool st; return shadow<SC>(r, time, tmax, skipPrim, st); }

// ------------------------------------------------------------------ surfaces
struct Surf {
  V3 p, ng, n, po, no, alb, trans, em; float rough, ior; int type, light, prim, inst; bool front, nee; float u, v;
};
// face coordinates for a flat pattern: the two object-space axes across the dominant axis of the normal
__device__ __forceinline__ void faceUV(V3 po, V3 no, float& fu, float& fv) {
  V3 an = v3(fabsf(no.x), fabsf(no.y), fabsf(no.z));
  if (an.y >= an.x && an.y >= an.z) { fu = po.x; fv = po.z; } else if (an.x >= an.z) { fu = po.z; fv = po.y; } else { fu = po.x; fv = po.y; }
}
template <class SC>
__device__ void getSurf(const Hit& h, Ray r, float time, Surf& s) {
  const Inst& I = P.inst[h.inst];
  M34 F, Iv; instMats(I, time, F, Iv);
  const Blas B = P.blas[I.blas];
  s.p = r.o + r.d * h.t; s.prim = h.prim; s.inst = h.inst;
  V3 ro = xfP(Iv, r.o), rd = xfV(Iv, r.d);
  s.po = ro + rd * h.t;
  int m;
  if (B.type == 0) {
    const Tri T = P.tris[h.prim]; const TriS S = P.tris_s[h.prim];
    V3 gn = cross(T.e1, T.e2);
    float w = 1 - h.u - h.v;
    V3 sn = S.n0 * w + S.n1 * h.u + S.n2 * h.v;
    s.no = norm(sn);
    s.u = S.u0 * w + S.u1 * h.u + S.u2 * h.v; s.v = S.v0 * w + S.v1 * h.u + S.v2 * h.v;
    s.ng = norm(xfV(F, gn)); s.n = norm(xfV(F, sn));
    m = S.mat; s.light = -1;
  } else {
    const Sph S = P.sphs[h.prim];
    V3 on = norm(s.po - S.c);
    s.no = on; s.u = atan2f(on.z, on.x) * (0.5f / PI) + 0.5f; s.v = on.y * 0.5f + 0.5f;
    s.ng = norm(xfV(F, on)); s.n = s.ng;
    m = S.mat; s.light = S.light;
  }
  const Mat M = P.mats[m];
  s.type = M.type; s.alb = M.a; s.trans = M.b; s.em = M.e; s.rough = M.rough; s.ior = M.ior; s.nee = M.flags & MF_NEE;
  s.front = dot(s.ng, r.d) < 0;
  if (s.type != M_GLASS) {  // two-sided: face the viewer (the shading normal is made to face it after the patterns)
    if (!s.front) { s.ng = -s.ng; s.n = -s.n; }
    if (dot(s.n, s.ng) < 0) s.n = s.ng;
  }
  // ---- procedural patterns (object space)
  V3 po = s.po, no = s.no;
  float fu, fv; faceUV(po, no, fu, fv);
  switch (M.pattern) {
    case P_PLANKS: {  // boards of width p0 and length p1 along x
      float pw = M.p0; float row = floorf(po.z / pw); float off = h01(unsigned(row + 1000)) * 1.7f;
      float L = M.p1; float col = floorf((po.x + off) / L);
      unsigned id = hcell((int)row, (int)col, 3);
      float gz = fract(po.z / pw), gx = fract((po.x + off) / L);
      float gap = smooth(0.0f, 0.012f, gz) * smooth(1.0f, 0.988f, gz) * smooth(0.0f, 0.002f, gx) * smooth(1.0f, 0.998f, gx);
      float grain = fbm(v3(po.x * 3.0f, po.z * 90.0f + h01(id) * 50, 0.3f), 4);
      float tone = 0.75f + 0.5f * h01(id ^ 77u);
      s.alb = lerp(M.a, M.b, grain) * tone * (0.25f + 0.75f * gap);
      s.rough = 0.22f + 0.25f * fbm(po * 13.0f, 2);
      break; }
    case P_STRIPES: {
      float st = fract((fu + fv) / M.p0);
      float k = smooth(0.48f, 0.5f, st) * smooth(1.0f, 0.98f, st);
      s.alb = lerp(M.a, M.b, k);
      break; }
    case P_DOTS: {
      V3 q = po / M.p0; V3 c = v3(floorf(q.x) + 0.5f, floorf(q.y) + 0.5f, floorf(q.z) + 0.5f);
      float dd = len(q - c);
      s.alb = lerp(M.a, M.b, smooth(0.32f, 0.28f, dd));
      break; }
    case P_IMAGE: {  // bilinear sRGB texture lookup; v = 1 is the top row
      int t = (int)M.p0, W = P.texW[t], H = P.texH[t];
      const uchar4* d = P.texData + P.texOff[t];
      float x = fminf(fmaxf(s.u, 0.f), 1.f) * W - 0.5f, y = (1 - fminf(fmaxf(s.v, 0.f), 1.f)) * H - 0.5f;
      int x0 = max(0, min(W - 1, (int)floorf(x))), y0 = max(0, min(H - 1, (int)floorf(y)));
      int x1 = min(W - 1, x0 + 1), y1 = min(H - 1, y0 + 1);
      float fx = fminf(fmaxf(x - x0, 0.f), 1.f), fy = fminf(fmaxf(y - y0, 0.f), 1.f);
      auto lin = [](uchar4 q) { auto c = [](unsigned char b) { float v = b / 255.0f; return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }; return v3(c(q.x), c(q.y), c(q.z)); };
      V3 c = lerp(lerp(lin(d[y0 * W + x0]), lin(d[y0 * W + x1]), fx), lerp(lin(d[y1 * W + x0]), lin(d[y1 * W + x1]), fx), fy);
      s.alb = c * (M.p4 > 0.0f ? M.p4 : 1.0f);   // p4: brightness scale (below 1 keeps painted whites from reading as light sources); 0 (unset): 1
      break; }
    case P_CHECK: {
      int a = (int)floorf(fu / M.p0) + (int)floorf(fv / M.p0);
      s.alb = (a & 1) ? M.a : M.b;
      break; }
    case P_BRICK: {
      float bh = 0.065f, bw = 0.21f; float y = po.y; float row = floorf(y / bh);
      float x = (fabsf(no.x) > 0.5f ? po.z : po.x) + (fmodf(row, 2.0f) != 0 ? bw * 0.5f : 0);
      float col = floorf(x / bw);
      float fy = fract(y / bh), fx = fract(x / bw);
      float mortar = smooth(0.0f, 0.08f, fy) * smooth(1.0f, 0.92f, fy) * smooth(0.0f, 0.03f, fx) * smooth(1.0f, 0.97f, fx);
      unsigned id = hcell((int)row, (int)col, 5);
      V3 bc = M.a * (0.65f + 0.6f * h01(id)) * (0.8f + 0.4f * fbm(po * 25.0f, 3));
      s.alb = lerp(v3(0.32f, 0.3f, 0.27f), bc, mortar);
      s.rough = 0.8f;
      break; }
    case P_BARK: {
      float n1 = fbm(v3(po.x * 60, po.y * 15, po.z * 60), 3);
      s.alb = M.a * (0.6f + 0.8f * n1);
      break; }
    case P_WOOD: {
      float g = fbm(v3(po.x * 4.0f + po.z * 4.0f, po.y * 60.0f, po.z * 3.0f), 4);
      float rings = fract(g * 8.0f);
      s.alb = lerp(M.a, M.b, smooth(0.2f, 0.8f, rings) * 0.7f + g * 0.3f);
      break; }
    default:
      if constexpr (has_pattern<SC>::value) if (M.pattern >= P_SCENE) SC::pattern(M.pattern, M, m, s, B.type == 0, F, time);
      break;
  }
  // ---- the eye must be in front of the shading normal. Interpolated normals near a silhouette or
  // across a smoothed edge, and bump patterns, can face away from it; the BSDFs divide by the view
  // cosine, so such a normal turns a surface into a blown-out glint. Blend the normal towards the
  // geometric one (which faces the eye) just far enough: (1-t) n + t ng has view cosine eps before
  // normalising, and at least eps after, since the blend is no longer than 1. Seen at a grazing
  // angle (dot(ng, wo) < eps) the blend ends at ng itself. The old rule added a fixed multiple of ng
  // instead, which fell short at grazing angles (thin bright specks on a bumpy or glossy surface).
  if (s.type != M_GLASS) {
    if (dot(s.n, s.ng) < 0) s.n = s.ng;   // bump patterns may also tip it below the surface
    const float eps = 0.03f;
    V3 wo = -r.d; float dn = dot(s.n, wo);
    if (dn < eps) {
      float dg = dot(s.ng, wo), t = fminf(1.0f, (eps - dn) / fmaxf(dg - dn, 1e-6f));
      s.n = norm(s.n * (1 - t) + s.ng * t);
    }
  }
}

// ------------------------------------------------------------------ BSDF helpers
__device__ __forceinline__ float schlick(float c, float f0) { float m = 1 - c; float m2 = m * m; return f0 + (1 - f0) * m2 * m2 * m; }
__device__ __forceinline__ V3 schlick3(float c, V3 f0) { float m = 1 - c; float m2 = m * m; float k = m2 * m2 * m; return f0 + (v3(1) - f0) * k; }
__device__ float fresnelD(float ci, float eta) {  // dielectric, eta = n_t / n_i
  float s2 = (1 - ci * ci) / (eta * eta);
  if (s2 >= 1) return 1;
  float ct = sqrtf(1 - s2);
  float rs = (ci - eta * ct) / (ci + eta * ct), rp = (eta * ci - ct) / (eta * ci + ct);
  return 0.5f * (rs * rs + rp * rp);
}
__device__ __forceinline__ float ggxD(float nh, float a2) { float d = nh * nh * (a2 - 1) + 1; return a2 / (PI * d * d); }
__device__ __forceinline__ float ggxL(float c, float a2) { float c2 = c * c; float t2 = (1 - c2) / fmaxf(c2, 1e-7f); return 0.5f * (-1 + sqrtf(1 + a2 * t2)); }
__device__ V3 ggxSample(V3 wo, float a, float u1, float u2) {  // Heitz VNDF, local frame
  V3 Vh = norm(v3(a * wo.x, a * wo.y, wo.z));
  float l2 = Vh.x * Vh.x + Vh.y * Vh.y;
  V3 T1 = l2 > 0 ? v3(-Vh.y, Vh.x, 0) / sqrtf(l2) : v3(1, 0, 0);
  V3 T2 = cross(Vh, T1);
  float r = sqrtf(u1), phi = 2 * PI * u2;
  float t1 = r * cosf(phi), t2 = r * sinf(phi);
  float s = 0.5f * (1 + Vh.z);
  t2 = (1 - s) * sqrtf(fmaxf(0.f, 1 - t1 * t1)) + s * t2;
  V3 Nh = T1 * t1 + T2 * t2 + Vh * sqrtf(fmaxf(0.f, 1 - t1 * t1 - t2 * t2));
  return norm(v3(a * Nh.x, a * Nh.y, fmaxf(1e-6f, Nh.z)));
}
struct Frame { V3 t, b, n; __device__ V3 to(V3 v) const { return v3(dot(v, t), dot(v, b), dot(v, n)); } __device__ V3 from(V3 v) const { return t * v.x + b * v.y + n * v.z; } };
__device__ __forceinline__ Frame mkFrame(V3 n) { Frame f; f.n = n; basis(n, f.t, f.b); return f; }

__device__ __forceinline__ float alphaOf(float rough) { return fmaxf(rough * rough, 0.002f); }
// evaluate f * |cos_i| for non-delta materials; also returns pdf of the BSDF sampler
__device__ V3 bsdfEval(const Surf& s, V3 wo, V3 wi, float& pdf) {
  Frame F = mkFrame(s.n);
  V3 o = F.to(wo), i = F.to(wi);
  pdf = 0;
  if (s.type == M_TRANSLUCENT) {
    float pr = lum(s.alb) / fmaxf(lum(s.alb) + lum(s.trans), 1e-6f);
    if (i.z > 0) { pdf = pr * i.z / PI; return s.alb * (i.z / PI); }
    pdf = (1 - pr) * (-i.z) / PI; return s.trans * (-i.z / PI);
  }
  if (i.z <= 0 || dot(wi, s.ng) <= 0) return v3(0);
  if (o.z <= 0) return v3(0);   // eye behind the shading normal: getSurf prevents this; never divide by a clamped cosine
  if (s.type == M_DIFFUSE || s.type == M_VELVET || s.type == M_THIN) {
    pdf = i.z / PI;
    V3 f = s.alb * (i.z / PI);
    if (s.type == M_VELVET) { float k = 1 - o.z; f = f * (0.75f + 1.6f * k * k * k); }
    return f;
  }
  float a = alphaOf(s.rough), a2 = a * a;
  V3 h = norm(o + i);
  float D = ggxD(h.z, a2), Lo = ggxL(o.z, a2), Li = ggxL(i.z, a2);
  float G2 = 1 / (1 + Lo + Li), G1 = 1 / (1 + Lo);
  float specPdf = G1 * D / (4 * fmaxf(o.z, 1e-6f));
  float oh = fmaxf(dot(o, h), 0.f);
  if (s.type == M_METAL) {
    V3 Fr = schlick3(oh, s.alb);
    pdf = specPdf;
    return Fr * (D * G2 / (4 * fmaxf(o.z, 1e-6f)));
  }
  // plastic: dielectric coat over diffuse
  float Fr = schlick(oh, 0.04f);
  float ps = clampf(schlick(o.z, 0.04f) * 2.0f + 0.1f, 0.1f, 0.9f);
  pdf = ps * specPdf + (1 - ps) * i.z / PI;
  float Fo = schlick(o.z, 0.04f);
  return v3(Fr * D * G2 / (4 * fmaxf(o.z, 1e-6f))) + s.alb * ((1 - Fo) * i.z / PI);
}
// deterministic Fresnel reflection & transmission directions for M_GLASS (returns true if both branches exist)
__device__ __forceinline__ bool glassSplit(const Surf& s, V3 wo, V3& wiR, V3& wiT, float& Fr) {
  V3 ng = s.front ? s.ng : -s.ng;
  V3 n  = s.front ? s.n  : -s.n;
  if (dot(n, ng) < 0) n = ng;
  float ci = dot(wo, n);
  if (ci < 1e-3f) {
    float dg = dot(wo, ng), t = fminf(1.0f, (1e-3f - ci) / fmaxf(dg - ci, 1e-6f));
    n = norm(n * (1.0f - t) + ng * t);
    ci = fmaxf(dot(wo, n), 1e-4f);
  }
  float eta = s.front ? s.ior : 1.0f / s.ior;
  Fr = fresnelD(ci, eta);
  wiR = n * (2 * ci) - wo;
  if (dot(wiR, ng) <= 0) wiR = norm(wiR + ng * (0.01f - dot(wiR, ng)) * 2.0f);
  if (Fr >= 0.9999f) { wiT = wiR; return false; }
  float e = 1.0f / eta;
  float ct = sqrtf(fmaxf(0.f, 1 - e * e * (1 - ci * ci)));
  wiT = norm(-wo * e + n * (e * ci - ct));
  if (dot(wiT, ng) >= 0) {
    float cg = fmaxf(dot(wo, ng), 1e-4f);
    float ctg = sqrtf(fmaxf(0.f, 1 - e * e * (1 - cg * cg)));
    wiT = norm(-wo * e + ng * (e * cg - ctg));
  }
  return Fr > 1e-4f;
}
// sample a direction; returns weight = f*cos/pdf. delta set for perfectly specular events.  pdfOut: the pdf (per
// unit solid angle) of the direction, as bsdfEval gives it (0 for a delta event or no sample)
__device__ V3 bsdfSample(const Surf& s, V3 wo, Rnd& R, V3& wi, bool& delta, bool& transmit, float& pdfOut) {
  delta = false; transmit = false; pdfOut = 0;
  if (s.type == M_GLASS) {
    delta = true;
    V3 wiR, wiT; float Fr;
    glassSplit(s, wo, wiR, wiT, Fr);
    if (R.f() < Fr) { wi = wiR; return v3(1); }
    wi = wiT;
    transmit = true;
    return s.front ? s.trans : v3(1);
  }
  if (s.type == M_THIN) {
    delta = true;
    float ci = fabsf(dot(wo, s.ng));
    float Fr = fresnelD(ci, 1.5f);
    if (R.f() < Fr) { wi = s.ng * (2 * dot(wo, s.ng)) - wo; return v3(1); }
    wi = -wo; transmit = true; return s.trans;
  }
  if (s.type == M_METAL && s.rough < 0.07f) {
    delta = true;
    float c = dot(wo, s.n);
    wi = s.n * (2 * c) - wo;
    if (dot(wi, s.ng) <= 0) wi = norm(wi + s.ng * (0.01f - dot(wi, s.ng)) * 2.0f);
    return schlick3(fmaxf(c, 0.f), s.alb);
  }
  Frame F = mkFrame(s.n);
  V3 o = F.to(wo), i;
  if (s.type == M_TRANSLUCENT) {
    float pr = lum(s.alb) / fmaxf(lum(s.alb) + lum(s.trans), 1e-6f);
    float u1 = R.f(), u2 = R.f(), r = sqrtf(u1), ph = 2 * PI * u2;
    i = v3(r * cosf(ph), r * sinf(ph), sqrtf(fmaxf(0.f, 1 - u1)));
    if (R.f() < pr) { wi = F.from(i); pdfOut = pr * i.z / PI; return s.alb / pr; }
    pdfOut = (1 - pr) * i.z / PI;
    i.z = -i.z; wi = F.from(i); transmit = true; return s.trans / (1 - pr);
  }
  bool diffuse = (s.type == M_DIFFUSE || s.type == M_VELVET);
  float ps = 0;
  if (s.type == M_METAL) ps = 1;
  else if (s.type == M_PLASTIC) ps = clampf(schlick(o.z, 0.04f) * 2.0f + 0.1f, 0.1f, 0.9f);
  if (diffuse || R.f() >= ps) {
    float u1 = R.f(), u2 = R.f(), r = sqrtf(u1), ph = 2 * PI * u2;
    i = v3(r * cosf(ph), r * sinf(ph), sqrtf(fmaxf(0.f, 1 - u1)));
  } else {
    V3 h = ggxSample(o, alphaOf(s.rough), R.f(), R.f());
    i = h * (2 * dot(o, h)) - o;
  }
  wi = F.from(i);
  if (i.z <= 0 || dot(wi, s.ng) <= 0) return v3(0);
  float pdf;
  V3 f = bsdfEval(s, wo, wi, pdf);
  if (pdf <= 0) return v3(0);
  pdfOut = pdf;
  return f / pdf;
}
__device__ __forceinline__ V3 bsdfSample(const Surf& s, V3 wo, Rnd& R, V3& wi, bool& delta, bool& transmit) { float p; return bsdfSample(s, wo, R, wi, delta, transmit, p); }

// ------------------------------------------------------------------ haze
// A spot light's visible cone (a Haze, types.h): light scattered towards the camera by a thin haze inside the
// spot. Exact ray/cone interval (forward nappe, clipped at the first hit and at H.reach), then a jittered 10-sample
// integral of  sigma * I * spot(angle) * phase / dist^2, with Henyey-Greenstein forward scattering (g = 0.6)
// and dust drifting slowly (noise cells 2.6 cm across, 4 cm/s). Shadowing inside the beam is ignored.
__device__ __noinline__ V3 hazeSpot(Ray r, float tmax, Rnd& R, float time, const Haze& H) {
  const Light& L = P.lights[H.light];
  if (maxc(L.L) <= 0) return v3(0);
  V3 a = L.sdir, o = r.o - L.p, d = r.d;
  float c2 = L.cosOuter * L.cosOuter, da = dot(d, a), oa = dot(o, a);
  float t0 = 0, t1 = fminf(tmax, H.reach);
  if (fabsf(da) < 1e-6f) { if (oa <= 0) return v3(0); }
  else { float th = -oa / da; if (da > 0) t0 = fmaxf(t0, th); else t1 = fminf(t1, th); }
  if (t0 >= t1) return v3(0);
  float A = da * da - c2, B = 2 * (da * oa - c2 * dot(d, o)), C = oa * oa - c2 * dot(o, o);
  auto inside = [&](float t) { V3 x = o + d * t; float xa = dot(x, a); return xa > 0 && xa * xa >= c2 * dot(x, x); };
  float disc = B * B - 4 * A * C;
  if (fabsf(A) > 1e-9f && disc > 0) {   // the forward nappe is convex: keep the one candidate piece that is inside
    float sq = sqrtf(disc), r0 = (-B - sq) / (2 * A), r1 = (-B + sq) / (2 * A);
    if (r0 > r1) { float tt = r0; r0 = r1; r1 = tt; }
    float cand[3][2] = {{t0, fminf(t1, r0)}, {fmaxf(t0, r0), fminf(t1, r1)}, {fmaxf(t0, r1), t1}};
    bool found = false;
    for (int k = 0; k < 3 && !found; k++)
      if (cand[k][1] > cand[k][0] && inside(0.5f * (cand[k][0] + cand[k][1]))) { t0 = cand[k][0]; t1 = cand[k][1]; found = true; }
    if (!found) return v3(0);
  } else if (!inside(0.5f * (t0 + t1))) return v3(0);
  const int N = 10; const float g = 0.6f;
  float dt = (t1 - t0) / N, I = 3.14159265f * L.r * L.r;
  V3 acc = v3(0); float j = R.f();
  for (int i = 0; i < N; i++) {
    float t = t0 + (i + j) * dt;
    V3 x = o + d * t; float d2 = dot(x, x) + 1e-4f, dl = sqrtf(d2);
    float cosA = dot(x, a) / dl, spot = smooth(L.cosOuter, L.cosInner, cosA);
    // ct = cos(scattering angle): the light travels along x/dl and leaves towards the camera along -d,
    // so ct = 1 is straight through (camera looking into the light), where forward scattering peaks
    float ct = dot(x / dl, -d), ph = (1 - g * g) / (4 * 3.14159265f * powf(fmaxf(1 + g * g - 2 * g * ct, 1e-4f), 1.5f));
    V3 wp = r.o + r.d * t;
    float dust = 0.55f + 0.9f * vnoise(wp * 38.0f + v3(0, -time * 0.04f, time * 0.03f));
    acc += L.L * (I * spot * ph * dust / d2);
  }
  return acc * (H.sigma * dt);
}
// every hazed light's beam along a camera ray, each jittered with its own random number
__device__ __noinline__ V3 hazeAll(Ray r, float tmax, Rnd& R, float time) {
  V3 b = v3(0);
  for (int k = 0; k < P.nHaze; k++) b += hazeSpot(r, tmax, R, time, P.haze[k]);
  return b;
}
// ------------------------------------------------------------------ lights
// a light in proportion to its power, from one uniform number: its integer part picks a column of the
// alias table, its fraction chooses between the column's light and its alias
__device__ __forceinline__ int powerPick(float u) {
  const float x = u * P.nLights; const int i = min((int)x, P.nLights - 1);
  const float2 e = __ldg(reinterpret_cast<const float2*>(P.lightAlias + i));
  return x - i < e.x ? i : __float_as_int(e.y);
}
__device__ __forceinline__ float powerPdf(int i) { return __ldg(&P.lightAlias[i].pdf); }
// ---- the Environment map (Params::env, types.h).  Directions go to the map's frame by turning about y by -rot.
__device__ __forceinline__ V3 envToMap(V3 d) { return v3(P.env.cr * d.x - P.env.sr * d.z, d.y, P.env.sr * d.x + P.env.cr * d.z); }
__device__ __forceinline__ V3 envToWorld(V3 m) { return v3(P.env.cr * m.x + P.env.sr * m.z, m.y, -P.env.sr * m.x + P.env.cr * m.z); }
// radiance along world direction d: bilinear, wrapping across the seam (u) and clamped at the poles (v)
__device__ __noinline__ V3 envRadiance(V3 d) {
  const int W = P.env.W, H = P.env.H;
  if (W == 0) return v3(0);
  V3 m = envToMap(d);
  float x = (0.5f + atan2f(m.x, -m.z) * (0.5f / PI)) * W - 0.5f, y = acosf(clampf(m.y, -1.f, 1.f)) * (1.0f / PI) * H - 0.5f;
  float fx = floorf(x), fy = floorf(y); x -= fx; y -= fy;
  int x0 = ((int)fx % W + W) % W, x1 = (x0 + 1) % W, y0 = min(max((int)fy, 0), H - 1), y1 = min(max((int)fy + 1, 0), H - 1);
  auto t = [&](int i, int j) { float4 c = __ldg(P.env.rgb + j * W + i); return v3(c.x, c.y, c.z); };
  return lerp(lerp(t(x0, y0), t(x1, y0), x), lerp(t(x0, y1), t(x1, y1), x), y) * P.env.scale;
}
// a direction by luminance x sin(theta): a row from the column CDF, then a texel from the row's CDF, then a point
// inside the texel.  pdf is per unit solid angle: P(texel) * W * H / (2 pi^2 sin(theta)).  false: no usable sample
__device__ __noinline__ bool envSample(Rnd& R, V3& wi, float& pdf, V3& Le) {
  const int W = P.env.W, H = P.env.H;
  float u1 = R.f(), u2 = R.f();
  if (P.env.uniform) {
    float ct = 1 - 2 * u1, st = sqrtf(fmaxf(0.f, 1 - ct * ct)), ph = 2 * PI * u2;
    wi = v3(st * cosf(ph), ct, st * sinf(ph)); pdf = 1.0f / (4 * PI); Le = envRadiance(wi); return true;
  }
  int lo = 0, hi = H - 1;   // the first row whose cumulative share exceeds u1
  while (lo < hi) { int mid = (lo + hi) >> 1; if (__ldg(P.env.cdfCol + mid) > u1) hi = mid; else lo = mid + 1; }
  const int j = lo; const float c0 = j ? __ldg(P.env.cdfCol + j - 1) : 0.f, c1 = __ldg(P.env.cdfCol + j);
  const float* row = P.env.cdfRow + (size_t)j * W;
  lo = 0; hi = W - 1;
  while (lo < hi) { int mid = (lo + hi) >> 1; if (__ldg(row + mid) > u2) hi = mid; else lo = mid + 1; }
  const int i = lo; const float r0 = i ? __ldg(row + i - 1) : 0.f, r1 = __ldg(row + i);
  float dv = fminf((u1 - c0) / (c1 - c0), 0.99999994f), du = fminf((u2 - r0) / (r1 - r0), 0.99999994f);
  float th = (j + dv) * (PI / H), ph = ((i + du) / W - 0.5f) * (2 * PI);
  float st = sinf(th);
  if (!(st > 1e-6f) || !((c1 - c0) * (r1 - r0) > 0)) return false;
  wi = envToWorld(v3(st * sinf(ph), cosf(th), -st * cosf(ph)));
  pdf = (c1 - c0) * (r1 - r0) * W * H / (2 * PI * PI * st);
  Le = envRadiance(wi);
  return true;
}

// the pdf envSample has for direction d (per unit solid angle)
__device__ __noinline__ float envPdf(V3 d) {
  const int W = P.env.W, H = P.env.H;
  if (P.env.uniform) return 1.0f / (4 * PI);
  V3 m = envToMap(d);
  float u = 0.5f + atan2f(m.x, -m.z) * (0.5f / PI), v = acosf(clampf(m.y, -1.f, 1.f)) * (1.0f / PI), st = sinf(v * PI);
  const int i = min((int)(u * W), W - 1), j = min((int)(v * H), H - 1);
  const float c0 = j ? __ldg(P.env.cdfCol + j - 1) : 0.f, c1 = __ldg(P.env.cdfCol + j);
  const float* row = P.env.cdfRow + (size_t)j * W; const float r0 = i ? __ldg(row + i - 1) : 0.f, r1 = __ldg(row + i);
  return st > 1e-6f ? (c1 - c0) * (r1 - r0) * W * H / (2 * PI * PI * st) : 0.f;
}

// ---- quad lights (L_QUAD): emitters that are not geometry, so camera and bounce rays test them here (a quad light
// has no shadow and nothing hides behind it).  The front is the side cross(edge1, edge2) points to; the back of a
// one-sided quad is not there for any ray.  Returns the nearest quad light a ray meets before tq (else -1), and its t.
// camera: the ray comes straight from the camera, which does not see a quad light marked camHidden (hidden(), run.h)
__device__ __noinline__ int quadHit(Ray r, float& tq, bool camera = false) {
  int best = -1;
  for (int k = 0; k < P.nQuad; k++) {
    const Light& L = P.lights[P.quad[k]];
    if (maxc(L.L) <= 0 || (camera && L.camHidden)) continue;
    const V3 N = cross(L.sdir, L.e2); const float dn = dot(N, r.d), nn = dot(N, N);
    if (fabsf(dn) < 1e-12f * sqrtf(nn) || (dn > 0 && !L.twoSided)) continue;
    const float t = dot(N, L.p - r.o) / dn;
    if (!(t > 1e-5f && t < tq)) continue;
    const V3 x = r.o + r.d * t - L.p;
    if (fabsf(dot(cross(x, L.e2), N)) > 0.5f * nn || fabsf(dot(cross(L.sdir, x), N)) > 0.5f * nn) continue;   // |a|, |b| <= 1/2
    tq = t; best = P.quad[k];
  }
  return best;
}
// the target of a quad or the map for resampling: like the sphere's (cosine at the shading point x radiance x solid
// angle), but the cosine is the best over the centre and the corners, so it is not zero while any of the quad is above the horizon
__device__ __noinline__ float lightTargetX(const Light& L, V3 p, V3 n, bool twoSided) {
  if (L.type == L_ENV) return lum(L.L) * PI;
  const V3 N = cross(L.sdir, L.e2); const float A = len(N);
  const V3 dv = L.p - p; const float d2 = dot(dv, dv);
  const float fl = -dot(N, dv) / A;   // > 0: the point is in front of the quad
  if ((fl <= 0 && !L.twoSided) || d2 < 1e-8f) return 0;
  float c = -2.0f;
  for (int k = 0; k < 5; k++) {
    V3 q = dv + (k == 4 ? v3(0) : L.sdir * ((k & 1) ? 0.5f : -0.5f) + L.e2 * ((k & 2) ? 0.5f : -0.5f));
    float ck = dot(n, q) * rsqrtf(dot(q, q) + 1e-12f); if (twoSided) ck = fabsf(ck);
    c = fmaxf(c, ck);
  }
  const float om = fminf(A * fabsf(fl) * rsqrtf(d2) / d2, 2 * PI);
  return fmaxf(c + 0.05f, 0.f) * lum(L.L) * om;
}
// where multiple importance sampling (--strategy mis, below) is used: at glossy vertices (metal, plastic), as a diffuse
// one gains nothing from it (measured).  At a path's last vertex the scattered ray is not traced on, so MIS there costs
// a ray (misProbe): only where the lobe is narrow (rough below 0.3), and only if the Scene has a light a ray can hit.
// The path loop decides once per vertex and tells both sides (sampleLights and the scattered ray), so their weights sum to 1
__device__ __forceinline__ bool misAt(const Surf& s, bool last) {
  if (P.strategy != STRAT_MIS || (s.type != M_METAL && s.type != M_PLASTIC)) return false;
  return !last || (s.rough < 0.3f && (P.nQuad || P.nFace || P.env.W));
}
// a point on the quad (uniform by area) or a direction from the map; pdf per unit solid angle.  The map is sampled
// by two strategies, one chosen at random: half the time by its luminance, half the time by the surface's BSDF (so
// a glossy surface looks sharp in the sky, as a diffuse one finds the sun); sampleLights then weighs them by the
// balance heuristic, 1 / (pdf of one + pdf of the other).  This is all inside the light's own sampling: a ray that
// scattered on and misses still does not count the map (see the countEmit rule).  pdfd is the map's pdf only.
// Where MIS is on (mis: misAt) the map is sampled by luminance alone: the path's own scattered ray is the BSDF strategy
__device__ __noinline__ bool sampleLightX(const Light& L, const Surf& s, V3 wo, V3 p, Rnd& R, V3& wi, float& pdfd, float& tmax, V3& Le, bool mis) {
  if (L.type == L_ENV) {
    tmax = INF;
    if (P.env.uniform || mis || R.f() < 0.5f) return envSample(R, wi, pdfd, Le);
    bool delta, trans;
    if (maxc(bsdfSample(s, wo, R, wi, delta, trans)) <= 0) return false;
    Le = envRadiance(wi); pdfd = envPdf(wi);
    return pdfd > 0;
  }
  const V3 N = cross(L.sdir, L.e2); const float A = len(N);
  const float a = R.f(), b = R.f();
  const V3 dv = L.p + L.sdir * (a - 0.5f) + L.e2 * (b - 0.5f) - p; const float d2 = dot(dv, dv), d = sqrtf(d2);
  if (d < 1e-4f) return false;
  wi = dv / d;
  float cl = -dot(N, wi) / A;
  if (cl <= 0 && !L.twoSided) return false;
  cl = fabsf(cl);
  if (cl < 1e-6f) return false;
  pdfd = d2 / (cl * A); tmax = d * 0.999f; Le = L.L;
  return true;
}
__device__ float lightTarget(const Light& L, V3 p, V3 n, bool twoSided) {
  if (L.type == L_DIR) { float c = dot(n, L.p); if (twoSided) c = fabsf(c); return fmaxf(c, 0.f) * lum(L.L) * 2 * PI * (1 - L.r); }
  if (L.type >= L_QUAD) return lightTargetX(L, p, n, twoSided);
  V3 dv = L.p - p; float d2 = dot(dv, dv);
  if (d2 < L.r * L.r * 1.0001f) return 0;
  float id = rsqrtf(d2); V3 w = dv * id;
  float c = dot(n, w); if (twoSided) c = fabsf(c);
  float om = PI * L.r * L.r / d2;  // small-angle solid angle
  float sp = 1;
  if (L.cosOuter > -1.5f) sp = smooth(L.cosOuter, L.cosInner, -dot(w, L.sdir)) * 0.97f + 0.03f;
  return fmaxf(c + 0.05f, 0.f) * lum(L.L) * om * sp;
}
// ---- multiple importance sampling (--strategy mis): a quad light is reached both by light sampling and by the
// scattered ray, and each sample is weighed by the power heuristic so the two weights sum to 1.  The light's side
// needs the pdf of light sampling for the direction; RIS's own has no closed form, so both sides use pickPdf (the
// pdf of sampleLights' candidates) times the pdf of the point on the light.  Weights that sum to 1 keep the result
// unbiased whatever pdf both share; this one is exact for a Scene with one light.  A path to the light through a
// see-through surface (shadow rays pass it, a scattered ray does not, or not with that weight) is light sampling's alone.
__device__ __forceinline__ float misWeight(float a, float b) { if (!(a > 0)) return 0.f; float r = b / a; return 1.0f / (1.0f + r * r); }
// the near-light grid's cell of point x
__device__ __forceinline__ int lightCell(V3 x) {
  int cx = (int)clampf(floorf((x.x - G.lo.x) / G.cell), 0, G.nx - 1);
  int cy = (int)clampf(floorf((x.y - G.lo.y) / G.cell), 0, G.ny - 1);
  int cz = (int)clampf(floorf((x.z - G.lo.z) / G.cell), 0, G.nz - 1);
  return (cz * G.ny + cy) * G.nx + cx;
}
// the pdf of light li among sampleLights' candidates in a cell of nc grid lights: the power table mixed half and half with the grid
__device__ __forceinline__ float pickPdf(int cell, int nc, int li) {
  float pg = 0;
  if (nc > 0 && li < G.maskWords * 32) { if ((G.mask[cell * G.maskWords + (li >> 5)] >> (li & 31)) & 1u) pg = 1.0f / nc; }
  return nc > 0 ? 0.5f * powerPdf(li) + 0.5f * pg : powerPdf(li);
}
__device__ __forceinline__ float pickPdfAt(V3 x, int li) { const int c = lightCell(x); return pickPdf(c, G.cnt[c], li); }
// the pdf (per unit solid angle) with which sampleLights picks a direction to sphere light L from x: uniform in its cone
__device__ __forceinline__ float spherePdf(const Light& L, V3 x) {
  const V3 dv = L.p - x; const float d2 = dot(dv, dv);
  if (d2 <= L.r * L.r) return 0.f;
  const float s2 = L.r * L.r / d2, omc = s2 / (1 + sqrtf(fmaxf(0.f, 1 - s2)));
  return 1.0f / (2 * PI * omc);
}
// the radiance a ray along d sees on the face of sphere light li: its L, faded outside a spot's cone as in sampleLights
__device__ __forceinline__ V3 faceLe(int li, V3 d) {
  const Light& L = P.lights[li];
  return L.cosOuter > -1.5f ? L.L * smooth(L.cosOuter, L.cosInner, -dot(d, L.sdir)) : L.L;
}
// the pdf (per unit solid angle) with which sampleLightX picks the point at distance t along direction d on quad L
__device__ __forceinline__ float quadPdf(const Light& L, V3 d, float t) {
  const V3 N = cross(L.sdir, L.e2); const float A = len(N), cl = fabsf(dot(N, d)) / A;
  return cl < 1e-6f ? 0.f : t * t / (cl * A);
}

// next event estimation with RIS; returns radiance contribution (already multiplied by BSDF).  mis: weigh it against
// the scattered ray (misAt)
template <class SC>
__device__ V3 sampleLights(const Surf& s, V3 wo, float time, Rnd& R, bool mis) {
  bool two = (s.type == M_TRANSLUCENT);
  V3 p = s.p + s.ng * 2e-4f;
  const int cell = lightCell(s.p), nc = G.cnt[cell];
  const int* lst = G.idx + cell * G.K;
  const int M = 12;
  float wsum = 0; int pick = -1; float pickT = 0;
  for (int k = 0; k < M; k++) {
    int li;
    bool fromGrid = nc > 0 && (k & 1);
    if (fromGrid) li = lst[min((int)(R.f() * nc), nc - 1)];
    else li = powerPick(R.f());
    float psrc = pickPdf(cell, nc, li);   // mixture pdf
    if (psrc <= 0) continue;
    float t = lightTarget(P.lights[li], s.p, s.n, two);
    if (t <= 0) continue;
    float w = t / psrc;
    wsum += w;
    if (R.f() * wsum < w) { pick = li; pickT = t; }
  }
  if (pick < 0) return v3(0);
  float W = wsum / (M * pickT);
  const Light& L = P.lights[pick];
  V3 wi; float pdfd, tmax; int skip = -1;
  V3 Le = L.L;
  if (L.type == L_DIR) {
    float cmax = L.r;
    float u1 = R.f(), u2 = R.f();
    float ct = 1 - u1 * (1 - cmax), st = sqrtf(fmaxf(0.f, 1 - ct * ct)), ph = 2 * PI * u2;
    V3 t, b; basis(L.p, t, b);
    wi = t * (st * cosf(ph)) + b * (st * sinf(ph)) + L.p * ct;
    pdfd = 1.0f / (2 * PI * (1 - cmax));
    tmax = INF;
  } else if (L.type >= L_QUAD) {
    if (!sampleLightX(L, s, wo, p, R, wi, pdfd, tmax, Le, mis)) return v3(0);
  } else {
    V3 dv = L.p - p; float d2 = dot(dv, dv), d = sqrtf(d2);
    if (d <= L.r) return v3(0);
    V3 ax = dv / d;
    float s2 = L.r * L.r / d2;
    float omc = s2 / (1 + sqrtf(fmaxf(0.f, 1 - s2)));  // 1 - cosMax
    float u1 = R.f(), u2 = R.f();
    float ct = 1 - u1 * omc, st = sqrtf(fmaxf(0.f, 1 - ct * ct)), ph = 2 * PI * u2;
    V3 t, b; basis(ax, t, b);
    wi = t * (st * cosf(ph)) + b * (st * sinf(ph)) + ax * ct;
    pdfd = 1.0f / (2 * PI * omc);
    // distance to the sphere surface along wi
    float bb = dot(-dv, wi), cc = d2 - L.r * L.r, disc = bb * bb - cc;
    tmax = (disc > 0 ? (-bb - sqrtf(disc)) : d) * 0.999f;
    if (L.cosOuter > -1.5f) Le = Le * smooth(L.cosOuter, L.cosInner, -dot(wi, L.sdir));
    skip = L.pad0;  // sphere primitive of the light's face (or -1)
  }
  if (maxc(Le) <= 0) return v3(0);
  float pdfb;
  V3 f = bsdfEval(s, wo, wi, pdfb);
  if (maxc(f) <= 0) return v3(0);
  if (L.type == L_ENV && !P.env.uniform && !mis) pdfd = 0.5f * (pdfd + pdfb);   // the two strategies of sampleLightX, balance heuristic
  bool seeThru;
  V3 Tr = shadow<SC>(Ray{p + wi * 1e-4f, wi}, time, tmax, skip, seeThru);
  if (maxc(Tr) <= 0) return v3(0);
  float wl = 1;   // MIS: the scattered ray could have reached this light too (not through a see-through surface; a sphere light only by its face)
  if (!seeThru && mis && (L.type == L_QUAD || L.type == L_ENV || (L.type == L_SPHERE && L.pad0 >= 0)))
    wl = misWeight(pickPdf(cell, nc, pick) * pdfd, pdfb);
  return f * Le * Tr * (W * wl / pdfd);
}
// MIS at a path's last vertex, where the path is not traced on: the scattered ray's share of what light sampling
// also reaches.  The ray goes on as the path would (through M_ADDITIVE) to the first quad, sphere light's face or
// miss (the map); anything else, a thin pane too, ends it with nothing (light sampling has those paths alone).
// Without faces a shadow ray (any hit) does the same job more cheaply than tracing the closest hit.
// Already times f/pdf
template <class SC>
__device__ V3 misProbe(const Surf& s, V3 wo, float time, Rnd& R) {
  V3 wi; bool delta, trans; float pb;
  const V3 w = bsdfSample(s, wo, R, wi, delta, trans, pb);
  if (delta || !(pb > 0) || maxc(w) <= 0) return v3(0);
  const V3 o = s.p + (dot(wi, s.ng) >= 0 ? s.ng : -s.ng) * 2e-4f;
  Ray q{o, wi};
  if (P.nFace == 0) {   // nothing to find in the geometry: a quad or the map, if a shadow ray (which passes M_ADDITIVE too) gets there
    float tq = INF; const int ql = P.nQuad ? quadHit(q, tq) : -1;
    if (ql < 0 && !P.env.W) return v3(0);
    bool seeThru; const V3 Tr = shadow<SC>(q, time, tq, -1, seeThru);
    if (seeThru || maxc(Tr) <= 0) return v3(0);
    if (ql >= 0) return w * P.lights[ql].L * misWeight(pb, pickPdfAt(s.p, ql) * quadPdf(P.lights[ql], wi, tq));
    return w * envRadiance(wi) * misWeight(pb, pickPdfAt(s.p, P.env.light) * envPdf(wi));
  }
  for (int k = 0; k < 4; k++) {
    Hit h; const bool any = trace<SC>(q, time, h);
    float tq = any ? h.t : INF; const int ql = P.nQuad ? quadHit(q, tq) : -1;
    if (ql >= 0) return w * P.lights[ql].L * misWeight(pb, pickPdfAt(s.p, ql) * quadPdf(P.lights[ql], wi, len(q.o + wi * tq - o)));
    if (!any) return P.env.W ? w * envRadiance(wi) * misWeight(pb, pickPdfAt(s.p, P.env.light) * envPdf(wi)) : v3(0);
    Surf e; getSurf<SC>(h, q, time, e);
    if (e.type == M_ADDITIVE) { q.o = e.p + wi * 1e-4f; continue; }
    if (e.type == M_EMIT && e.light >= 0 && e.nee) return w * faceLe(e.light, wi) * misWeight(pb, pickPdfAt(s.p, e.light) * spherePdf(P.lights[e.light], o));
    return v3(0);
  }
  return v3(0);
}

// ------------------------------------------------------------------ camera
__device__ void hexSample(float u1, float u2, float u3, float& x, float& y) {
  int k = min((int)(u1 * 6), 5);
  float a0 = k * (PI / 3) + 0.26f, a1 = a0 + PI / 3;
  float su = sqrtf(u2);
  float b0 = 1 - su, b1 = su * (1 - u3), b2 = su * u3;
  x = b1 * cosf(a0) + b2 * cosf(a1); y = b1 * sinf(a0) + b2 * sinf(a1);
  (void)b0;
}

// ------------------------------------------------------------------ main kernel
template <class SC>
__device__ inline void renderPixel(int x, int y) {   // device-only: it calls __device__ helpers (on the CPU __device__ is empty)
  int pix = y * P.W + x;
  Rnd R; R.s = pcg(pcg(pix * 9781u + 1u) ^ (P.frameSeed * 26699u) ^ (P.sampleBase * 7919u));
  V3 sumA = v3(0), sumB = v3(0), sumAlb = v3(0), sumN = v3(0); float sumD = 0, sumL2 = 0;
  for (int si = 0; si < P.spp; si++) {
    float tm = R.f();
    float time = P.time0 + tm * P.shutter;
    Cam C; C.o = lerp(P.cam0.o, P.cam1.o, tm); C.u = lerp(P.cam0.u, P.cam1.u, tm); C.v = lerp(P.cam0.v, P.cam1.v, tm); C.w = lerp(P.cam0.w, P.cam1.w, tm);
    float sx = (x + R.f()) / P.W * 2 - 1, sy = 1 - (y + R.f()) / P.H * 2;
    V3 dir = norm(C.w + C.u * sx + C.v * sy);
    Ray r{C.o, dir};
    if (P.aperture > 0) {
      V3 wn = norm(C.w), un = norm(C.u), vn = norm(C.v);
      V3 pf = C.o + dir * (P.focus / dot(dir, wn));
      float lx, ly; hexSample(R.f(), R.f(), R.f(), lx, ly);
      r.o = C.o + un * (lx * P.aperture) + vn * (ly * P.aperture);
      r.d = norm(pf - r.o);
    }
    V3 T = v3(1), LA = v3(0), LB = v3(0), alb = v3(0), nrm = v3(0); float depth = 0;
    struct Split { Ray r; V3 T; int bounce; };
    Split splits[4]; int nSplit = 0;
    bool isSplit = false, hasGuide = false;
    bool countEmit = true, diffuseSeen = false; int diffDepth = 0, passes = 0, bounce = 0;
    bool misOn = false; float misPdf = 0; V3 misP = v3(0), misO = v3(0);   // MIS: the last scattered ray's pdf, vertex and origin
    while (true) {
    for (; bounce < 10 && passes < 24; passes++) {
      Hit h;
      bool hitAny = trace<SC>(r, time, h);
      if (passes == 0 && P.nHaze > 0) LB += T * hazeAll(r, hitAny ? h.t : INF, R, time);
      if (P.nQuad) {   // a quad light nearer than the geometry: an emitter that ends the path, counted like a sphere light's face
        float tq = hitAny ? h.t : INF; int ql = quadHit(r, tq, bounce == 0);
        if (ql >= 0) {
          if (passes == 0) depth = tq;
          // after a diffuse or glossy vertex, MIS weighs the hit against light sampling (misO: the ray may have passed M_ADDITIVE)
          const float wq = countEmit ? 1.0f : misOn ? misWeight(misPdf, pickPdfAt(misP, ql) * quadPdf(P.lights[ql], r.d, len(r.o + r.d * tq - misO))) : 0.0f;
          if (wq > 0) { V3 e = P.lights[ql].L * wq; if (diffuseSeen && !isSplit) LA += T * e; else LB += T * e; }
          if (!isSplit && !diffuseSeen && bounce == 0) { hasGuide = true; alb = v3(1); V3 qn = norm(cross(P.lights[ql].sdir, P.lights[ql].e2)); nrm = dot(qn, r.d) > 0 ? -qn : qn; }
          break;
        }
      }
      if (!hitAny) {
        if constexpr (has_environment<SC>::value) {
          V3 env = SC::environment(r, time, countEmit);
          if (diffuseSeen && !isSplit) LA += T * env; else LB += T * env;
        } else if (P.env.W && countEmit) {   // the map is sampled as a light, so a ray that scattered on does not count it
          V3 env = envRadiance(r.d);
          if (diffuseSeen && !isSplit) LA += T * env; else LB += T * env;
        }
        // except by MIS: then the map's share (what light sampling estimates, whatever a hook shows)
        if (misOn && P.env.W && !countEmit) {
          V3 em = T * envRadiance(r.d) * misWeight(misPdf, pickPdfAt(misP, P.env.light) * envPdf(r.d));
          if (!isSplit) LA += em; else LB += em;
        }
        break;
      }
      Surf s; getSurf<SC>(h, r, time, s);
      V3 wo = -r.d;
      if (passes == 0) { depth = h.t; }
      if (s.type == M_ADDITIVE) {   // adds its (pattern-shaped) emission and the ray goes on through
        if (countEmit) { if (diffuseSeen && !isSplit) LA += T * s.em; else LB += T * s.em; }
        r.o = s.p + r.d * 1e-4f; continue;
      }
      if (s.type == M_EMIT) {
        const V3 Le = s.light >= 0 ? faceLe(s.light, r.d) : s.em;   // a light's face shows what light sampling delivers
        if (countEmit || !s.nee) { if (diffuseSeen && !isSplit) LA += T * Le; else LB += T * Le; }
        else if (misOn && s.light >= 0) {
          V3 em = T * Le * misWeight(misPdf, pickPdfAt(misP, s.light) * spherePdf(P.lights[s.light], misO));
          if (!isSplit) LA += em; else LB += em;
        }
        if (!isSplit && !diffuseSeen && bounce == 0) { hasGuide = true; alb = v3(1); nrm = s.n; }
        break;
      }
      if constexpr (has_surface<SC>::value) SC::surface(s, R);
      if (P.strategy == STRAT_HEADLIGHT) {
        // Primary-ray camera-headlight diffuse preview (--anim / --strategy headlight):
        // no shadow rays, no secondary bounces, subtle top-down hemisphere fill so 3D form reads clearly.
        const float ndv = fmaxf(0.0f, dot(s.n, wo));
        const float shade = 0.16f + 0.72f * ndv + 0.18f * (0.5f + 0.5f * s.n.y);
        const V3 base = (s.type == M_GLASS || s.type == M_THIN) ? s.trans : s.alb;
        LB += T * (base * shade + s.em);
        break;
      }
      // emission of materials that are not lights (a glowing diffuse surface, a Pattern's s.em)
      if (maxc(s.em) > 0) { if (diffuseSeen && !isSplit) LA += T * s.em; else LB += T * s.em; }
      bool isDelta = (s.type == M_GLASS || s.type == M_THIN || (s.type == M_METAL && s.rough < 0.07f));
      bool mis = false;   // MIS at this vertex (misAt): both its light sample and its scattered ray are weighed
      if (!isDelta) {
        if (!diffuseSeen) {
          diffuseSeen = true;
          if (!isSplit) {
            hasGuide = true;
            V3 a = (s.type == M_METAL) ? s.alb : s.alb + v3(0.04f);
            alb = T * a; nrm = s.n;
            if (lum(alb) < 1e-3f) alb = v3(1e-3f);
            T = T / alb;  // demodulate: LA is irradiance-like, remodulated after denoising
          }
        }
        if (P.strategy == STRAT_BSDF) {   // --strategy bsdf: no light sampling; the scattered ray counts what it hits
          if (diffDepth >= P.maxDepth) break;
          diffDepth++;
        } else {
          const bool last = diffDepth + 1 >= P.maxDepth;
          mis = misAt(s, last);
          V3 Ld = sampleLights<SC>(s, wo, time, R, mis);
          V3 c = T * Ld;
          if (diffDepth > 0) { float m = maxc(c); if (m > 6.0f) c = c * (6.0f / m); }
          if (!isSplit) LA += c; else LB += c;
          diffDepth++;
          if (diffDepth >= P.maxDepth) {
            if (mis) { V3 mp = T * misProbe<SC>(s, wo, time, R); if (!isSplit) LA += mp; else LB += mp; }
            break;
          }
        }
      }
      // Deterministic Fresnel split on primary delta glass hits: eliminates low-probability reflection noise
      if (s.type == M_GLASS && !isSplit && !diffuseSeen && nSplit < 4) {
        V3 wiR, wiT; float Fr;
        if (glassSplit(s, wo, wiR, wiT, Fr)) {
          V3 wR = v3(Fr), wT = (s.front ? s.trans : v3(1)) * (1.0f - Fr);
          bool reflDom = Fr >= 0.5f;
          V3 wiMain = reflDom ? wiR : wiT, wMain = reflDom ? wR : wT;
          V3 wiSub  = reflDom ? wiT : wiR, wSub  = reflDom ? wT : wR;
          V3 subT = T * wSub;
          if (maxc(subT) > 1e-4f) {
            V3 offSub = (dot(wiSub, s.ng) >= 0 ? s.ng : -s.ng) * 2e-4f;
            splits[nSplit++] = Split{Ray{s.p + offSub, wiSub}, subT, bounce + 1};
          }
          T = T * wMain;
          countEmit = true;
          bounce++;
          V3 offMain = (dot(wiMain, s.ng) >= 0 ? s.ng : -s.ng) * 2e-4f;
          r = Ray{s.p + offMain, wiMain};
          misOn = false;
          continue;
        }
      }
      V3 wi; bool delta, trans; float pdfB;
      V3 w = bsdfSample(s, wo, R, wi, delta, trans, pdfB);
      if (maxc(w) <= 0) break;
      T = T * w;
      // a delta bounce makes the next hit's emission count, except transmission through thin glass: light
      // sampling already reached lights through it (shadow rays pass M_THIN), so the ray keeps its old rule
      countEmit = P.strategy == STRAT_BSDF || (delta && (s.type == M_THIN && trans ? countEmit : true));
      bounce++;
      // Skip Russian roulette on low-throughput split delta rays (e.g. 4% Fresnel reflection crossing back through glass)
      if (bounce >= 3 && (!delta || bounce >= 7)) {
        float q = fminf(0.95f, maxc(T) * (diffuseSeen && !isSplit ? lum(alb) * 3 + 0.3f : 1.0f));
        if (R.f() > q) break;
        T = T / q;
      }
      V3 off = (dot(wi, s.ng) >= 0 ? s.ng : -s.ng) * 2e-4f;
      r = Ray{s.p + off, wi};
      // MIS on the next hit: only straight after a diffuse or glossy vertex (a delta bounce counts emission fully, or,
      // through a thin pane, not at all: light sampling reached the light through it)
      misOn = !delta && pdfB > 0 && mis; misPdf = pdfB; misP = s.p; misO = r.o;
    }
    if (nSplit == 0) break;
    Split sp = splits[--nSplit];
    r = sp.r; T = sp.T; bounce = sp.bounce; passes = 1;
    countEmit = true; diffuseSeen = false; diffDepth = 0; misOn = false; isSplit = true;
    }
    {   // a NaN sample is zeroed (it would spread through the denoiser and bloom) and counted: one atomic per such sample
      bool badA = !(LA.x == LA.x) || !(LA.y == LA.y) || !(LA.z == LA.z), badB = !(LB.x == LB.x) || !(LB.y == LB.y) || !(LB.z == LB.z);
      if (badA) LA = v3(0);
      if (badB) LB = v3(0);
      if (badA || badB) { atomicAdd(&emberNaNSamples, 1u); if (!(alb.x + alb.y + alb.z + nrm.x + nrm.y + nrm.z + depth == alb.x + alb.y + alb.z + nrm.x + nrm.y + nrm.z + depth)) { alb = v3(0); nrm = v3(0); depth = 0; } }   // a NaN albedo or normal must not reach the guides either
    }
    if (!hasGuide) alb = v3(0);
    sumA += LA; sumB += LB; sumAlb += alb; sumN += nrm; sumD += depth; sumL2 += lum(LA) * lum(LA);
  }
  float4 a = P.accA[pix], b = P.accB[pix], c = P.accAlb[pix], d = P.accNrm[pix];
  P.accA[pix] = make_float4(a.x + sumA.x, a.y + sumA.y, a.z + sumA.z, a.w + P.spp);
  P.accB[pix] = make_float4(b.x + sumB.x, b.y + sumB.y, b.z + sumB.z, b.w + sumL2);
  P.accAlb[pix] = make_float4(c.x + sumAlb.x, c.y + sumAlb.y, c.z + sumAlb.z, c.w + sumD);
  P.accNrm[pix] = make_float4(d.x + sumN.x, d.y + sumN.y, d.z + sumN.z, d.w);
}

#ifdef __CUDACC__
template <class SC>
__global__ void renderKernel() {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= P.W || y >= P.H) return;
  renderPixel<SC>(x, y);
}
#else
template <class SC>
inline void launchRenderKernel(int W, int H) {
  ember::parallelFor2D(W, H, [](int x, int y) {
    renderPixel<SC>(x, y);
  });
}
#endif
