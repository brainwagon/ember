// kernel.cuh - CUDA path tracer for "Christmas Eve": two-level BVH, triangles + spheres, motion blur,
// thin-lens hexagonal bokeh, procedural materials, a night sky with falling snow, and many-light sampling
// (resampled importance sampling over a global power alias table mixed with a spatial near-light grid).
#pragma once
#include "types.h"
#include "wallpaper.h"
#include "tin.h"

#define PI 3.14159265f
#define INF 1e30f

struct LightGrid { V3 lo; float cell; int nx, ny, nz, K; const int* idx; const int* cnt; const unsigned* mask; int maskWords; };
__constant__ Params P;
__constant__ LightGrid G;

// ------------------------------------------------------------------ random numbers / noise
struct Rnd { unsigned s; __device__ float f() { s = s * 747796405u + 2891336453u; unsigned w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; w = (w >> 22u) ^ w; return float(w >> 8) * (1.0f / 16777216.0f); } };
__device__ __forceinline__ unsigned hcell(int x, int y, int z) { return pcg(unsigned(x) * 73856093u ^ pcg(unsigned(y) * 19349663u ^ pcg(unsigned(z) * 83492791u))); }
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
struct Hit { float t; int inst, prim; float u, v; };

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
// coverage of the figure in a P_SIL window pane at (u, v): nearest texel of its square tile in the mask
// atlas (256 texels across a pane a few cm wide; the samples per pixel antialias the edge)
__device__ __forceinline__ float silMask(int m, float u, float v) {
  const Mat& M = P.mats[m]; int t = (int)M.p1, H = P.texH[t];   // tiles are H x H, left to right
  int x = min(H - 1, (int)(fminf(fmaxf(u, 0.f), 1.f) * H)), y = min(H - 1, (int)((1 - fminf(fmaxf(v, 0.f), 1.f)) * H));
  return P.texData[P.texOff[t] + y * P.texW[t] + (int)M.p0 * H + x].x * (1.0f / 255.0f);
}
// ---- 4-wide BVH traversal. A stack entry is a node index (>= 0) or a leaf reference (< 0, leafRef).
#define BLAS_STACK 64
#define TLAS_STACK 24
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
template <int MODE>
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
        float t, u = 0, v = 0; bool hit; int flags = TF_SHADOWMAT;
        if (B.type == 0) { const Tri tr = loadTri(pi); flags = tr.flags; hit = triHit(tr, o, d, tmax, t, u, v); }
        else hit = sphHit(P.sphs[pi], o, d, tmax, t);
        if (!hit) continue;
        if (MODE == 0) { tmax = t; h.t = t; h.inst = inst; h.prim = pi; h.u = u; h.v = v; any = true; }
        else {
          if (!(flags & TF_SHADOWMAT)) { T = v3(0); return true; }   // an opaque triangle
          int m = B.type == 0 ? P.tris_s[pi].mat : P.sphs[pi].mat;
          const Mat& M = P.mats[m];
          if (M.type == M_FLAME) continue;
          // thin glass and lit windows tint the light; so does porcelain (a translucent needle-type sheet,
          // ior < 0), which lets a lamp inside light the far side of its own wall and the floor around it
          if (M.type == M_THIN || M.type == M_WINDOWLIT || (M.type == M_NEEDLE && M.ior < 0)) {
            V3 tr = M.b;
            if (M.pattern == P_SIL && B.type == 0) {   // a figure in the window blocks the light
              const TriS& S = P.tris_s[pi]; float w = 1 - u - v;
              tr = tr * (1 - silMask(m, S.u0 * w + S.u1 * u + S.u2 * v, S.v0 * w + S.v1 * u + S.v2 * v));
            }
            T = T * tr; if (maxc(T) < 0.02f) return true; continue;
          }
          if (B.type == 1 && pi == h.prim) continue;  // the target bulb itself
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
template <int MODE>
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
        if (traceBlas<MODE>(I.blas, o, d, tmax, h, ii, T)) { any = true; if (MODE == 1 && maxc(T) <= 0) return true; }
      }
    }
    if (sp == 0) break;
    cur = stack[--sp];
  }
  return any;
}
__device__ __forceinline__ bool trace(Ray r, float time, Hit& h) { V3 T; h.t = INF; return traceAll<0>(r, time, INF, h, T); }
// shadow: returns transmittance; skipPrim = sphere prim of the target bulb (or -1)
__device__ __forceinline__ V3 shadow(Ray r, float time, float tmax, int skipPrim) {
  Hit h; h.prim = skipPrim; V3 T = v3(1);
  traceAll<1>(r, time, tmax, h, T);
  return T;
}

