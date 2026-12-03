// post.cuh - resolve, edge-aware a-trous denoise of the demodulated diffuse radiance, bloom, tone mapping
#pragma once
#include "types.h"

struct PostP {
  int W, H;
  const float4 *accA, *accB, *accAlb, *accNrm;
  float4 *col, *col2, *guide, *alb, *hdr;
  float4 *small, *small2, *bl[3];
  unsigned char* out;
  float exposure, fade, grain; unsigned seed; float bloom; float sigmaL;
  V3 grade;   // per-channel multiplier after exposure and vignette (a colour cast)
};

HD void resolvePixel(PostP Q, int x, int y) {
  int i = y * Q.W + x;
  float4 a = Q.accA[i], b = Q.accB[i], c = Q.accAlb[i], d = Q.accNrm[i];
  float n = fmaxf(a.w, 1.0f);
  V3 A = v3(a.x, a.y, a.z) / n;
  float l2 = b.w / n, l = lum(A);
  float var = fmaxf(0.f, l2 - l * l) / n;
  Q.col[i] = make_float4(A.x, A.y, A.z, var);
  Q.guide[i] = make_float4(d.x / n, d.y / n, d.z / n, c.w / n);
  Q.alb[i] = make_float4(c.x / n, c.y / n, c.z / n, 0);
}

// firefly clamp: a pixel may not exceed the 2nd-brightest of its 8 neighbours by more than a factor
HD void despecklePixel(PostP Q, const float4* in, float4* outc, float factor, float floorv, int x, int y) {
  int i = y * Q.W + x;
  float4 c = in[i];
  float l = lum(v3(c.x, c.y, c.z));
  float m1 = 0, m2 = 0;
  for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
    if (!dx && !dy) continue;
    int xx = min(max(x + dx, 0), Q.W - 1), yy = min(max(y + dy, 0), Q.H - 1);
    float4 q = in[yy * Q.W + xx]; float lq = lum(v3(q.x, q.y, q.z));
    if (lq > m1) { m2 = m1; m1 = lq; } else if (lq > m2) m2 = lq;
  }
  float lim = m2 * factor + floorv;
  if (l > lim) { float k = lim / l; c.x *= k; c.y *= k; c.z *= k; }
  outc[i] = c;
}

HD void atrousPixel(PostP Q, const float4* in, float4* outc, int step, int x, int y) {
  int i = y * Q.W + x;
  const float h[3] = {3.0f / 8, 1.0f / 4, 1.0f / 16};
  float4 cp = in[i], gp = Q.guide[i], ap = Q.alb[i];
  V3 np = v3(gp.x, gp.y, gp.z); float nl = len(np);
  float zp = gp.w, lp = lum(v3(cp.x, cp.y, cp.z));
  float sl = Q.sigmaL * sqrtf(fmaxf(cp.w, 0.f)) + 1e-4f;
  V3 sum = v3(0); float wsum = 0, vsum = 0;
  for (int dy = -2; dy <= 2; dy++)
    for (int dx = -2; dx <= 2; dx++) {
      int xx = x + dx * step, yy = y + dy * step;
      if (xx < 0 || yy < 0 || xx >= Q.W || yy >= Q.H) continue;
      int j = yy * Q.W + xx;
      float4 cq = in[j], gq = Q.guide[j], aq = Q.alb[j];
      float k = h[abs(dx)] * h[abs(dy)];
      V3 nq = v3(gq.x, gq.y, gq.z);
      float wn = (nl > 0.3f && len(nq) > 0.3f) ? powf(fmaxf(0.f, dot(np, nq) / (nl * len(nq))), 32.0f) : 0.3f;
      float wz = expf(-fabsf(zp - gq.w) / (0.015f * zp * step + 1e-4f));
      float wl = expf(-fabsf(lp - lum(v3(cq.x, cq.y, cq.z))) / sl);
      float da = fabsf(ap.x - aq.x) + fabsf(ap.y - aq.y) + fabsf(ap.z - aq.z);
      float wa = expf(-da / 0.08f);
      float w = k * wn * wz * wl * wa;
      if (dx == 0 && dy == 0) w = k;
      sum += v3(cq.x, cq.y, cq.z) * w; wsum += w; vsum += w * w * cq.w;
    }
  V3 r = sum / wsum;
  outc[i] = make_float4(r.x, r.y, r.z, vsum / (wsum * wsum));
}

// OIDN wants the full HDR beauty radiance (albedo-modulated diffuse + direct/delta LB), with albedo and normal as guides
HD void remodPixel(PostP Q, const float4* in, float4* outc, int x, int y) {
  int i = y * Q.W + x;
  float4 c = in[i], a = Q.alb[i], b = Q.accB[i];
  float n = fmaxf(Q.accA[i].w, 1.0f);
  outc[i] = make_float4(c.x * a.x + b.x / n, c.y * a.y + b.y / n, c.z * a.z + b.z / n, 0);
}

