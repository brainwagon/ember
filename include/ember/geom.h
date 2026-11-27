// geom.h - procedural modelling toolkit (host): triangle soup, parametric surfaces, boxes, transforms
#pragma once
#include "vec.h"
#include <vector>
#include <functional>
#include <random>

struct TriH { V3 p[3]; V3 n[3]; float uv[6]; int mat; };
struct Mesh { std::vector<TriH> t; };
struct SphH { V3 c; float r; int mat; int light; };

// ---------- transforms
inline M34 Mid() { return M34{{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}}; }
inline M34 Mt(V3 t) { return M34{{1, 0, 0, t.x, 0, 1, 0, t.y, 0, 0, 1, t.z}}; }
inline M34 Ms(float s) { return M34{{s, 0, 0, 0, 0, s, 0, 0, 0, 0, s, 0}}; }
inline M34 Ms3(V3 s) { return M34{{s.x, 0, 0, 0, 0, s.y, 0, 0, 0, 0, s.z, 0}}; }
inline M34 Mrx(float a) { float c = cosf(a), s = sinf(a); return M34{{1, 0, 0, 0, 0, c, -s, 0, 0, s, c, 0}}; }
inline M34 Mry(float a) { float c = cosf(a), s = sinf(a); return M34{{c, 0, s, 0, 0, 1, 0, 0, -s, 0, c, 0}}; }
inline M34 Mrz(float a) { float c = cosf(a), s = sinf(a); return M34{{c, -s, 0, 0, s, c, 0, 0, 0, 0, 1, 0}}; }
inline M34 operator*(const M34& a, const M34& b) {
  M34 r;
  for (int i = 0; i < 3; i++)
    for (int j = 0; j < 4; j++) {
      float s = (j == 3) ? a.m[i * 4 + 3] : 0.f;
      for (int k = 0; k < 3; k++) s += a.m[i * 4 + k] * b.m[k * 4 + j];
      r.m[i * 4 + j] = s;
    }
  return r;
}
inline M34 minv(const M34& M) {
  const float* m = M.m;
  float a = m[0], b = m[1], c = m[2], d = m[4], e = m[5], f = m[6], g = m[8], h = m[9], i = m[10];
  float A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g;
  float det = a * A + b * B + c * C, r = 1.0f / det;
  M34 o;
  o.m[0] = A * r; o.m[1] = -(b * i - c * h) * r; o.m[2] = (b * f - c * e) * r;
  o.m[4] = B * r; o.m[5] = (a * i - c * g) * r; o.m[6] = -(a * f - c * d) * r;
  o.m[8] = C * r; o.m[9] = -(a * h - b * g) * r; o.m[10] = (a * e - b * d) * r;
  V3 t = {m[3], m[7], m[11]};
  for (int k = 0; k < 3; k++) o.m[k * 4 + 3] = -(o.m[k * 4] * t.x + o.m[k * 4 + 1] * t.y + o.m[k * 4 + 2] * t.z);
  return o;
}
// frame from origin + forward axis (x) + up hint: maps local x->fwd, y->up, z->side
inline M34 Mframe(V3 o, V3 fwd, V3 up) {
  V3 x = norm(fwd), z = norm(cross(x, up)), y = cross(z, x);
  return M34{{x.x, y.x, z.x, o.x, x.y, y.y, z.y, o.y, x.z, y.z, z.z, o.z}};
}

// ---------- primitives
inline void tri(Mesh& m, V3 a, V3 b, V3 c, int mat) {
  V3 n = norm(cross(b - a, c - a));
  TriH t{{a, b, c}, {n, n, n}, {0, 0, 1, 0, 0, 1}, mat};
  m.t.push_back(t);
}
// quad: corners a, b, c, d in order, two triangles a-b-c and a-c-d.  Texture coordinates: a (0,0), b (1,0), c (1,1), d (0,1),
// so an image (v = 1 at its top) shows once, with a at its bottom left, b bottom right, c top right and d top left.
// box() and extrude() build their faces with quadFlat, which keeps the uvs tri() gives (a quad's faces share no one mapping)
inline void quadFlat(Mesh& m, V3 a, V3 b, V3 c, V3 d, int mat) { tri(m, a, b, c, mat); tri(m, a, c, d, mat); }
inline void quad(Mesh& m, V3 a, V3 b, V3 c, V3 d, int mat) {
  quadFlat(m, a, b, c, d, mat);
  static const float uv0[6] = {0, 0, 1, 0, 1, 1}, uv1[6] = {0, 0, 1, 1, 0, 1};
  size_t n = m.t.size();
  for (int q = 0; q < 6; q++) { m.t[n - 2].uv[q] = uv0[q]; m.t[n - 1].uv[q] = uv1[q]; }
}