// ------------------------------------------------------------------ surfaces
struct Surf {
  V3 p, ng, n, po, no, alb, trans, em; float rough, ior; int type, light, prim, inst; bool front, nee; float u, v;
};
// a leaded lancet lit from behind (Mat.p0 = height / width, p1 = design 0-1): the glass colour at (u, v),
// u across, v up from the sill to the apex
__device__ __noinline__ V3 stainedGlass(const Mat& M, float u, float v) {
  // a ruby and cobalt border, diamond quarries and a roundel, in units of the half-width
  const float x = (u - 0.5f) * 2.0f, y = v * M.p0 * 2.0f, yc = M.p0 * 2.0f - 1.7320508f;
  float dOut = fminf(1 - fabsf(x), y);                       // to the jambs and the sill ...
  if (y > yc) { const float dx = fabsf(x) + 1, dy = y - yc; dOut = fminf(dOut, 2 - sqrtf(dx * dx + dy * dy)); }  // ... and the arch
  const float ry = fminf(yc, 1.2f * M.p0 - 0.2f), rr = sqrtf(x * x + (y - ry) * (y - ry));
  float dl = fminf(dOut, fabsf(dOut - 0.24f));               // distance to the nearest lead came
  V3 c; unsigned hh;
  if (dOut < 0.24f) {
    const float k = y / 0.55f + (y > yc ? 2.0f * x : 0.0f);
    dl = fminf(dl, fabsf(fract(k + 0.5f) - 0.5f) * 0.55f);
    c = ((int)floorf(k) & 1) ? v3(0.85f, 0.06f, 0.05f) : v3(0.06f, 0.16f, 0.85f);
    hh = hcell((int)floorf(k), 7, 1);
  } else if (rr < 0.55f) {
    dl = fminf(dl, fminf(fabsf(rr - 0.55f), fabsf(rr - 0.42f)));
    const int d = (int)(M.p1 * 3.0f);
    c = rr > 0.42f ? v3(0.95f, 0.62f, 0.12f) : d == 0 ? v3(0.85f, 0.06f, 0.05f) : d == 1 ? v3(0.08f, 0.6f, 0.22f) : v3(0.5f, 0.12f, 0.7f);
    hh = hcell(rr > 0.42f ? 1 : 2, 9, 2);
  } else {
    const float a = (x + 0.55f * y) * 2.0f, b = (x - 0.55f * y) * 2.0f;
    dl = fminf(dl, fminf(fabsf(fract(a + 0.5f) - 0.5f), fabsf(fract(b + 0.5f) - 0.5f)) * 0.5f);
    hh = hcell((int)floorf(a), (int)floorf(b), (int)(M.p1 * 97.0f));
    const float r = h01(hh);
    c = r < 0.40f ? v3(0.95f, 0.85f, 0.55f) : r < 0.55f ? v3(0.95f, 0.45f, 0.40f) : r < 0.70f ? v3(0.40f, 0.65f, 0.95f)
      : r < 0.82f ? v3(0.08f, 0.6f, 0.22f) : r < 0.92f ? v3(0.85f, 0.06f, 0.05f) : v3(0.06f, 0.16f, 0.85f);
  }
  return c * (dl < 0.045f ? 0.03f : 0.85f + 0.3f * h01(hh ^ 0x9e3779b9u));
}
// thickness of the church's slate roof, relative to its mean, at (u, v) metres along the courses and down
// from the ridge (or apex). Courses of 4.5 mm (9 inches at 1:48) of 5.8 mm slates, each row offset by half a
// slate. Each slate is a wedge, thicker at its butt, with a little scatter from slate to slate, and a shallow
// groove between neighbours.
__device__ float slateThick(float u, float v) {
  const float rv = v * (1 / 0.0045f), row = floorf(rv), fv = rv - row;
  const float ru = u * (1 / 0.0058f) + 0.5f * ((int)row & 1), col = floorf(ru), fu = ru - col;
  const float jit = h01(hcell((int)col, (int)row, 7)) - 0.5f;
  return 0.75f + 0.5f * fv + 0.15f * jit - 0.35f * smooth(0.08f, 0.0f, fminf(fu, 1 - fu));
}
// porcelain: slip-cast and glazed by hand, not machined. A faint height field (two octaves of noise, a few
// mm across) tilts the shading normal. On the slate roof the china's thickness follows the courses: the
// light through it (and a little the light back from it) follows the thickness, and its relief bumps the
// normal too. The slate uv must be in metres; its tangents come from the triangle's uv gradient.
__device__ __noinline__ void chinaSurf(Surf& s, const M34& F, bool slate) {
  V3 n = s.n;
  if (slate) {
    const Tri T = P.tris[s.prim]; const TriS S = P.tris_s[s.prim];
    const float du1 = S.u1 - S.u0, dv1 = S.v1 - S.v0, du2 = S.u2 - S.u0, dv2 = S.v2 - S.v0, det = du1 * dv2 - du2 * dv1;
    const float e = 0.00015f, t = slateThick(s.u, s.v);
    s.trans = s.trans * __expf(-0.9f * (t - 1)); s.alb = s.alb * (1 + 0.12f * (t - 1));
    if (fabsf(det) > 1e-14f) {
      V3 tu = xfV(F, (T.e1 * dv2 - T.e2 * dv1) / det), tv = xfV(F, (T.e2 * du1 - T.e1 * du2) / det);
      tu = tu - n * dot(tu, n); tv = tv - n * dot(tv, n);
      const float lu = len(tu), lv = len(tv);
      if (lu > 1e-6f && lv > 1e-6f) {   // relief 0.3 mm per unit of thickness
        const float gu = (slateThick(s.u + e, s.v) - slateThick(s.u - e, s.v)) * (0.0003f / (2 * e));
        const float gv = (slateThick(s.u, s.v + e) - slateThick(s.u, s.v - e)) * (0.0003f / (2 * e));
        V3 g = tu * (gu / lu) + tv * (gv / lv); const float lg = len(g);
        if (lg > 0.6f) g = g * (0.6f / lg);
        n = norm(n - g);
      }
    }
  }
  const float k = 450.0f, e = 0.3f;   // the glaze: features of ~2 mm, finite differences in noise units
  const V3 q = s.po * k; const float h0 = fbm(q, 2);
  V3 g = xfV(F, v3(fbm(q + v3(e, 0, 0), 2) - h0, fbm(q + v3(0, e, 0), 2) - h0, fbm(q + v3(0, 0, e), 2) - h0)) * (0.12f / e);
  g = g - n * dot(g, n);
  s.n = norm(n - g);
}
// a Tiffany shade's leaded glass, lit from inside. (u, v): round the shade (0-1) and down from the crown
// (0-1; the vertical border is v > 0.82). The pieces are the cells of a jittered grid (Voronoi), the
// lead the borders between them: a crown of amber, six red and rose blossoms with green leaves on an
// amber ground, and a border of blue-green tiles
__device__ __noinline__ V3 tiffanyGlass(float u, float v) {
  if (v > 0.82f) {
    const float fv = (v - 0.82f) / 0.18f, ru = u * 48; const int c = (int)floorf(ru); const float fu = ru - c;
    const float dl = fminf(fminf(fu, 1 - fu), fminf(fv, 1 - fv) * 0.8f);
    const V3 col = (c & 1) ? v3(0.10f, 0.34f, 0.42f) : v3(0.22f, 0.46f, 0.20f);
    return col * (dl < 0.07f ? 0.03f : 0.8f + 0.4f * h01(c * 7919u + 3u));
  }
  const int NU = 56; const float NV = 16;
  const float x = u * NU, y = v / 0.82f * NV;
  const int ix = (int)floorf(x), iy = (int)floorf(y);
  float d1 = 1e9f, d2 = 1e9f, sx = 0, sy = 0; unsigned id = 0;
  for (int dy = -1; dy <= 1; dy++)
    for (int dx = -1; dx <= 1; dx++) {
      const int cx = ix + dx, cy = iy + dy, cw = ((cx % NU) + NU) % NU;
      const unsigned hh = hcell(cw, cy, 31);
      const float px = cx + 0.15f + 0.7f * h01(hh), py = cy + 0.15f + 0.7f * h01(hh ^ 0x5bd1e995u);
      const float d = (x - px) * (x - px) + (y - py) * (y - py);
      if (d < d1) { d2 = d1; d1 = d; sx = px; sy = py; id = hh; } else if (d < d2) d2 = d;
    }
  const float lead = sqrtf(d2) - sqrtf(d1);
  const float h = h01(id ^ 0x27d4eb2fu), sv = sy / NV * 0.82f;
  V3 col;
  if (sv < 0.1f) col = v3(0.85f, 0.55f, 0.18f);   // crown
  else {
    float best = 1e9f, bdy = 0;
    for (int k = 0; k < 6; k++) {
      float du = sx / NU - (k + 0.5f) / 6.0f; du -= rintf(du);
      const float ddx = du * NU, ddy = (sv - 0.45f) / 0.82f * NV, r2 = ddx * ddx + ddy * ddy;
      if (r2 < best) { best = r2; bdy = ddy; }
    }
    const float r = sqrtf(best);
    if (r < 2.0f) col = h < 0.5f ? v3(0.80f, 0.10f, 0.08f) : h < 0.8f ? v3(0.90f, 0.35f, 0.40f) : v3(0.95f, 0.55f, 0.20f);   // blossom
    else if (r < 3.8f && bdy > -1.5f) col = h < 0.5f ? v3(0.16f, 0.42f, 0.10f) : v3(0.30f, 0.52f, 0.14f);                 // leaves
    else col = h < 0.4f ? v3(0.85f, 0.52f, 0.14f) : h < 0.75f ? v3(0.70f, 0.38f, 0.08f) : v3(0.92f, 0.68f, 0.28f);          // amber ground
  }
  return col * (lead < 0.12f ? 0.03f : 0.8f + 0.4f * h01(id));
}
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
  s.type = M.type; s.alb = M.a; s.trans = M.b; s.em = M.e; s.rough = M.rough; s.ior = M.ior; s.nee = M.p3 > 0.5f;
  s.front = dot(s.ng, r.d) < 0;
  if (s.type != M_GLASS) {  // two-sided: face the viewer (the shading normal is made to face it after the patterns)
    if (!s.front) { s.ng = -s.ng; s.n = -s.n; }
    if (dot(s.n, s.ng) < 0) s.n = s.ng;
  }
  // ---- procedural patterns (object space)
  V3 po = s.po, no = s.no;
  V3 an = v3(fabsf(no.x), fabsf(no.y), fabsf(no.z));
  float fu, fv;  // face coordinates from dominant normal axis
  if (an.y >= an.x && an.y >= an.z) { fu = po.x; fv = po.z; } else if (an.x >= an.z) { fu = po.z; fv = po.y; } else { fu = po.x; fv = po.y; }
  switch (M.pattern) {
    case P_FLOOR: {  // oak planks along x
      float pw = 0.145f; float row = floorf(po.z / pw); float off = h01(unsigned(row + 1000)) * 1.7f;
      float L = 1.3f; float col = floorf((po.x + off) / L);
      unsigned id = hcell((int)row, (int)col, 3);
      float gz = fract(po.z / pw), gx = fract((po.x + off) / L);
      float gap = smooth(0.0f, 0.012f, gz) * smooth(1.0f, 0.988f, gz) * smooth(0.0f, 0.002f, gx) * smooth(1.0f, 0.998f, gx);
      float grain = fbm(v3(po.x * 3.0f, po.z * 90.0f + h01(id) * 50, 0.3f), 4);
      float tone = 0.75f + 0.5f * h01(id ^ 77u);
      s.alb = lerp(M.a, M.b, grain) * tone * (0.25f + 0.75f * gap);
      s.rough = 0.22f + 0.25f * fbm(po * 13.0f, 2);
      break; }
    case P_WALLPAPER:  // Christmas ogee trellis (wallpaper.h); walls run along x or z, so u = x + z
      s.alb = ogeeWallpaper(po.x + po.z, po.y) * (0.94f + 0.12f * fbm(po * 40.0f, 2));
      break;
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
    case P_PLAID: {
      float a1 = fract(fu / M.p0), a2 = fract(fv / M.p0);
      float b1 = smooth(0.3f, 0.32f, a1) * smooth(0.55f, 0.53f, a1), b2 = smooth(0.3f, 0.32f, a2) * smooth(0.55f, 0.53f, a2);
      float t1 = smooth(0.7f, 0.71f, a1) * smooth(0.74f, 0.73f, a1) + smooth(0.7f, 0.71f, a2) * smooth(0.74f, 0.73f, a2);
      s.alb = M.a * (1 - 0.35f * (b1 + b2)) + M.b * 0.35f * (b1 * b2 + 0.5f * (b1 + b2)) + v3(0.6f, 0.55f, 0.3f) * t1 * 0.5f;
      break; }
    case P_STARS: {
      float gu = fu / M.p0, gv = fv / M.p0; float cu = floorf(gu), cv = floorf(gv);
      float x = gu - cu - 0.5f, y = gv - cv - 0.5f; float ang = atan2f(y, x) + h01(hcell((int)cu, (int)cv, 9)) * 6.28f;
      float rr = sqrtf(x * x + y * y), lim = 0.22f * (0.55f + 0.45f * cosf(5 * ang));
      float k = smooth(lim + 0.01f, lim - 0.01f, rr);
      s.alb = lerp(M.a, M.b, k);
      if (k > 0.5f) { s.type = M_METAL; s.rough = 0.25f; }
      break; }
    case P_DAPPLE: {  // dappled-grey coat: pale rings of irregular spots on a darker grey
      float n = fbm(po * 55.0f, 3), r = fbm(po * 18.0f + v3(3.1f), 2);
      s.alb = lerp(M.b, M.a, smooth(0.38f, 0.52f, n) * (0.6f + 0.4f * smooth(0.3f, 0.6f, r)));
      break; }
    case P_TIN: {  // pressed tin on a horizontal surface: bump the shading normal by the relief gradient
      const float e = 0.0006f;
      float h = tinHeight(po.x, po.z);
      float hx = (tinHeight(po.x + e, po.z) - tinHeight(po.x - e, po.z)) / (2 * e), hz = (tinHeight(po.x, po.z + e) - tinHeight(po.x, po.z - e)) / (2 * e);
      V3 nb = norm(s.n - v3(hx, 0, hz) * 0.4f);   // gentle: the bead edges must not tilt straight at the lights
      if (dot(nb, s.ng) > 0.05f) s.n = nb;
      s.alb = M.a * tinTarnish(h) * (0.8f + 0.35f * fbm(po * 7.0f, 3));   // tarnished: dark recesses, mottled patina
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
      s.alb = c * 0.85f;  // keep painted whites below 1
      break; }
    case P_STAINED: s.em = M.e * stainedGlass(M, s.u, s.v); break;   // a leaded lancet lit from behind
    case P_CHINA: chinaSurf(s, F, false); break;
    case P_TIFFANY: s.em = M.e * tiffanyGlass(s.u, s.v); break;
    case P_SLATE: if (B.type == 0) chinaSurf(s, F, true); break;
    case P_SIL:  // a lit window pane with a figure against the light: dark where the figure is
      s.em = s.em * (1 - 0.96f * silMask(m, s.u, s.v));
      break;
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
    case P_NEEDLE: {
      unsigned id = pcg(unsigned(h.prim >> 1));
      float tip = s.v;  // 0 at base, 1 at tip
      s.alb = lerp(M.a, M.b, 0.25f * h01(id) + 0.35f * tip * tip) * (0.8f + 0.4f * h01(id ^ 33u));
      s.trans = s.alb * v3(0.55f, 1.05f, 0.45f) * 0.55f;
      break; }
    case P_RUG: {  // braided oval rug: concentric rings
      float r = sqrtf(po.x * po.x + po.z * po.z * 1.35f);
      float ring = floorf(r / 0.032f);
      float ang = atan2f(po.z, po.x);
      float br = fract(r / 0.032f);
      unsigned id = pcg(unsigned(ring) * 31u + 7u);
      V3 pal[5] = {v3(0.42f, 0.06f, 0.05f), v3(0.08f, 0.2f, 0.1f), v3(0.5f, 0.42f, 0.3f), v3(0.25f, 0.08f, 0.06f), v3(0.12f, 0.1f, 0.08f)};
      V3 c = pal[id % 5];
      float braid = 0.5f + 0.5f * sinf(ang * r * 260.0f + (br > 0.5f ? 1.6f : 0.0f));
      s.alb = c * (0.55f + 0.45f * braid) * smooth(0.0f, 0.12f, br) * smooth(1.0f, 0.88f, br) + c * 0.25f;
      s.alb = s.alb * (0.85f + 0.3f * fbm(po * 200.0f, 2));
      break; }
    case P_WOOD: {
      float g = fbm(v3(po.x * 4.0f + po.z * 4.0f, po.y * 60.0f, po.z * 3.0f), 4);
      float rings = fract(g * 8.0f);
      s.alb = lerp(M.a, M.b, smooth(0.2f, 0.8f, rings) * 0.7f + g * 0.3f);
      break; }
    case P_COOKIE: {
      V3 q = po * 140.0f; float best = 9;
      for (int k = 0; k < 8; k++) { V3 c = v3(h01(k * 7 + 1) - 0.5f, h01(k * 7 + 2) - 0.5f, h01(k * 7 + 3) - 0.5f) * 5.0f; best = fminf(best, len(q - c)); }
      float chip = smooth(0.9f, 0.7f, best);
      s.alb = lerp(M.a * (0.8f + 0.4f * fbm(po * 300.0f, 3)), v3(0.06f, 0.025f, 0.012f), chip);
      if (chip > 0.5f) { s.type = M_PLASTIC; s.rough = 0.3f; }
      break; }
    case P_CLOCKFACE: {  // object coords: face in xy plane, centre at origin
      float r = sqrtf(po.x * po.x + po.y * po.y) / M.p0;
      float a = atan2f(po.y, po.x);
      float tk = fract(a / (2 * PI) * 60.0f + 0.5f); tk = fminf(tk, 1 - tk);
      float tk5 = fract(a / (2 * PI) * 12.0f + 0.5f); tk5 = fminf(tk5, 1 - tk5);
      float ink = smooth(0.06f, 0.03f, tk) * smooth(0.86f, 0.88f, r) * smooth(0.95f, 0.93f, r)
                + smooth(0.04f, 0.02f, tk5) * smooth(0.68f, 0.70f, r) * smooth(0.95f, 0.93f, r)
                + smooth(0.985f, 0.975f, r) * smooth(0.955f, 0.965f, r);
      s.alb = lerp(M.a, v3(0.02f), fminf(ink, 1.0f));
      break; }
    case P_FROST: {  // window-pane frost growing in from the frame, uv in [0,1]^2 per pane
      float dx = fminf(s.u, 1 - s.u), dy = fminf(s.v, 1 - s.v);
      float d = fminf(dx * 1.25f, dy) - 0.05f * smooth(0.25f, 0.0f, sqrtf(dx * dx + dy * dy));   // heavier in the corners
      float edge = 0.17f + 0.10f * (fbm(po * 22.0f, 3) - 0.5f) * 2.0f;                         // meandering front
      float dense = smooth(edge, edge - 0.10f, d) * (0.55f + 0.45f * fbm(po * 300.0f, 3));
      // fern-like crystal veins: ridged noise, stretched so the feathers run in from the frame
      V3 q = po * 150.0f + v3(fbm(po * 40.0f, 2) * 2.0f, 0, 0);
      float rn = 1.0f - fabsf(2.0f * fbm(q, 4) - 1.0f), veins = powf(rn, 7.0f);
      float reach = smooth(edge + 0.13f, edge - 0.02f, d);
      float fr = fminf(0.93f, fmaxf(dense, veins * reach * 0.95f));
      s.alb = v3(fr);  // frost fraction stored in alb.x for the shader
      break; }
    case P_EMBER: {
      float n1 = fbm(po * 40.0f + v3(0, time * 0.4f, time * 0.25f), 4);
      float glow = smooth(0.45f, 0.75f, n1) * M.p0;
      s.em = v3(3.5f, 0.75f, 0.12f) * glow * glow * (0.7f + 0.3f * sinf(time * 7 + po.x * 40));
      s.alb = M.a * (1 - glow);
      break; }
    case P_COAL: {
      s.alb = M.a * (0.5f + fbm(po * 300.0f, 2));
      s.n = norm(s.n + v3(vnoise(po * 250.0f) - 0.5f, vnoise(po * 250.0f + v3(5)) - 0.5f, vnoise(po * 250.0f + v3(9)) - 0.5f) * 0.5f);
      break; }
    case P_PAPER: {
      float l = fract(po.y / 0.007f);
      float ink = smooth(0.5f, 0.45f, fabsf(l - 0.5f)) * 0.0f + smooth(0.1f, 0.0f, fabsf(l - 0.5f)) * (vnoise(po * 900.0f) > 0.45f ? 1.0f : 0.0f);
      ink *= smooth(0.03f, 0.028f, fabsf(po.x));
      s.alb = lerp(M.a, v3(0.05f, 0.05f, 0.15f), ink * 0.8f);
      break; }
    default: break;
  }
  // ---- the eye must be in front of the shading normal. Interpolated normals near a silhouette or
  // across a smoothed edge, and bump patterns, can face away from it; the BSDFs divide by the view
  // cosine, so such a normal turns a surface into a blown-out glint. Blend the normal towards the
  // geometric one (which faces the eye) just far enough: (1-t) n + t ng has view cosine eps before
  // normalising, and at least eps after, since the blend is no longer than 1. Seen at a grazing
  // angle (dot(ng, wo) < eps) the blend ends at ng itself. The old rule added a fixed multiple of ng
  // instead, which fell short at grazing angles: the rails' neon and the ceiling's flecks.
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
  if (s.type == M_NEEDLE) {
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
// sample a direction; returns weight = f*cos/pdf. delta set for perfectly specular events.
__device__ V3 bsdfSample(const Surf& s, V3 wo, Rnd& R, V3& wi, bool& delta, bool& transmit) {
  delta = false; transmit = false;
  if (s.type == M_GLASS) {
    delta = true;
    V3 n = s.front ? s.ng : -s.ng;
    float eta = s.front ? s.ior : 1.0f / s.ior;
    float ci = dot(wo, n);
    float Fr = fresnelD(ci, eta);
    if (R.f() < Fr) { wi = n * (2 * ci) - wo; return v3(1); }
    float e = 1.0f / eta;
    float ct = sqrtf(fmaxf(0.f, 1 - e * e * (1 - ci * ci)));
    wi = norm(-wo * e + n * (e * ci - ct));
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
  if (s.type == M_NEEDLE) {
    float pr = lum(s.alb) / fmaxf(lum(s.alb) + lum(s.trans), 1e-6f);
    float u1 = R.f(), u2 = R.f(), r = sqrtf(u1), ph = 2 * PI * u2;
    i = v3(r * cosf(ph), r * sinf(ph), sqrtf(fmaxf(0.f, 1 - u1)));
    if (R.f() < pr) { wi = F.from(i); return s.alb / pr; }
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
  return f / pdf;
}

// ------------------------------------------------------------------ outdoors: night sky, moon, snowy village, snowfall
// The headlight's visible cone: light scattered towards the camera by a thin haze inside the spot.
// Exact ray/cone interval (forward nappe, clipped at the first hit), then a jittered 10-sample
// integral of  sigma * I * spot(angle) * phase / dist^2, with Henyey-Greenstein forward scattering
// and slowly drifting dust. Shadowing inside the beam is ignored.
__device__ __noinline__ V3 headBeam(Ray r, float tmax, Rnd& R, float time) {
  const Light& L = P.lights[P.beamLight];
  if (maxc(L.L) <= 0 || L.cosOuter < -1) return v3(0);
  V3 a = L.sdir, o = r.o - L.p, d = r.d;
  float c2 = L.cosOuter * L.cosOuter, da = dot(d, a), oa = dot(o, a);
  float t0 = 0, t1 = fminf(tmax, 3.0f);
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
    // so ct = 1 is straight through (camera looking into the lamp), where forward scattering peaks
    float ct = dot(x / dl, -d), ph = (1 - g * g) / (4 * 3.14159265f * powf(fmaxf(1 + g * g - 2 * g * ct, 1e-4f), 1.5f));
    V3 wp = r.o + r.d * t;
    float dust = 0.55f + 0.9f * vnoise(wp * 38.0f + v3(0, -time * 0.04f, time * 0.03f));
    acc += L.L * (I * spot * ph * dust / d2);
  }
  return acc * (P.beamSigma * dt);
}
__device__ V3 outside(Ray r, float time, bool withMoon) {
  V3 d = r.d;
  float el = asinf(clampf(d.y, -1, 1));
  float az = atan2f(d.x, -d.z);
  const Light& Mn = P.lights[0];  // light 0 is the moon (L_DIR)
  V3 md = Mn.p;
  float cm = dot(d, md);
  // sky gradient + moon halo
  float hz = expf(-fmaxf(el, 0.f) * 4.0f);
  V3 col = lerp(v3(0.0025f, 0.004f, 0.012f), v3(0.012f, 0.018f, 0.035f), hz);
  float ang = acosf(clampf(cm, -1, 1));
  col += v3(0.09f, 0.1f, 0.13f) * expf(-ang * 14.0f) * P.moonGlow + v3(0.01f, 0.012f, 0.018f) * expf(-ang * 2.5f);
  // stars
  {
    float sc = 260.0f; int cx = (int)floorf(az * sc / PI), cy = (int)floorf(el * sc / PI);
    unsigned hh = hcell(cx, cy, 11);
    if ((hh & 255u) < 7 && el > 0.05f) {
      float ox = (float((hh >> 8) & 255u) / 255.0f), oy = (float((hh >> 16) & 255u) / 255.0f);
      float px = az * sc / PI - cx - ox, py = el * sc / PI - cy - oy;
      float tw = 0.6f + 0.4f * sinf(time * (3 + (hh & 7)) + (hh >> 3));
      col += v3(0.8f, 0.85f, 1.0f) * expf(-(px * px + py * py) * 400.0f) * 1.2f * tw;
    }
  }
  // moon disc with a shadowy sleigh crossing it near the end
  if (withMoon && cm > Mn.r) {
    V3 mr = norm(cross(md, v3(0, 1, 0))), mu = cross(mr, md);
    float sr = sqrtf(1 - Mn.r * Mn.r);
    float x = dot(d, mr) / sr, y = dot(d, mu) / sr;
    float mare = fbm(v3(x * 2.2f + 3.0f, y * 2.2f, 1.3f), 5);
    float crater = fbm(v3(x * 9.0f, y * 9.0f, 4.1f), 3);
    V3 mc = v3(1.45f, 1.5f, 1.6f) * (0.82f - 0.45f * smooth(0.45f, 0.62f, mare) + 0.12f * crater) * (1.0f - 0.18f * (x * x + y * y));
    float sl = 0;
    if (P.sleigh > 0 && P.sleigh < 1) {  // Santa's sleigh and reindeer in silhouette, flying left to right
      float X = (x - (-2.3f + 4.6f * P.sleigh)) / 1.25f, Y = (y - (-0.28f + 0.42f * P.sleigh)) / 1.25f;
      float rot = 0.18f; float Xr = X * cosf(rot) + Y * sinf(rot), Yr = -X * sinf(rot) + Y * cosf(rot); X = Xr; Y = Yr;
      auto ell = [&](float cx, float cy, float rx, float ry) { float a = (X - cx) / rx, b = (Y - cy) / ry; return a * a + b * b < 1 ? 1.f : 0.f; };
      auto seg = [&](float ax, float ay, float bx, float by, float w) {
        float px = X - ax, py = Y - ay, dx = bx - ax, dy = by - ay; float h = clampf((px * dx + py * dy) / (dx * dx + dy * dy), 0, 1);
        float ex = px - dx * h, ey = py - dy * h; return ex * ex + ey * ey < w * w ? 1.f : 0.f; };
      // sleigh body, curled front, runners
      sl = fmaxf(sl, (X > -0.18f && X < 0.1f && Y > -0.04f && Y < 0.05f - 0.25f * fmaxf(0.f, X - 0.0f)) ? 1.f : 0.f);
      sl = fmaxf(sl, ell(-0.16f, 0.05f, 0.04f, 0.07f));
      sl = fmaxf(sl, seg(-0.2f, -0.075f, 0.16f, -0.075f, 0.008f));
      sl = fmaxf(sl, seg(0.16f, -0.075f, 0.19f, -0.04f, 0.008f));
      sl = fmaxf(sl, seg(-0.12f, -0.04f, -0.12f, -0.075f, 0.007f));
      sl = fmaxf(sl, seg(0.05f, -0.04f, 0.05f, -0.075f, 0.007f));
      // Santa (body, head, hat) and his sack
      sl = fmaxf(sl, ell(-0.06f, 0.08f, 0.045f, 0.06f));
      sl = fmaxf(sl, ell(-0.055f, 0.155f, 0.025f, 0.025f));
      sl = fmaxf(sl, seg(-0.065f, 0.17f, -0.1f, 0.2f, 0.012f));
      sl = fmaxf(sl, ell(-0.15f, 0.1f, 0.05f, 0.055f));
      // reins and four reindeer, legs galloping
      for (int k = 0; k < 4; k++) {
        float rx = 0.36f + k * 0.21f, ry = 0.02f + k * 0.03f + 0.012f * sinf(time * 10 + k * 1.3f);
        sl = fmaxf(sl, ell(rx, ry, 0.07f, 0.026f));
        sl = fmaxf(sl, seg(rx + 0.055f, ry + 0.01f, rx + 0.085f, ry + 0.05f, 0.01f));   // neck
        sl = fmaxf(sl, ell(rx + 0.098f, ry + 0.055f, 0.022f, 0.012f));                // head
        sl = fmaxf(sl, seg(rx + 0.085f, ry + 0.065f, rx + 0.07f, ry + 0.105f, 0.004f)); // antlers
        sl = fmaxf(sl, seg(rx + 0.075f, ry + 0.09f, rx + 0.095f, ry + 0.1f, 0.004f));
        float g = sinf(time * 10 + k * 1.3f);
        sl = fmaxf(sl, seg(rx + 0.045f, ry - 0.01f, rx + 0.07f + 0.03f * g, ry - 0.06f, 0.006f));
        sl = fmaxf(sl, seg(rx + 0.03f, ry - 0.01f, rx + 0.05f - 0.02f * g, ry - 0.06f, 0.006f));
        sl = fmaxf(sl, seg(rx - 0.045f, ry - 0.01f, rx - 0.07f - 0.03f * g, ry - 0.055f, 0.006f));
        sl = fmaxf(sl, seg(rx - 0.03f, ry - 0.01f, rx - 0.05f + 0.02f * g, ry - 0.06f, 0.006f));
        sl = fmaxf(sl, seg(rx - 0.21f + 0.06f, ry - 0.025f, rx - 0.06f, ry + 0.0f, 0.003f));  // traces
      }
      sl = fmaxf(sl, seg(0.08f, 0.03f, 0.3f, 0.02f, 0.003f));
    }
    col = lerp(mc, col * 0.6f, sl);
  }
  // land: snowy hills, a pine tree line, a farmhouse with warm windows
  float hill = -0.035f + 0.025f * sinf(az * 3.1f + 1.0f) + 0.012f * sinf(az * 7.3f) + 0.01f * fbm(v3(az * 4, 0, 0), 3);
  float pine = 0;
  {
    float pc = az * 38.0f; float ci = floorf(pc); float fx = pc - ci;
    unsigned hh = hcell((int)ci, 1, 21);
    float hgt = (h01(hh) > 0.35f) ? 0.02f + 0.035f * h01(hh ^ 5u) : 0.0f;
    float w = 0.45f * (1 - fminf(1.f, (el - hill) / fmaxf(hgt, 1e-4f)));
    pine = (hgt > 0 && fabsf(fx - 0.5f) < w && el - hill < hgt) ? 1.0f : 0.0f;
  }
  if (el < hill) {
    float k = (hill - el);
    V3 snow = v3(0.03f, 0.04f, 0.065f) * (0.75f + 0.25f * fbm(v3(az * 30, el * 200, 0), 3)) * (0.6f + 0.4f * expf(-k * 8));
    col = snow;
  } else if (pine > 0) {
    col = v3(0.004f, 0.006f, 0.01f);
  }
  // farmhouse (a box silhouette) with two glowing windows
  {
    float hx = az - 0.32f, hy = el - hill;
    if (fabsf(hx) < 0.06f && hy > -0.005f && hy < 0.035f - fabsf(hx) * 0.25f) {
      col = (hy > 0.022f - fabsf(hx) * 0.25f) ? v3(0.04f, 0.045f, 0.06f) : v3(0.006f, 0.005f, 0.006f);
      for (int k = 0; k < 2; k++) {
        float wx = hx - (k ? 0.025f : -0.025f), wy = hy - 0.01f;
        if (fabsf(wx) < 0.007f && fabsf(wy) < 0.006f) col = v3(1.2f, 0.62f, 0.22f);
      }
    }
  }
  // falling snow: flakes on vertical planes beyond the window (z = zw - D)
  if (P.snow > 0) {
    const float zw = -2.62f;
    for (int L = 0; L < 6; L++) {
      float D = 0.35f * powf(1.8f, (float)L);
      float zp = zw - D;
      if (r.d.z >= -1e-4f) break;
      float t = (zp - r.o.z) / r.d.z;
      V3 q = r.o + r.d * t;
      float cs = 0.07f * (1 + 0.8f * L);
      float fall = time * (0.32f + 0.04f * L);
      float qy = q.y + fall, qx = q.x + 0.05f * sinf(time * 0.3f + L) + 0.08f * time;
      int cx = (int)floorf(qx / cs), cy = (int)floorf(qy / cs);
      for (int oy = 0; oy <= 1; oy++) for (int ox = 0; ox <= 1; ox++) {
        int ix = cx + ox - 0, iy = cy + oy - 0;
        float fx0 = qx / cs - cx, fy0 = qy / cs - cy;
        unsigned hh = hcell(ix, iy, 100 + L);
        if ((hh & 3u) <= 1u) continue;
        float px = h01(hh) + (ix - cx), py = h01(hh ^ 0x9e37u) + (iy - cy);
        px += 0.12f * sinf(time * (1.1f + h01(hh ^ 7u)) + h01(hh ^ 3u) * 6.28f);
        float rr = (0.003f + 0.005f * h01(hh ^ 11u)) * (1 + 0.5f * L) / cs;
        float dx = fx0 - px, dy = fy0 - py;
        float dd = (dx * dx + dy * dy) / (rr * rr);
        float a = expf(-dd * 1.8f);
        if (a > 0.004f) {
          V3 flake = v3(0.12f, 0.13f, 0.17f) + v3(0.25f, 0.14f, 0.06f) * expf(-D * 1.2f);  // warm spill near the window
          col = lerp(col, flake * P.snow, fminf(a * 0.9f, 1.0f));
        }
      }
    }
  }
  return col;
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
__device__ float lightTarget(const Light& L, V3 p, V3 n, bool twoSided) {
  if (L.type == L_DIR) { float c = dot(n, L.p); if (twoSided) c = fabsf(c); return fmaxf(c, 0.f) * lum(L.L) * 2 * PI * (1 - L.r); }
  V3 dv = L.p - p; float d2 = dot(dv, dv);
  if (d2 < L.r * L.r * 1.0001f) return 0;
  float id = rsqrtf(d2); V3 w = dv * id;
  float c = dot(n, w); if (twoSided) c = fabsf(c);
  float om = PI * L.r * L.r / d2;  // small-angle solid angle
  float sp = 1;
  if (L.cosOuter > -1.5f) sp = smooth(L.cosOuter, L.cosInner, -dot(w, L.sdir)) * 0.97f + 0.03f;
  return fmaxf(c + 0.05f, 0.f) * lum(L.L) * om * sp;
}
// next event estimation with RIS; returns radiance contribution (already multiplied by BSDF)
__device__ V3 sampleLights(const Surf& s, V3 wo, float time, Rnd& R) {
  bool two = (s.type == M_NEEDLE);
  V3 p = s.p + s.ng * 2e-4f;
  // spatial cell
  int cx = (int)clampf(floorf((s.p.x - G.lo.x) / G.cell), 0, G.nx - 1);
  int cy = (int)clampf(floorf((s.p.y - G.lo.y) / G.cell), 0, G.ny - 1);
  int cz = (int)clampf(floorf((s.p.z - G.lo.z) / G.cell), 0, G.nz - 1);
  int cell = (cz * G.ny + cy) * G.nx + cx;
  int nc = G.cnt[cell];
  const int* lst = G.idx + cell * G.K;
  const int M = 12;
  float wsum = 0; int pick = -1; float pickT = 0;
  for (int k = 0; k < M; k++) {
    int li;
    bool fromGrid = nc > 0 && (k & 1);
    if (fromGrid) li = lst[min((int)(R.f() * nc), nc - 1)];
    else li = powerPick(R.f());
    // mixture pdf
    float pg = 0;
    if (nc > 0 && li < G.maskWords * 32) { if ((G.mask[cell * G.maskWords + (li >> 5)] >> (li & 31)) & 1u) pg = 1.0f / nc; }
    float psrc = nc > 0 ? 0.5f * powerPdf(li) + 0.5f * pg : powerPdf(li);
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
    skip = L.pad0;  // sphere primitive of the bulb (or -1)
  }
  if (maxc(Le) <= 0) return v3(0);
  float pdfb;
  V3 f = bsdfEval(s, wo, wi, pdfb);
  if (maxc(f) <= 0) return v3(0);
  V3 Tr = shadow(Ray{p + wi * 1e-4f, wi}, time, tmax, skip);
  if (maxc(Tr) <= 0) return v3(0);
  return f * Le * Tr * (W / pdfd);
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
__global__ void renderKernel() {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= P.W || y >= P.H) return;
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
    bool countEmit = true, diffuseSeen = false; int diffDepth = 0, passes = 0;
    for (int bounce = 0; bounce < 10 && passes < 24; passes++) {
      Hit h;
      bool hitAny = trace(r, time, h);
      if (passes == 0 && P.beamSigma > 0) LB += T * headBeam(r, hitAny ? h.t : 8.0f, R, time);
      if (!hitAny) {
        V3 env = outside(r, time, countEmit) * P.envScale;
        if (diffuseSeen) LA += T * env; else LB += T * env;
        if (!diffuseSeen) { alb = alb + v3(0); }
        break;
      }
      Surf s; getSurf(h, r, time, s);
      V3 wo = -r.d;
      if (passes == 0) { depth = h.t; }
      if (s.type == M_FLAME) {
        if (countEmit) { V3 e = s.em * (0.55f + 0.45f * fbm(s.po * 9.0f + v3(0, -time * 2.2f, time * 0.7f), 4));
          float shape = smooth(0.0f, 0.25f, s.v) * smooth(1.0f, 0.55f, s.v) * smooth(0.5f, 0.15f, fabsf(s.u - 0.5f) + 0.25f * s.v * s.v);
          float n2 = fbm(v3(s.u * 6.0f, s.v * 4.0f - time * 3.0f, s.po.x * 3 + s.po.z * 3), 4);
          e = e * (shape * smooth(0.25f, 0.65f, n2 * (1.3f - s.v)));
          if (diffuseSeen) LA += T * e; else LB += T * e; }
        r.o = s.p + r.d * 1e-4f; continue;
      }
      if (s.type == M_EMIT || s.type == M_WINDOWLIT) {
        V3 Le = s.light >= 0 ? P.lights[s.light].L : s.em;
        if (s.light >= 0) { float c = fabsf(dot(s.n, wo)); Le = Le * (0.55f + 0.7f * c * c); }
        if (countEmit || !s.nee) { if (diffuseSeen) LA += T * Le; else LB += T * Le; }
        if (!diffuseSeen && bounce == 0) { alb = v3(1); nrm = s.n; }
        break;
      }
      if (s.type == M_THIN && s.alb.x > 0.02f) {  // frosted part of a window pane
        // frost scatters both ways, so it glows with the moonlit sky behind it
        if (R.f() < s.alb.x) { s.type = M_NEEDLE; s.alb = v3(0.42f, 0.46f, 0.52f); s.trans = v3(0.48f, 0.52f, 0.58f); }
        else s.alb = v3(0);
      }
      // emission of non-light materials (embers)
      if (maxc(s.em) > 0) { if (diffuseSeen) LA += T * s.em; else LB += T * s.em; }
      bool isDelta = (s.type == M_GLASS || s.type == M_THIN || (s.type == M_METAL && s.rough < 0.07f));
      if (!isDelta) {
        if (!diffuseSeen) {
          diffuseSeen = true;
          V3 a = (s.type == M_METAL) ? s.alb : s.alb + v3(0.04f);
          alb = T * a; nrm = s.n;
          if (lum(alb) < 1e-3f) alb = v3(1e-3f);
          T = T / alb;  // demodulate: LA is irradiance-like, remodulated after denoising
        }
        V3 Ld = sampleLights(s, wo, time, R);
        V3 c = T * Ld;
        if (diffDepth > 0) { float m = maxc(c); if (m > 6.0f) c = c * (6.0f / m); }
        LA += c;
        diffDepth++;
        if (diffDepth >= P.maxDepth) break;
      }
      V3 wi; bool delta, trans;
      V3 w = bsdfSample(s, wo, R, wi, delta, trans);
      if (maxc(w) <= 0) break;
      T = T * w;
      countEmit = delta;
      bounce++;
      if (bounce >= 3) { float q = fminf(0.95f, maxc(T) * (diffuseSeen ? lum(alb) * 3 + 0.3f : 1.0f)); if (R.f() > q) break; T = T / q; }
      V3 off = (dot(wi, s.ng) >= 0 ? s.ng : -s.ng) * 2e-4f;
      r = Ray{s.p + off, wi};
    }
    if (!(LA.x == LA.x) || !(LA.y == LA.y) || !(LA.z == LA.z)) LA = v3(0);
    if (!(LB.x == LB.x) || !(LB.y == LB.y) || !(LB.z == LB.z)) LB = v3(0);
    if (!diffuseSeen) alb = v3(0);
    sumA += LA; sumB += LB; sumAlb += alb; sumN += nrm; sumD += depth; sumL2 += lum(LA) * lum(LA);
  }
  float4 a = P.accA[pix], b = P.accB[pix], c = P.accAlb[pix], d = P.accNrm[pix];
  P.accA[pix] = make_float4(a.x + sumA.x, a.y + sumA.y, a.z + sumA.z, a.w + P.spp);
  P.accB[pix] = make_float4(b.x + sumB.x, b.y + sumB.y, b.z + sumB.z, b.w + sumL2);
  P.accAlb[pix] = make_float4(c.x + sumAlb.x, c.y + sumAlb.y, c.z + sumAlb.z, c.w + sumD);
  P.accNrm[pix] = make_float4(d.x + sumN.x, d.y + sumN.y, d.z + sumN.z, d.w);
}