// filt holds demodulated radiance (remod = 0, a-trous / none) or full denoised beauty (remod = 1, OIDN)
HD void combinePixel(PostP Q, const float4* filt, int remod, int x, int y) {
  int i = y * Q.W + x;
  float4 f = filt[i], a = Q.alb[i], b = Q.accB[i];
  float n = fmaxf(Q.accA[i].w, 1.0f);
  V3 c = remod ? v3(fmaxf(f.x, 0.f), fmaxf(f.y, 0.f), fmaxf(f.z, 0.f))
               : v3(f.x * a.x, f.y * a.y, f.z * a.z) + v3(b.x, b.y, b.z) / n;
  Q.hdr[i] = make_float4(c.x, c.y, c.z, 0);
}

HD void downPixel(PostP Q, int x, int y) {  // 4x4 box downsample
  int w = Q.W / 4;
  V3 s = v3(0);
  for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) { float4 c = Q.hdr[(y * 4 + j) * Q.W + x * 4 + i]; s += v3(fminf(c.x, 200.f), fminf(c.y, 200.f), fminf(c.z, 200.f)); }
  s = s / 16.0f;
  Q.small[y * w + x] = make_float4(s.x, s.y, s.z, 0);
}

HD void blurPixel(int w, int h, const float4* in, float4* out, float sigma, int horiz, int x, int y) {
  int r = (int)ceilf(sigma * 3);
  V3 s = v3(0); float ws = 0;
  for (int k = -r; k <= r; k++) {
    int xx = horiz ? min(max(x + k, 0), w - 1) : x, yy = horiz ? y : min(max(y + k, 0), h - 1);
    float wgt = expf(-0.5f * k * k / (sigma * sigma));
    float4 c = in[yy * w + xx];
    s += v3(c.x, c.y, c.z) * wgt; ws += wgt;
  }
  s = s / ws;
  out[y * w + x] = make_float4(s.x, s.y, s.z, 0);
}

HD V3 sampleSmall(const float4* b, int w, int h, float fx, float fy) {  // bilinear
  fx = fminf(fmaxf(fx - 0.5f, 0.f), w - 1.001f); fy = fminf(fmaxf(fy - 0.5f, 0.f), h - 1.001f);
  int x0 = (int)fx, y0 = (int)fy; float ax = fx - x0, ay = fy - y0;
  float4 a = b[y0 * w + x0], c = b[y0 * w + x0 + 1], d = b[(y0 + 1) * w + x0], e = b[(y0 + 1) * w + x0 + 1];
  V3 A = v3(a.x, a.y, a.z), C = v3(c.x, c.y, c.z), D = v3(d.x, d.y, d.z), E = v3(e.x, e.y, e.z);
  return lerp(lerp(A, C, ax), lerp(D, E, ax), ay);
}
HD float aces(float x) { const float a = 2.51f, b = 0.03f, c = 2.43f, d = 0.59f, e = 0.14f; return fminf(fmaxf((x * (a * x + b)) / (x * (c * x + d) + e), 0.f), 1.f); }
HD float srgb(float x) { return x <= 0.0031308f ? 12.92f * x : 1.055f * powf(x, 1 / 2.4f) - 0.055f; }

HD void tonePixel(PostP Q, int x, int y) {
  int i = y * Q.W + x;
  float4 h = Q.hdr[i];
  V3 c = v3(h.x, h.y, h.z);
  // slight lateral chromatic aberration towards the corners
  float u = (x + 0.5f) / Q.W - 0.5f, v = (y + 0.5f) / Q.H - 0.5f;
  float r2 = u * u + v * v;
  {
    int ox = (int)(u * r2 * 6.0f);
    int xr = min(max(x + ox, 0), Q.W - 1), xb = min(max(x - ox, 0), Q.W - 1);
    c.x = Q.hdr[y * Q.W + xr].x; c.z = Q.hdr[y * Q.W + xb].z;
  }
  int w = Q.W / 4, hh = Q.H / 4;
  float fx = (x + 0.5f) / 4, fy = (y + 0.5f) / 4;
  V3 b = sampleSmall(Q.bl[0], w, hh, fx, fy) * 0.5f + sampleSmall(Q.bl[1], w, hh, fx, fy) * 0.3f + sampleSmall(Q.bl[2], w, hh, fx, fy) * 0.2f;
  c = c + b * Q.bloom;
  c = c * Q.exposure;
  float vig = 1.0f - 0.55f * r2 * r2 * 4.0f;
  c = c * fmaxf(vig, 0.f);
  // colour grade
  c = v3(c.x * Q.grade.x, c.y * Q.grade.y, c.z * Q.grade.z);
  V3 t = v3(aces(c.x), aces(c.y), aces(c.z));
  unsigned s = pcg(i * 1664525u + Q.seed);
  float g = (h01(s) + h01(s ^ 0x5bd1e995u) - 1.0f) * Q.grain;
  for (int k = 0; k < 3; k++) {
    float val = srgb((&t.x)[k]) + g;
    val *= Q.fade;
    Q.out[i * 3 + k] = (unsigned char)fminf(fmaxf(val * 255.0f + 0.5f, 0.f), 255.f);
  }
}