// generic parametric surface: P(u,v) with u,v in [0,1]; normals by finite differences, smooth across
// the grid. With creaseV, a grid line where the surface turns by more than CREASE_DEG along v (the
// corner of a lathe profile: a cylinder's rim, the shoulder of a band) keeps a separate normal on each
// side, so a hard edge stays hard. Smoothing across such edges made them shade as rounded mirrors that
// picked up the lights around them (a metal tube's rim and bands). Only v,
// and only on request: round tubes and coarse revolves are meant to look smooth around, and gentle
// bends up to CREASE_DEG (rolled rims, shades, domes) stay smooth.
const float CREASE_DEG = 50.0f;
inline void param(Mesh& m, const M34& X, int nu, int nv, int mat, std::function<V3(float, float)> P,
                  bool flip = false, float uscale = 1, float vscale = 1, bool creaseV = false) {
  const int NV = (nu + 1) * (nv + 1);
  std::vector<V3> pos(NV), tu0(NV), tu1(NV), tv0(NV), tv1(NV);   // one-sided tangents towards -u, +u, -v, +v
  std::vector<unsigned char> crease(NV, 0);                     // 1: the surface creases across v here
  const float h = 1e-3f, cosC = cosf(CREASE_DEG * 3.14159265f / 180.0f);
  auto bent = [&](V3 a, V3 b) { float la = len(a), lb = len(b); return la > 0 && lb > 0 && dot(a, b) < cosC * la * lb; };
  for (int j = 0; j <= nv; j++)
    for (int i = 0; i <= nu; i++) {
      int k = j * (nu + 1) + i;
      float u = float(i) / nu, v = float(j) / nv;
      V3 p = P(u, v);
      tu0[k] = i > 0 ? p - P(u - h, v) : v3(0); tu1[k] = i < nu ? P(u + h, v) - p : v3(0);
      tv0[k] = j > 0 ? p - P(u, v - h) : v3(0); tv1[k] = j < nv ? P(u, v + h) - p : v3(0);
      crease[k] = creaseV && j > 0 && j < nv && bent(tv0[k], tv1[k]);
      pos[k] = xfP(X, p);
    }
  // normal at grid point (i, j) as seen from the quad that lies towards (su, sv) = (+-1, +-1)
  auto cornerN = [&](int i, int j, int su, int sv) {
    int k = j * (nu + 1) + i;
    V3 du = tu0[k] + tu1[k];
    V3 dv = crease[k] ? (sv > 0 ? tv1[k] : tv0[k]) : tv0[k] + tv1[k];
    V3 n = cross(du, dv);
    float lu = len(du), lv = len(dv);
    // degenerate: a pole (one tangent collapses to rounding noise, e.g. the axis of a revolve) or parallel
    // tangents. Sample the normal just inside this quad instead.
    if (lu <= 1e-4f * lv || lv <= 1e-4f * lu || len(n) <= 1e-6f * lu * lv) {
      float uq = (i + 0.25f * su) / nu, vq = (j + 0.25f * sv) / nv;
      n = cross(P(uq + h, vq) - P(uq - h, vq), P(uq, vq + h) - P(uq, vq - h));
      if (len(n) == 0) n = v3(0, 1, 0);
    }
    n = norm(xfV(X, norm(n)));
    return flip ? -n : n;
  };
  for (int j = 0; j < nv; j++)
    for (int i = 0; i < nu; i++) {
      int a = j * (nu + 1) + i, b = a + 1, c = a + nu + 2, d = a + nu + 1;
      V3 na = cornerN(i, j, 1, 1), nb = cornerN(i + 1, j, -1, 1), nc = cornerN(i + 1, j + 1, -1, -1), nd = cornerN(i, j + 1, 1, -1);
      float ua = float(i) / nu * uscale, ub = float(i + 1) / nu * uscale, va = float(j) / nv * vscale, vb = float(j + 1) / nv * vscale;
      auto add = [&](int x, int y, int z, V3 nx, V3 ny, V3 nz, float ux, float vx, float uy, float vy, float uz, float vz) {
        V3 gn = cross(pos[y] - pos[x], pos[z] - pos[x]);
        if (len(gn) < 1e-14f) return;
        TriH t;
        if (!flip) { t.p[0] = pos[x]; t.p[1] = pos[y]; t.p[2] = pos[z]; t.n[0] = nx; t.n[1] = ny; t.n[2] = nz;
          float uv[6] = {ux, vx, uy, vy, uz, vz}; for (int q = 0; q < 6; q++) t.uv[q] = uv[q]; }
        else { t.p[0] = pos[x]; t.p[1] = pos[z]; t.p[2] = pos[y]; t.n[0] = nx; t.n[1] = nz; t.n[2] = ny;
          float uv[6] = {ux, vx, uz, vz, uy, vy}; for (int q = 0; q < 6; q++) t.uv[q] = uv[q]; }
        t.mat = mat; m.t.push_back(t);
      };
      add(a, b, c, na, nb, nc, ua, va, ub, va, ub, vb);
      add(a, c, d, na, nc, nd, ua, va, ub, vb, ua, vb);
    }
}
// axis-aligned box (in X's frame), centre c, half extents h, flat normals
inline void box(Mesh& m, const M34& X, V3 c, V3 h, int mat) {
  V3 p[8];
  for (int i = 0; i < 8; i++) p[i] = xfP(X, c + v3((i & 1) ? h.x : -h.x, (i & 2) ? h.y : -h.y, (i & 4) ? h.z : -h.z));
  int f[6][4] = {{0, 2, 3, 1}, {4, 5, 7, 6}, {0, 1, 5, 4}, {2, 6, 7, 3}, {0, 4, 6, 2}, {1, 3, 7, 5}};
  for (auto& q : f) quadFlat(m, p[q[0]], p[q[1]], p[q[2]], p[q[3]], mat);
}
inline float sgnpow(float x, float e) { return (x < 0 ? -1.f : 1.f) * powf(fabsf(x), e); }
// superquadric "rounded box": exponent e small -> boxy (0.1..0.3), 1 -> ellipsoid
inline void rbox(Mesh& m, const M34& X, V3 c, V3 h, float e, int mat, int nu = 32, int nv = 16) {
  param(m, X, nu, nv, mat, [=](float u, float v) {
    float th = u * 6.2831853f, ph = (v - 0.5f) * 3.14159265f;
    float cp = cosf(ph), sp = sinf(ph);
    return c + v3(h.x * sgnpow(cp, e) * sgnpow(cosf(th), e), h.y * sgnpow(sp, e), -h.z * sgnpow(cp, e) * sgnpow(sinf(th), e));
  });
}
// --- rounded edges. A rounded rectangle in xz, half extents (a, b) for its sharp core, traced from the
// +x side turning towards +z (+x, +z, -x, -z): u in [0,1] runs over 4 (na + 1) equal steps, one
// per side and na per corner, so grid lines fall on the joints between flats and arcs. q is the point on
// the sharp core, n the outward normal; the outline at radius r is q + n r.
inline void rrect(float u, int na, float a, float b, V3& q, V3& n) {
  const int per = na + 1, N = 4 * per;
  const float f = fminf(fmaxf(u, 0.f), 1.f) * N; const int j = std::min((int)f, N - 1), k = j / per, i = j % per;
  const float t = f - j;
  auto cnr = [&](int c) { c &= 3; return v3(c == 0 || c == 3 ? a : -a, 0, c < 2 ? b : -b); };
  const float th = (i == 0 ? k : k + (i - 1 + t) / na) * 1.5707963f;
  n = v3(cosf(th), 0, sinf(th));
  q = i == 0 ? lerp(cnr(k - 1), cnr(k), t) : cnr(k);
}
// arc length along that outline (radius r) from u = 0 to u
inline float rrectLen(float u, int na, float a, float b, float r) {
  const int per = na + 1, N = 4 * per;
  const float f = fminf(fmaxf(u, 0.f), 1.f) * N; float s = 0;
  for (int j = 0; j < N && j < f; j++) {
    const float t = fminf(f - j, 1.f), k = j / per;
    s += t * (j % per ? 1.5707963f * r / na : 2 * ((int)k & 1 ? a : b));
  }
  return s;
}
// does P's (du x dv) point against `out` at (u, v)? (then param must flip it)
inline bool facesIn(const std::function<V3(float, float)>& P, float u, float v, V3 out) {
  const float e = 1e-3f; return dot(cross(P(u + e, v) - P(u - e, v), P(u, v + e) - P(u, v - e)), out) < 0;
}
// a box with every edge and corner rounded to radius r (a smaller box grown by a sphere), centre c and
// half extents h; r is held below the smallest half extent
inline void roundBox(Mesh& m, const M34& X, V3 c, V3 h, float r, int mat, int na = 4) {
  r = fminf(r, 0.96f * fminf(h.x, fminf(h.y, h.z)));
  const V3 hi = h - v3(r);
  const int nv = 3 + 2 * na;
  auto P = [=](float u, float v) {
    V3 q, n; rrect(u, na, hi.x, hi.z, q, n);
    const float f = fminf(fmaxf(v, 0.f), 1.f) * nv; const int j = std::min((int)f, nv - 1); const float t = f - j;
    if (j == 0) return c + q * t - v3(0, h.y, 0);                                // bottom, from the centre out
    if (j == nv - 1) return c + q * (1 - t) + v3(0, h.y, 0);                     // top, to the centre
    if (j == na + 1) return c + q + n * r + v3(0, -hi.y + 2 * hi.y * t, 0);      // the sides
    const bool lo = j <= na;
    const float ph = lo ? -1.5707963f + (j - 1 + t) / na * 1.5707963f : (j - na - 2 + t) / na * 1.5707963f;
    return c + q + n * (r * cosf(ph)) + v3(0, (lo ? -hi.y : hi.y) + r * sinf(ph), 0);
  };
  param(m, X, 4 * (na + 1), nv, mat, P, facesIn(P, 0.5f / (4 * (na + 1)), 0.5f, v3(1, 0, 0)));
}
// a ring round a rounded rectangle (core half extents a, b, path radius rc, centre c): its cross-section
// is a rounded rectangle w across (outwards from the path) by hh up, half sizes, corner radius r. rc > w.
inline void ringSweep(Mesh& m, const M34& X, V3 c, float a, float b, float rc, float w, float hh, float r, int mat, int na = 4) {
  r = fminf(r, 0.96f * fminf(w, hh));
  auto P = [=](float u, float v) {
    V3 q, n, q2, n2; rrect(u, na, a, b, q, n); rrect(v, na, w - r, hh - r, q2, n2);
    const V3 s = q2 + n2 * r;   // (out, -, up)
    return c + q + n * (rc + s.x) + v3(0, s.z, 0);
  };
  param(m, X, 4 * (na + 1), 4 * (na + 1), mat, P, facesIn(P, 0.5f / (4 * (na + 1)), 0.5f / (4 * (na + 1)), v3(1, 0, 0)));
}
// surface of revolution around local y: profile r(v), y(v), piecewise linear; corners that turn by
// more than CREASE_DEG are hard edges (cylinder rims), gentler ones are smoothed
inline void revolve(Mesh& m, const M34& X, int nu, const std::vector<float>& rs, const std::vector<float>& ys, int mat) {
  int nv = (int)rs.size() - 1;
  param(m, X, nu, nv, mat, [=](float u, float v) {
    float fv = v * nv; int k = std::min((int)fv, nv - 1); float f = fv - k;
    float r = rs[k] + (rs[k + 1] - rs[k]) * f, y = ys[k] + (ys[k + 1] - ys[k]) * f;
    float th = u * 6.2831853f;
    return v3(r * cosf(th), y, -r * sinf(th));
  }, false, 1, 1, true);   // profile corners sharper than CREASE_DEG stay sharp
}
inline void cyl(Mesh& m, const M34& X, float r, float y0, float y1, int mat, int nu = 24, bool caps = true) {
  if (caps) revolve(m, X, nu, {0, r, r, 0}, {y0, y0, y1, y1}, mat);
  else revolve(m, X, nu, {r, r}, {y0, y1}, mat);
}
// tube along a polyline with per-point radius (parallel-transport frames)
inline void tube(Mesh& m, const std::vector<V3>& pts, const std::vector<float>& rad, int sides, int mat, bool caps = false) {
  int n = (int)pts.size();
  if (n < 2) return;
  std::vector<V3> T(n), N(n), B(n);
  for (int i = 0; i < n; i++) T[i] = norm(pts[std::min(i + 1, n - 1)] - pts[std::max(i - 1, 0)]);
  V3 up = fabsf(T[0].y) < 0.9f ? v3(0, 1, 0) : v3(1, 0, 0);
  N[0] = norm(cross(T[0], up)); B[0] = cross(T[0], N[0]);
  for (int i = 1; i < n; i++) {
    V3 b = cross(T[i - 1], T[i]);
    if (len(b) < 1e-6f) N[i] = N[i - 1];
    else { b = norm(b); float a = acosf(clampf(dot(T[i - 1], T[i]), -1, 1));
      V3 v = N[i - 1]; N[i] = v * cosf(a) + cross(b, v) * sinf(a) + b * dot(b, v) * (1 - cosf(a)); }
    N[i] = norm(N[i] - T[i] * dot(N[i], T[i])); B[i] = cross(T[i], N[i]);
  }
  param(m, Mid(), sides, n - 1, mat, [&, n](float u, float v) {
    float fv = v * (n - 1); int k = std::min((int)fv, n - 2); float f = fv - k;
    V3 p = lerp(pts[k], pts[k + 1], f), nn = norm(lerp(N[k], N[k + 1], f)), bb = norm(lerp(B[k], B[k + 1], f));
    float r = rad[k] + (rad[k + 1] - rad[k]) * f, th = u * 6.2831853f;
    return p + (nn * cosf(th) + bb * sinf(th)) * r;
  }, true, 1, (float)n);
  if (caps) {
    for (int e = 0; e < 2; e++) {
      int k = e ? n - 1 : 0;
      for (int s = 0; s < sides; s++) {
        float a0 = s * 6.2831853f / sides, a1 = (s + 1) * 6.2831853f / sides;
        V3 p0 = pts[k] + (N[k] * cosf(a0) + B[k] * sinf(a0)) * rad[k], p1 = pts[k] + (N[k] * cosf(a1) + B[k] * sinf(a1)) * rad[k];
        if (e) tri(m, pts[k], p0, p1, mat); else tri(m, pts[k], p1, p0, mat);
      }
    }
  }
}
// prism from a 2D polygon (x,y) extruded along z from -d to d, with optional bevel scale on the front face
inline void extrude(Mesh& m, const M34& X, const std::vector<float>& xy, float d, int mat, float frontScale = 1.0f, float frontZ = 0) {
  int n = (int)xy.size() / 2;
  // caps are fans from the polygon's centroid (profiles need not contain the local origin)
  float cx = 0, cy = 0; for (int i = 0; i < n; i++) { cx += xy[2 * i]; cy += xy[2 * i + 1]; } cx /= n; cy /= n;
  V3 c0 = v3(cx, cy, -d), c1 = v3(cx * frontScale, cy * frontScale, d + frontZ);
  for (int i = 0; i < n; i++) {
    int j = (i + 1) % n;
    V3 a = v3(xy[2 * i], xy[2 * i + 1], -d), b = v3(xy[2 * j], xy[2 * j + 1], -d);
    V3 a1 = v3(xy[2 * i] * frontScale, xy[2 * i + 1] * frontScale, d), b1 = v3(xy[2 * j] * frontScale, xy[2 * j + 1] * frontScale, d);
    tri(m, xfP(X, c0), xfP(X, b), xfP(X, a), mat);
    tri(m, xfP(X, c1), xfP(X, a1), xfP(X, b1), mat);
    quadFlat(m, xfP(X, a), xfP(X, b), xfP(X, b1), xfP(X, a1), mat);
  }
}
inline void append(Mesh& dst, const Mesh& src, const M34& X) {
  for (auto t : src.t) {
    for (int k = 0; k < 3; k++) { t.p[k] = xfP(X, t.p[k]); t.n[k] = norm(xfV(X, t.n[k])); }
    dst.t.push_back(t);
  }
}
struct Rng {
  std::mt19937 g;
  explicit Rng(unsigned s) : g(s) {}
  float u() { return std::uniform_real_distribution<float>(0, 1)(g); }
  float r(float a, float b) { return a + (b - a) * u(); }
  int i(int n) { return int(u() * n) % n; }
};
