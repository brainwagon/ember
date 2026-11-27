// vec.h - small vector math shared by host and device
#pragma once
#include <cmath>
#ifndef __CUDACC__
#include "cpu.h"
#endif
#ifdef __CUDACC__
#define HD __host__ __device__ __forceinline__
#else
#define HD inline
#endif

struct V3 { float x, y, z; };
HD V3 v3(float x, float y, float z) { return V3{x, y, z}; }
HD V3 v3(float a) { return V3{a, a, a}; }
HD V3 operator+(V3 a, V3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
HD V3 operator-(V3 a, V3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
HD V3 operator-(V3 a) { return {-a.x, -a.y, -a.z}; }
HD V3 operator*(V3 a, V3 b) { return {a.x * b.x, a.y * b.y, a.z * b.z}; }
HD V3 operator*(V3 a, float s) { return {a.x * s, a.y * s, a.z * s}; }
HD V3 operator*(float s, V3 a) { return {a.x * s, a.y * s, a.z * s}; }
HD V3 operator/(V3 a, float s) { float r = 1.0f / s; return {a.x * r, a.y * r, a.z * r}; }
HD V3 operator/(V3 a, V3 b) { return {a.x / b.x, a.y / b.y, a.z / b.z}; }
HD V3& operator+=(V3& a, V3 b) { a.x += b.x; a.y += b.y; a.z += b.z; return a; }
HD V3& operator*=(V3& a, V3 b) { a.x *= b.x; a.y *= b.y; a.z *= b.z; return a; }
HD V3& operator*=(V3& a, float s) { a.x *= s; a.y *= s; a.z *= s; return a; }
HD float dot(V3 a, V3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
HD V3 cross(V3 a, V3 b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
HD float len(V3 a) { return sqrtf(dot(a, a)); }
HD V3 norm(V3 a) { float l = len(a); return l > 0 ? a * (1.0f / l) : V3{0, 1, 0}; }
HD V3 vmin(V3 a, V3 b) { return {fminf(a.x, b.x), fminf(a.y, b.y), fminf(a.z, b.z)}; }
HD V3 vmax(V3 a, V3 b) { return {fmaxf(a.x, b.x), fmaxf(a.y, b.y), fmaxf(a.z, b.z)}; }
HD float maxc(V3 a) { return fmaxf(a.x, fmaxf(a.y, a.z)); }
HD float lum(V3 c) { return 0.2126f * c.x + 0.7152f * c.y + 0.0722f * c.z; }
HD V3 lerp(V3 a, V3 b, float t) { return a + (b - a) * t; }
HD float lerpf(float a, float b, float t) { return a + (b - a) * t; }
HD float clampf(float x, float a, float b) { return fminf(fmaxf(x, a), b); }
HD float smooth(float a, float b, float x) { float t = clampf((x - a) / (b - a), 0.f, 1.f); return t * t * (3 - 2 * t); }
HD float fract(float x) { return x - floorf(x); }
HD V3 vexp(V3 a) { return {expf(a.x), expf(a.y), expf(a.z)}; }
HD void basis(V3 n, V3& t, V3& b) {  // Duff et al. orthonormal basis
  float s = n.z >= 0 ? 1.0f : -1.0f;
  float a = -1.0f / (s + n.z), c = n.x * n.y * a;
  t = {1.0f + s * n.x * n.x * a, s * c, -s * n.x};
  b = {c, s + n.y * n.y * a, -n.y};
}
// affine 3x4 transform, rows
struct M34 { float m[12]; };
HD V3 xfP(const M34& M, V3 p) {
  return {M.m[0] * p.x + M.m[1] * p.y + M.m[2] * p.z + M.m[3], M.m[4] * p.x + M.m[5] * p.y + M.m[6] * p.z + M.m[7],
          M.m[8] * p.x + M.m[9] * p.y + M.m[10] * p.z + M.m[11]};
}
HD V3 xfV(const M34& M, V3 p) {
  return {M.m[0] * p.x + M.m[1] * p.y + M.m[2] * p.z, M.m[4] * p.x + M.m[5] * p.y + M.m[6] * p.z,
          M.m[8] * p.x + M.m[9] * p.y + M.m[10] * p.z};
}
HD M34 mlerp(const M34& a, const M34& b, float t) { M34 r; for (int i = 0; i < 12; i++) r.m[i] = a.m[i] + (b.m[i] - a.m[i]) * t; return r; }
HD unsigned pcg(unsigned v) { unsigned s = v * 747796405u + 2891336453u; unsigned w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; return (w >> 22u) ^ w; }
HD float h01(unsigned v) { return float(pcg(v) >> 8) * (1.0f / 16777216.0f); }