// --debug: one of the accumulation buffers as a picture, written over the finished render (see DebugView)
HD void debugPixel(PostP Q, int view, int x, int y) {
  int i = y * Q.W + x;
  float4 a = Q.accA[i], b = Q.accB[i], g = Q.guide[i], al = Q.alb[i];
  float n = fmaxf(a.w, 1.0f);
  V3 c = v3(0); bool tone = false;   // tone: scene radiance (exposure, ACES, sRGB); otherwise already a display value
  if (view == DBG_ALBEDO) c = v3(al.x, al.y, al.z);
  else if (view == DBG_NORMAL) { V3 m = v3(g.x, g.y, g.z); float l = len(m); if (l > 1e-6f) c = m / l * 0.5f + v3(0.5f); }
  else if (view == DBG_DEPTH) { if (g.w > 0) c = v3(1.0f / (1.0f + 0.5f * g.w)); }
  else if (view == DBG_EMISSION) { c = v3(b.x, b.y, b.z) / n * Q.exposure; tone = true; }
  else if (view == DBG_LIGHTING) { c = v3(a.x, a.y, a.z) / n * Q.exposure; tone = true; }
  for (int k = 0; k < 3; k++) {
    float v = (&c.x)[k];
    if (tone) v = srgb(aces(v));
    else if (view == DBG_ALBEDO) v = srgb(fminf(fmaxf(v, 0.f), 1.f));
    Q.out[i * 3 + k] = (unsigned char)fminf(fmaxf(v * 255.0f + 0.5f, 0.f), 255.f);
  }
}

#ifdef __CUDACC__
__global__ void kResolve(PostP Q) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  resolvePixel(Q, x, y);
}
__global__ void kDespeckle(PostP Q, const float4* in, float4* outc, float factor, float floorv) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  despecklePixel(Q, in, outc, factor, floorv, x, y);
}
__global__ void kAtrous(PostP Q, const float4* in, float4* outc, int step) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  atrousPixel(Q, in, outc, step, x, y);
}
__global__ void kRemod(PostP Q, const float4* in, float4* outc) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  remodPixel(Q, in, outc, x, y);
}
__global__ void kCombine(PostP Q, const float4* filt, int remod) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  combinePixel(Q, filt, remod, x, y);
}
__global__ void kDown(PostP Q) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  int w = Q.W / 4, h = Q.H / 4;
  if (x >= w || y >= h) return;
  downPixel(Q, x, y);
}
__global__ void kBlur(int w, int h, const float4* in, float4* out, float sigma, int horiz) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= w || y >= h) return;
  blurPixel(w, h, in, out, sigma, horiz, x, y);
}
__global__ void kTone(PostP Q) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  tonePixel(Q, x, y);
}
__global__ void kDebug(PostP Q, int view) {
  int x = blockIdx.x * blockDim.x + threadIdx.x, y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= Q.W || y >= Q.H) return;
  debugPixel(Q, view, x, y);
}
#else
inline void launchResolve(PostP Q) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { resolvePixel(Q, x, y); });
}
inline void launchDespeckle(PostP Q, const float4* in, float4* outc, float factor, float floorv) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { despecklePixel(Q, in, outc, factor, floorv, x, y); });
}
inline void launchAtrous(PostP Q, const float4* in, float4* outc, int step) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { atrousPixel(Q, in, outc, step, x, y); });
}
inline void launchRemod(PostP Q, const float4* in, float4* outc) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { remodPixel(Q, in, outc, x, y); });
}
inline void launchCombine(PostP Q, const float4* filt, int remod) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { combinePixel(Q, filt, remod, x, y); });
}
inline void launchDown(PostP Q) {
  ember::parallelFor2D(Q.W / 4, Q.H / 4, [=](int x, int y) { downPixel(Q, x, y); });
}
inline void launchBlur(int w, int h, const float4* in, float4* out, float sigma, int horiz) {
  ember::parallelFor2D(w, h, [=](int x, int y) { blurPixel(w, h, in, out, sigma, horiz, x, y); });
}
inline void launchTone(PostP Q) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { tonePixel(Q, x, y); });
}
inline void launchDebug(PostP Q, int view) {
  ember::parallelFor2D(Q.W, Q.H, [=](int x, int y) { debugPixel(Q, view, x, y); });
}
#endif
