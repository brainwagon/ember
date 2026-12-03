// snowglobe.cu - Woodland Felt Mice Snow Globe on an Oak Side Table with a Votive Candle
//
// Ported to Ember CUDA Path Tracer:
// - Optically accurate water-filled glass snow globe (Air<->Glass IOR 1.50,
//   Glass<->Water IOR 1.125, Water<->Air top air-bubble meniscus IOR 1.333,
//   and trapped micro-bubbles IOR 0.76) with MF_SEETHRU for clean NEE lighting.
// - Glowing miniature resin log cabin with emissive windows, interior warm light,
//   snow-draped roof, holiday wreath, and stone chimney with smoke puffs.
// - Snow-dusted pine trees and swirling suspended snowflakes inside the water.
// - Fuzzy wool-felt Mother Mouse and Baby Mouse (M_VELVET + procedural felt fiber pattern)
//   with glossy 4-hole stitched button eyes, felt scarves, whiskers, and curled tails.
// - Turned mahogany pedestal with engraved curved brass nameplate: "Nome, Sweet Nome".
// - Four-legged round oak side table (hollow circular apron, cross-battens, lathe-turned
//   legs, lower circular shelf, X-stretchers) and a flickering light-emitting votive candle.
//
// Build & Render (from /home/markv/ember):
//   bin/ember-build examples/snowglobe.cu -o out/snowglobe
//   out/snowglobe --still 0 --size 640x360 --spp 16 --denoiser oidn --out out/snowglobe.png

#include <ember/run.h>
#include <filesystem>
#include <cmath>
#include <cstring>
#include <vector>
#include <string>

enum SnowGlobePattern {
  P_OAK = P_SCENE,
  P_FELT,
  P_SNOW,
  P_WATER_TOP,
  P_CABIN_RESIN,
  P_WAX,
  P_FLAME,
  P_MAHOGANY,
  P_CERAMIC,
  P_STEAM
};

namespace {

HD float flerp(float a, float b, float t) { return a + (b - a) * t; }

// Catmull-Rom spline helper for smooth curved tails
std::vector<V3> curve(const std::vector<V3>& p, int n) {
  std::vector<V3> o;
  for (size_t i = 0; i + 1 < p.size(); i++) {
    V3 p0 = p[i ? i - 1 : 0];
    V3 p1 = p[i];
    V3 p2 = p[i + 1];
    V3 p3 = p[i + 2 < p.size() ? i + 2 : i + 1];
    for (int k = 0; k < n; k++) {
      float t = (float)k / n, t2 = t * t, t3 = t2 * t;
      o.push_back((p1 * 2.0f + (p2 - p0) * t +
                   (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * t2 +
                   (p1 * 3.0f - p0 - p2 * 3.0f + p3) * t3) * 0.5f);
    }
  }
  o.push_back(p.back());
  return o;
}

// Helper: Torus mesh in local XZ plane (normal outward)
void addTorus(Mesh& m, const M34& X, float R, float r, int nu, int nv, int mat) {
  auto P = [=](float u, float v) {
    float a = u * 2.0f * PI;
    float b = v * 2.0f * PI;
    float rr = R + r * cosf(b);
    return v3(rr * cosf(a), r * sinf(b), -rr * sinf(a));
  };
  param(m, X, nu, nv, mat, P, facesIn(P, 0.0f, 0.0f, v3(1, 0, 0)));
}

// Helper: Cone along local Y from y = -h/2 to +h/2 (closed base, outward normals)
void addCone(Mesh& m, const M34& X, float r, float h, int nu, int mat) {
  std::vector<float> rs = {0.0f, r, 0.0f};
  std::vector<float> ys = {-h * 0.5f, -h * 0.5f, h * 0.5f};
  revolve(m, X, nu, rs, ys, mat);
}

// Helper: Capsule along local Y (total length = len + 2*r)
void addCapsule(Mesh& m, const M34& X, float r, float len, int nu, int mat) {
  std::vector<float> rs, ys;
  int capSteps = 6;
  for (int i = 0; i <= capSteps; i++) {
    float a = -PI * 0.5f + (PI * 0.5f) * i / capSteps;
    rs.push_back(r * cosf(a));
    ys.push_back(-len * 0.5f + r * sinf(a));
  }
  for (int i = 0; i <= capSteps; i++) {
    float a = (PI * 0.5f) * i / capSteps;
    rs.push_back(r * cosf(a));
    ys.push_back(len * 0.5f + r * sinf(a));
  }
  rs.front() = 0.0f;
  rs.back() = 0.0f;
  revolve(m, X, nu, rs, ys, mat);
}

// ------------------------------------------------------------------ Procedural Evening Room HDRI
constexpr int ENV_W = 512, ENV_H = 256;

void writeCozyRoomEnv(const char* path) {
  std::vector<float> px((size_t)ENV_W * ENV_H * 3);
  V3 winDir  = norm(v3(0.88f, 0.42f, -0.22f));  // Cool moonlit winter window off-camera to the right (clean reflection on glass)
  V3 lampDir = norm(v3(0.55f, 0.55f, 0.62f));   // Soft warm room fill lamp front-right
  for (int y = 0; y < ENV_H; y++) {
    for (int x = 0; x < ENV_W; x++) {
      float th = (y + 0.5f) / ENV_H * PI;
      float ph = ((x + 0.5f) / ENV_W - 0.5f) * 2.0f * PI;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));

      // Deep cozy evening parlor ambient gradient (warm twilight plum/indigo)
      V3 ceilCol  = v3(0.055f, 0.060f, 0.110f);
      V3 wallCol  = v3(0.045f, 0.036f, 0.058f);
      V3 floorCol = v3(0.025f, 0.018f, 0.014f);
      V3 c = d.y >= 0 ? lerp(wallCol, ceilCol, powf(d.y, 0.6f))
                      : lerp(wallCol, floorCol, powf(-d.y, 0.5f));

      // Crisp rectangular moonlit winter window highlight for realistic glass dome reflections
      float dw = dot(d, winDir);
      if (dw > 0.88f) {
        float wMask = smooth(0.88f, 0.93f, dw);
        c = c + v3(1.15f, 1.55f, 2.40f) * wMask;
      }

      // Soft warm parlor overhead/side sconce reflection
      float dl = dot(d, lampDir);
      if (dl > 0.78f) {
        float lMask = smooth(0.78f, 0.94f, dl);
        c = c + v3(0.95f, 0.68f, 0.40f) * lMask;
      }

      for (int k = 0; k < 3; k++) px[((size_t)y * ENV_W + x) * 3 + k] = (&c.x)[k];
    }
  }
  if (!ember::writeEXR(path, px.data(), ENV_W, ENV_H)) exit(1);
}

// ------------------------------------------------------------------ Engraved Brass Plaque Texture ("Nome, Sweet Nome")
// Minimal 5x7 crisp bitmap font rendered with smooth anti-aliased strokes onto a brushed brass PNG
struct Glyph5x7 { char ch; uint8_t rows[7]; };
static const Glyph5x7 FONT_5X7[] = {
  {'N', {0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11}},
  {'S', {0x0E, 0x11, 0x10, 0x0E, 0x01, 0x11, 0x0E}},
  {'o', {0x00, 0x00, 0x0E, 0x11, 0x11, 0x11, 0x0E}},
  {'m', {0x00, 0x00, 0x1A, 0x15, 0x15, 0x15, 0x15}},
  {'e', {0x00, 0x00, 0x0E, 0x11, 0x1F, 0x10, 0x0E}},
  {'w', {0x00, 0x00, 0x11, 0x11, 0x15, 0x15, 0x0A}},
  {'t', {0x04, 0x04, 0x0E, 0x04, 0x04, 0x05, 0x02}},
  {',', {0x00, 0x00, 0x00, 0x00, 0x04, 0x04, 0x08}},
  {' ', {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00}},
};

void writeBrassPlaquePNG(const char* path) {
  const int W = 1024, H = 256;
  std::vector<uint8_t> img((size_t)W * H * 3);

  auto setPx = [&](int x, int y, float r, float g, float b) {
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    size_t idx = ((size_t)y * W + x) * 3;
    img[idx + 0] = (uint8_t)clampf(r * 255.0f, 0.0f, 255.0f);
    img[idx + 1] = (uint8_t)clampf(g * 255.0f, 0.0f, 255.0f);
    img[idx + 2] = (uint8_t)clampf(b * 255.0f, 0.0f, 255.0f);
  };

  // Brushed gold-brass gradient background
  Rng rng(9001);
  std::vector<float> streak(H);
  for (int y = 0; y < H; y++) streak[y] = (rng.u() - 0.5f) * 0.06f;

  for (int y = 0; y < H; y++) {
    for (int x = 0; x < W; x++) {
      float u = (float)x / W;
      float sheen = 0.85f + 0.15f * sinf(u * PI);
      float br = streak[y];
      float r = clampf(0.84f * sheen + br, 0.0f, 1.0f);
      float g = clampf(0.64f * sheen + br * 0.8f, 0.0f, 1.0f);
      float b = clampf(0.26f * sheen + br * 0.4f, 0.0f, 1.0f);

      // Engraved dark border frame
      bool border = ((x >= 22 && x <= 30) || (x >= W - 30 && x <= W - 22)) && (y >= 20 && y <= H - 20);
      border = border || (((y >= 20 && y <= 28) || (y >= H - 28 && y <= H - 20)) && (x >= 22 && x <= W - 22));
      if (border) { r *= 0.25f; g *= 0.22f; b *= 0.18f; }

      // Four corner rivets
      int rxs[4] = {54, W - 54, 54, W - 54};
      int rys[4] = {50, 50, H - 50, H - 50};
      for (int k = 0; k < 4; k++) {
        float dx = (float)(x - rxs[k]), dy = (float)(y - rys[k]);
        float d2 = dx * dx + dy * dy;
        if (d2 < 121.0f) {
          float hi = clampf(1.0f - sqrtf((dx + 3) * (dx + 3) + (dy + 3) * (dy + 3)) / 14.0f, 0.25f, 1.15f);
          r = clampf(0.88f * hi, 0.0f, 1.0f);
          g = clampf(0.68f * hi, 0.0f, 1.0f);
          b = clampf(0.28f * hi, 0.0f, 1.0f);
        }
      }
      setPx(x, y, r, g, b);
    }
  }

  // Draw "Nome, Sweet Nome" centered with rounded soft-bevel strokes
  const char* text = "Nome, Sweet Nome";
  int len = (int)std::strlen(text);
  int cellW = 8, cellH = 14;
  int charAdvance = 6 * cellW + 4;
  int totalW = len * charAdvance - 4;
  int startX = (W - totalW) / 2;
  int startY = (H - 7 * cellH) / 2;

  auto stampCircle = [&](int cx, int cy, float rad, float dr, float dg, float db, float alpha) {
    int ir = (int)ceilf(rad);
    for (int dy = -ir; dy <= ir; dy++) {
      for (int dx = -ir; dx <= ir; dx++) {
        float dist = sqrtf((float)(dx * dx + dy * dy));
        if (dist <= rad) {
          float a = alpha * smooth(rad, rad - 1.5f, dist);
          int px = cx + dx, py = cy + dy;
          if (px >= 0 && px < W && py >= 0 && py < H) {
            size_t idx = ((size_t)py * W + px) * 3;
            img[idx + 0] = (uint8_t)clampf(flerp(img[idx + 0] / 255.0f, dr, a) * 255.0f, 0.0f, 255.0f);
            img[idx + 1] = (uint8_t)clampf(flerp(img[idx + 1] / 255.0f, dg, a) * 255.0f, 0.0f, 255.0f);
            img[idx + 2] = (uint8_t)clampf(flerp(img[idx + 2] / 255.0f, db, a) * 255.0f, 0.0f, 255.0f);
          }
        }
      }
    }
  };

  for (int i = 0; i < len; i++) {
    const Glyph5x7* g = nullptr;
    for (const auto& entry : FONT_5X7) {
      if (entry.ch == text[i]) { g = &entry; break; }
    }
    if (!g) continue;
    int ox = startX + i * charAdvance;
    for (int row = 0; row < 7; row++) {
      for (int col = 0; col < 5; col++) {
        if ((g->rows[row] >> (4 - col)) & 1) {
          int cx = ox + col * cellW + cellW / 2;
          int cy = startY + row * cellH + cellH / 2;
          // Bevel highlight
          stampCircle(cx + 2, cy + 2, 6.2f, 0.98f, 0.85f, 0.55f, 0.5f);
          // Deep engraved dark bronze stroke
          stampCircle(cx, cy, 5.8f, 0.14f, 0.08f, 0.03f, 0.95f);
        }
      }
    }
  }

  if (!ember::writePNG(path, img.data(), W, H)) exit(1);
}

} // namespace

// ------------------------------------------------------------------ Device Hooks (Procedural Materials)
struct SnowGlobeDevice {
  static __device__ __forceinline__ void pattern(int id, const Mat& M, int, Surf& s, bool, const M34&, float time) {
    V3 p = s.po;

    if (id == P_OAK) {
      // Rich honey-golden quarter-sawn oak with plank seams, wavy cathedral grain, and medullary rays
      float plankW = 0.055f;
      float px = p.x + 0.31f;
      float pIdx = floorf(px / plankW);
      float pFrac = fract(px / plankW);
      float seam = smooth(0.022f, 0.005f, fminf(pFrac, 1.0f - pFrac));
      float pTone = h01((uint32_t)(pIdx + 100.0f) * 2654435761u);

      float warp = fbm(v3(p.x * 16.0f + pTone * 7.0f, p.y * 8.0f, p.z * 5.0f), 3);
      float rings = sinf((p.x * 95.0f + warp * 9.0f) + pTone * 12.0f) * 0.5f + 0.5f;
      float fine  = fbm(v3(p.x * 140.0f, p.y * 30.0f, p.z * 28.0f), 2);
      float ray   = smooth(0.76f, 0.88f, vnoise(v3(p.x * 48.0f, p.y * 48.0f, p.z * 220.0f)));

      V3 lightOak = v3(0.42f, 0.25f, 0.11f);
      V3 darkOak  = v3(0.20f, 0.105f, 0.042f);
      V3 col = lerp(darkOak, lightOak, rings * 0.65f + fine * 0.35f);
      col = col * (0.86f + 0.26f * pTone);
      col = lerp(col, v3(0.14f, 0.075f, 0.03f), ray * 0.32f + seam * 0.65f);

      s.alb = col * M.a;
      s.rough = clampf(0.32f + 0.18f * (1.0f - rings) + 0.22f * seam, 0.2f, 0.75f);
      s.n = norm(s.n + v3((fine - 0.5f) * 0.025f, 0.0f, (rings - 0.5f) * 0.020f));
    } else if (id == P_MAHOGANY) {
      float g = fbm(v3(p.x * 35.0f, p.y * 120.0f, p.z * 35.0f), 3);
      s.alb = lerp(M.a * 0.68f, M.a * 1.18f, g);
      s.rough = 0.24f + 0.10f * g;
    } else if (id == P_FELT) {
      // Fuzzy needle-felted wool texture: multi-scale wool fibers + organic color flecks + soft micro-bump
      float f1 = fbm(p * 380.0f, 3);
      float f2 = fbm(v3(p.x * 780.0f + 3.1f, p.y * 780.0f, p.z * 780.0f - 1.7f), 2);
      float fleck = smooth(0.62f, 0.84f, vnoise(p * 620.0f));
      V3 base = lerp(M.a * 0.78f, M.a * 1.12f, f1);
      base = lerp(base, M.b, fleck * 0.38f);
      s.alb = base * (0.90f + 0.20f * f2);
      s.rough = 0.94f;
      s.n = norm(s.n + v3((f1 - 0.5f) * 0.22f, (f2 - 0.5f) * 0.22f, (fleck - 0.5f) * 0.18f));
    } else if (id == P_SNOW) {
      // Sparkling crystalline snow with fine drifts and icy glints
      float drift = fbm(p * 85.0f, 3);
      float sparkle = smooth(0.84f, 0.95f, vnoise(p * 650.0f));
      s.alb = lerp(v3(0.76f, 0.81f, 0.88f), v3(0.92f, 0.95f, 0.98f), drift);
      s.rough = flerp(0.58f, 0.12f, sparkle);
      s.n = norm(s.n + v3((drift - 0.5f) * 0.08f, 0.0f, (vnoise(p * 140.0f) - 0.5f) * 0.08f));
    } else if (id == P_WATER_TOP) {
      // Gentle micro-ripples on the top air-bubble waterline
      float r1 = fbm(v3(p.x * 110.0f, 0.5f, p.z * 110.0f), 2);
      float r2 = fbm(v3(p.x * 110.0f + 4.3f, 1.2f, p.z * 110.0f + 2.7f), 2);
      s.n = norm(s.n + v3((r1 - 0.5f) * 0.03f, 0.0f, (r2 - 0.5f) * 0.03f));
    } else if (id == P_CABIN_RESIN) {
      // Hand-painted translucent-feeling resin log cabin with subtle warm inner glow near its core
      float grain = fbm(v3(p.x * 160.0f, p.y * 420.0f, p.z * 160.0f), 3);
      s.alb = lerp(M.a * 0.78f, M.a * 1.15f, grain);
      s.rough = 0.28f + 0.14f * grain;
      // Subtle warm resin subsurface glow radiating from the glowing cabin interior!
      s.em = M.e * (0.55f + 0.45f * grain);
    } else if (id == P_WAX) {
      // Warm beeswax that glows softly with scattered candlelight near the top melted pool
      float h = clampf(p.y / 0.025f, 0.0f, 1.0f); // local y inside votive wax
      float w = fbm(p * 240.0f, 2);
      s.alb = lerp(v3(0.86f, 0.74f, 0.52f), v3(0.95f, 0.88f, 0.72f), w);
      s.rough = 0.42f;
      // Subsurface warm glow strongest near the top of the wax right below the flame
      s.em = v3(2.8f, 1.15f, 0.22f) * powf(h, 2.2f);
    } else if (id == P_FLAME) {
      // Additive candle flame: blazing white-yellow core fading to rich amber-orange tip
      float v = clampf(s.v, 0.0f, 1.0f);
      V3 core = v3(38.0f, 34.0f, 20.0f);
      V3 mid  = v3(28.0f, 13.0f, 2.2f);
      V3 tip  = v3(12.0f, 3.0f, 0.3f);
      V3 col = v < 0.45f ? lerp(core, mid, v / 0.45f) : lerp(mid, tip, (v - 0.45f) / 0.55f);
      s.em = col;
    } else if (id == P_CERAMIC) {
      // Hand-thrown speckled stoneware ceramic glaze with subtle organic variation
      float speckle = smooth(0.84f, 0.94f, vnoise(p * 420.0f));
      float glaze = fbm(p * 65.0f, 2);
      V3 col = lerp(M.a * 0.88f, M.a * 1.10f, glaze);
      col = lerp(col, M.b, speckle * 0.45f);
      s.alb = col;
      s.rough = 0.14f + 0.06f * glaze;
    } else if (id == P_STEAM) {
      // Delicate curling wisps of warm-lit steam rising continuously from the hot cocoa
      // s.u runs across ribbon [0..1], s.v runs bottom-to-top [0..1]
      float edgeU = smooth(0.0f, 0.35f, s.u) * smooth(1.0f, 0.65f, s.u);
      float fadeV = smooth(0.0f, 0.16f, s.v) * smooth(1.0f, 0.22f, s.v);
      float rise  = time * 0.042f;
      float swayX = sinf(p.y * 52.0f - time * 2.2f) * 0.0055f;
      float swayZ = cosf(p.y * 44.0f - time * 1.9f) * 0.0055f;
      float wisp  = fbm(v3((p.x + swayX) * 58.0f, (p.y - rise) * 42.0f, (p.z + swayZ) * 58.0f), 3);
      float wisp2 = fbm(v3((p.x - swayZ) * 115.0f + 2.1f, (p.y - rise * 1.35f) * 78.0f, (p.z + swayX) * 115.0f - 1.4f), 2);
      float density = edgeU * fadeV * smooth(0.30f, 0.76f, wisp * 0.7f + wisp2 * 0.3f);
      s.em = v3(0.46f, 0.39f, 0.30f) * density;
    }
  }
};

// ------------------------------------------------------------------ Scene Definition
struct SnowGlobeScene : SnowGlobeDevice {
  static constexpr float fps = 24, duration = 10;
  static constexpr float shutter = 0.0f; // crisp per-frame animated snowflakes with zero wrap streaks

  int L_CANDLE = -1;
  int L_CABIN  = -1;
  int L_KEY    = -1;
  int L_RIM    = -1;

  struct FlakeSpec {
    float rOrbit, ang0, phase, speed, swirlRate, wobbleFreq, size;
  };
  std::vector<FlakeSpec> flakes;

  static float candleFlicker(float t) {
    return 0.11f * sinf(t * 11.3f) + 0.08f * cosf(t * 19.7f)
         + 0.06f * sinf(t * 6.7f)  + 0.04f * cosf(t * 29.1f);
  }

  // Global scale: 1 Three.js unit = 0.025 m (2.5 cm), oak tabletop at y = 0.0
  static constexpr float S = 0.025f;
  static constexpr float GLOBE_OX    = -0.55f * S;     // shifted slightly left & back on the oak table
  static constexpr float GLOBE_OZ    = -0.55f * S;
  static constexpr float GLOBE_R_OUT = 3.0f * S;       // 0.075 m (15 cm diameter)
  static constexpr float GLASS_T     = 0.0024f;        // 2.4 mm glass wall thickness
  static constexpr float GLOBE_R_IN  = GLOBE_R_OUT - GLASS_T; // 0.0726 m
  static constexpr float GLOBE_CY    = 2.80f * S;      // 0.070 m above oak tabletop
  static constexpr float WATER_Y_LOC = 2.52f * S;      // 0.063 m above sphere center (clear air bubble at crown)

  inline V3 fromThree(float x, float y, float z) const {
    return v3(x * S + GLOBE_OX, (y + 2.80f) * S, z * S + GLOBE_OZ);
  }

  void options(ember::Cli& cli) {
    // Allow enough bounces for glass/water refraction + cabin glow + candle bounce on the oak table
    cli.args.maxDepth = 6;
  }

  // Helper: Build a glossy 4-hole button eye with X-stitched thread (facing +Z in local frame)
  void addButtonEye(Mesh& m, const M34& X, float rad, int matBtn, int matHole, int matThread) {
    // Main button disc along local Z
    cyl(m, X * Mrx(PI * 0.5f), rad, -rad * 0.20f, rad * 0.20f, matBtn, 20, true);
    // Raised outer rim
    addTorus(m, X * Mt(v3(0, 0, rad * 0.14f)) * Mrx(PI * 0.5f), rad * 0.85f, rad * 0.14f, 20, 10, matBtn);
    // 4 holes
    float ho = rad * 0.34f;
    float hxy[4][2] = {{-ho, ho}, {ho, ho}, {-ho, -ho}, {ho, -ho}};
    for (int i = 0; i < 4; i++) {
      cyl(m, X * Mt(v3(hxy[i][0], hxy[i][1], rad * 0.05f)) * Mrx(PI * 0.5f),
          rad * 0.11f, -rad * 0.18f, rad * 0.18f, matHole, 10, true);
    }
    // X-stitched thread
    float sl = ho * 2.65f;
    cyl(m, X * Mt(v3(0, 0, rad * 0.22f)) * Mrz(PI * 0.25f), rad * 0.09f, -sl * 0.5f, sl * 0.5f, matThread, 8, true);
    cyl(m, X * Mt(v3(0, 0, rad * 0.24f)) * Mrz(-PI * 0.25f), rad * 0.09f, -sl * 0.5f, sl * 0.5f, matThread, 8, true);
  }

  // Helper: Build a fuzzy wool-felt mouse (mother or baby) with button eyes, ears, scarf, whiskers, tail
  void addFeltMouse(Mesh& m, const M34& Xbase, float scale,
                    int matBody, int matBelly, int matPink, int matScarf,
                    int matBtn, int matHole, int matThread, int matStitch,
                    V3 headRot, bool isBaby) {
    M34 X = Xbase * Ms(scale * S);

    // Plump pear-shaped felt body (ellipsoid superquadric e=1)
    rbox(m, X * Mt(v3(0, 0.31f, 0)), v3(0), v3(0.266f, 0.330f, 0.258f), 1.0f, matBody, 28, 18);

    // Cream felt belly patch
    rbox(m, X * Mt(v3(0, 0.29f, 0.145f)), v3(0), v3(0.172f, 0.224f, 0.122f), 1.0f, matBelly, 22, 14);

    // Hand-sewn blanket stitches running down center belly seam
    for (int i = 0; i < 6; i++) {
      float sy = 0.16f + i * 0.048f;
      float sz = 0.266f - fabsf(i - 2.5f) * 0.008f;
      cyl(m, X * Mt(v3(0, sy, sz)), 0.007f, -0.014f, 0.014f, matStitch, 8, true);
    }

    // Head group
    M34 Xh = X * Mt(v3(0, 0.62f, 0.05f)) * Mry(headRot.y) * Mrx(headRot.x) * Mrz(headRot.z);
    rbox(m, Xh, v3(0), v3(0.192f, 0.188f, 0.216f), 1.0f, matBody, 26, 16);

    // Pointed felt snout
    addCone(m, Xh * Mt(v3(0, -0.02f, 0.20f)) * Mrx(PI * 0.5f - 0.12f), 0.125f, 0.24f, 20, matBody);

    // Little pink felt pom-pom nose
    rbox(m, Xh * Mt(v3(0, -0.032f, 0.315f)), v3(0), v3(0.038f), 1.0f, matPink, 16, 12);

    // Whiskers (3 per side)
    for (int side = -1; side <= 1; side += 2) {
      for (int w = -1; w <= 1; w++) {
        M34 Xw = Xh * Mt(v3(side * 0.11f, -0.03f + w * 0.018f, 0.22f))
                    * Mry(-side * 0.25f) * Mrz(side * (PI * 0.5f + w * 0.18f));
        cyl(m, Xw, 0.005f, -0.075f, 0.075f, matStitch, 6, true);
      }
    }

    // Oversized round felt ears with pink felt inner linings
    for (int side = -1; side <= 1; side += 2) {
      M34 Xe = Xh * Mt(v3(side * 0.17f, 0.15f, -0.02f)) * Mry(side * 0.38f) * Mrz(-side * 0.22f);
      cyl(m, Xe * Mrx(PI * 0.5f), 0.145f, -0.018f, 0.018f, matBody, 24, true);
      cyl(m, Xe * Mt(v3(0, 0, 0.006f)) * Mrx(PI * 0.5f), 0.105f, -0.018f, 0.018f, matPink, 24, true);
    }

    // Glossy 4-hole button eyes with X-stitched thread!
    float eyeR = isBaby ? 0.050f : 0.045f;
    for (int side = -1; side <= 1; side += 2) {
      M34 Xeye = Xh * Mt(v3(side * 0.125f, 0.035f, 0.168f)) * Mry(side * 0.52f) * Mrx(-0.12f);
      addButtonEye(m, Xeye, eyeR, matBtn, matHole, matThread);
    }

    // Cozy felt winter scarf around the neck + hanging tail
    addTorus(m, X * Mt(v3(0, 0.49f, 0.03f)) * Mrx(0.12f), 0.17f, 0.048f, 28, 14, matScarf);
    roundBox(m, X * Mt(v3(0.11f, 0.38f, 0.19f)) * Mrz(-0.18f) * Mrx(-0.20f),
             v3(0), v3(0.038f, 0.11f, 0.018f), 0.008f, matScarf, 3);

    // Front paws & hind feet
    for (int side = -1; side <= 1; side += 2) {
      M34 Xarm = X * Mt(v3(side * 0.21f, 0.34f, 0.11f)) * Mrz(side * 0.45f) * Mrx(-0.45f);
      addCapsule(m, Xarm, 0.048f, 0.14f, 12, matBody);

      M34 Xft = X * Mt(v3(side * 0.13f, 0.055f, 0.16f)) * Mry(side * 0.2f) * Mrx(PI * 0.5f);
      addCapsule(m, Xft, 0.056f, 0.13f, 12, matPink);
    }

    // Curled pink felt tail
    std::vector<V3> tailCtrl = {
      v3(0.00f, 0.12f, -0.22f),
      v3(0.12f, 0.10f, -0.38f),
      v3(0.28f, 0.16f, -0.42f),
      v3(0.34f, 0.28f, -0.32f)
    };
    auto tPts = curve(tailCtrl, 8);
    std::vector<V3> tWorld;
    std::vector<float> tRad;
    for (size_t i = 0; i < tPts.size(); i++) {
      tWorld.push_back(xfP(X, tPts[i]));
      float u = (float)i / (tPts.size() - 1);
      tRad.push_back(flerp(0.025f, 0.015f, u) * scale * S);
    }
    tube(m, tWorld, tRad, 10, matPink, true);
  }

  // Helper: Build a snow-dusted pine tree
  void addPineTree(Mesh& m, const M34& Xbase, float scale, int matTrunk, int matPine, int matSnow) {
    M34 X = Xbase * Ms(scale * S);
    cyl(m, X, 0.17f, 0.0f, 0.72f, matTrunk, 14, true);

    struct Tier { float y, r, h; };
    Tier tiers[4] = {
      {0.85f, 0.92f, 0.85f},
      {1.35f, 0.76f, 0.78f},
      {1.82f, 0.58f, 0.70f},
      {2.24f, 0.40f, 0.60f}
    };
    for (int idx = 0; idx < 4; idx++) {
      const auto& t = tiers[idx];
      addCone(m, X * Mt(v3(0, t.y, 0)) * Mry(idx * 0.5f), t.r, t.h, 18, matPine);

      int numPads = 7 - idx;
      for (int p = 0; p < numPads; p++) {
        float ang = (p / (float)numPads) * 2.0f * PI + idx * 0.4f;
        float dist = t.r * 0.68f;
        M34 Xp = X * Mt(v3(cosf(ang) * dist, t.y - t.h * 0.32f, sinf(ang) * dist))
                   * Mry(-ang) * Mrz(0.25f);
        float pr = t.r * 0.34f;
        rbox(m, Xp, v3(0), v3(pr * 1.15f, pr * 0.32f, pr * 0.85f), 1.0f, matSnow, 12, 8);
      }
    }
    // Snow dollop at tip
    rbox(m, X * Mt(v3(0, 2.52f, 0)), v3(0), v3(0.14f, 0.16f, 0.14f), 1.0f, matSnow, 12, 10);
  }

  void build(Model& m) {
    std::filesystem::create_directories("out");

    // ------------------------------------------------------------------ Environment & Textures
    if (std::filesystem::exists("out/fireplace_2k.exr")) {
      m.envMap("out/fireplace_2k.exr", 0.36f, 0.35f + PI * 0.5f);
    } else {
      writeCozyRoomEnv("out/snowglobe_env.exr");
      m.envMap("out/snowglobe_env.exr", 0.75f, 0.0f);
    }

    writeBrassPlaquePNG("out/nome_plaque.png");

    // ------------------------------------------------------------------ Materials
    int matOak      = m.add("oak", M_PLASTIC, v3(1.0f), 0.38f, P_OAK);
    int matOakDark  = m.add("oak_dark", M_PLASTIC, v3(0.76f, 0.72f, 0.68f), 0.44f, P_OAK);
    int matMahogany = m.add("mahogany", M_PLASTIC, v3(0.16f, 0.055f, 0.025f), 0.28f, P_MAHOGANY);
    int matBrass    = m.add("brass", M_METAL, v3(0.84f, 0.63f, 0.25f), 0.22f);
    int matPlaque   = m.image("plaque", "out/nome_plaque.png", M_METAL, 0.26f, 1.0f);

    // Water-filled Snow Globe Dielectrics (all MF_SEETHRU so NEE illuminates the mice & cabin cleanly!)
    int matGlass      = m.add("globe_glass", M_GLASS, v3(1), 0.0f, P_NONE,
                              v3(0.975f, 0.992f, 0.996f), v3(0), 0, 1.50f, MF_SEETHRU);
    int matGlassWater = m.add("globe_glass_water", M_GLASS, v3(1), 0.0f, P_NONE,
                              v3(0.985f, 0.996f, 1.000f), v3(0), 0, 1.125f, MF_SEETHRU);
    int matWaterTop   = m.add("globe_water_top", M_GLASS, v3(1), 0.0f, P_WATER_TOP,
                              v3(0.985f, 0.996f, 1.000f), v3(0), 0, 1.333f, MF_SEETHRU);
    int matAirBubble  = m.add("air_bubble", M_GLASS, v3(1), 0.0f, P_NONE,
                              v3(0.99f, 0.995f, 1.0f), v3(0), 0, 0.75f, MF_SEETHRU);

    // Votive Candle Materials
    int matVotiveGlass = m.add("votive_glass", M_GLASS, v3(1), 0.05f, P_NONE,
                               v3(0.98f, 0.86f, 0.70f), v3(0), 0, 1.50f, MF_SEETHRU);
    int matWax         = m.add("wax", M_PLASTIC, v3(0.92f, 0.84f, 0.66f), 0.42f, P_WAX);
    int matWaxPool     = m.add("wax_pool", M_PLASTIC, v3(0.95f, 0.80f, 0.50f), 0.12f, P_NONE,
                               v3(0), v3(3.2f, 1.4f, 0.35f));
    int matWick        = m.add("wick", M_DIFFUSE, v3(0.05f, 0.04f, 0.03f), 0.9f, P_NONE,
                               v3(0), v3(2.2f, 0.5f, 0.08f));
    int matFlame       = m.add("flame", M_ADDITIVE, v3(1), 0.0f, P_FLAME, v3(1), v3(20, 10, 2));

    // Woodland Snow & Stone
    int matSnow      = m.add("snow", M_PLASTIC, v3(0.86f, 0.90f, 0.96f), 0.52f, P_SNOW);
    int matSnowFlake = m.add("snowflake", M_DIFFUSE, v3(0.92f, 0.95f, 1.0f), 0.8f);
    int matStone     = m.add("stone", M_DIFFUSE, v3(0.30f, 0.32f, 0.35f), 0.85f);

    // Glowing Resin Cabin Materials
    int matResinLog   = m.add("resin_log", M_PLASTIC, v3(0.28f, 0.12f, 0.05f), 0.30f, P_CABIN_RESIN,
                              v3(0), v3(0.32f, 0.13f, 0.03f)); // Warm glowing resin walls!
    int matResinRoof  = m.add("resin_roof", M_PLASTIC, v3(0.14f, 0.06f, 0.025f), 0.35f);
    int matResinDoor  = m.add("resin_door", M_PLASTIC, v3(0.38f, 0.09f, 0.06f), 0.32f, P_CABIN_RESIN,
                              v3(0), v3(0.18f, 0.06f, 0.015f));
    int matWindowGlow = m.add("cabin_window", M_EMIT, v3(1), 0.0f, P_NONE,
                              v3(1), v3(18.0f, 9.5f, 2.4f), 0, 1.5f, MF_SEETHRU);
    int matWreath     = m.add("wreath", M_VELVET, v3(0.06f, 0.24f, 0.09f), 0.9f, P_FELT, v3(0.12f, 0.34f, 0.14f));
    int matBerry      = m.add("berry", M_PLASTIC, v3(0.65f, 0.04f, 0.04f), 0.25f);
    int matSmoke      = m.add("smoke", M_TRANSLUCENT, v3(0.55f, 0.58f, 0.64f), 0.9f, P_NONE, v3(0.45f, 0.48f, 0.54f),
                              v3(0), 0, 1.5f, MF_SEETHRU);

    // Pine Tree Felt & Bark
    int matTrunk = m.add("trunk", M_DIFFUSE, v3(0.16f, 0.08f, 0.035f), 0.88f, P_BARK);
    int matPine  = m.add("pine_felt", M_VELVET, v3(0.055f, 0.20f, 0.10f), 0.92f, P_FELT, v3(0.11f, 0.30f, 0.16f));

    // Fuzzy Wool-Felt Mice & Glossy Button Eyes
    int matMomFelt   = m.add("mom_felt", M_VELVET, v3(0.36f, 0.31f, 0.28f), 0.95f, P_FELT, v3(0.54f, 0.48f, 0.43f));
    int matBabyFelt  = m.add("baby_felt", M_VELVET, v3(0.48f, 0.42f, 0.38f), 0.95f, P_FELT, v3(0.68f, 0.61f, 0.56f));
    int matBellyFelt = m.add("belly_felt", M_VELVET, v3(0.76f, 0.69f, 0.60f), 0.95f, P_FELT, v3(0.88f, 0.82f, 0.75f));
    int matPinkFelt  = m.add("pink_felt", M_VELVET, v3(0.72f, 0.36f, 0.40f), 0.95f, P_FELT, v3(0.86f, 0.52f, 0.56f));
    int matRedScarf  = m.add("red_scarf", M_VELVET, v3(0.58f, 0.06f, 0.06f), 0.95f, P_FELT, v3(0.78f, 0.16f, 0.14f));
    int matTealScarf = m.add("teal_scarf", M_VELVET, v3(0.08f, 0.34f, 0.24f), 0.95f, P_FELT, v3(0.16f, 0.52f, 0.38f));
    int matButton    = m.add("button_eye", M_PLASTIC, v3(0.025f, 0.025f, 0.032f), 0.12f);
    int matBtnHole   = m.add("button_hole", M_DIFFUSE, v3(0.005f, 0.005f, 0.007f), 0.95f);
    int matRedThread = m.add("red_thread", M_DIFFUSE, v3(0.72f, 0.10f, 0.10f), 0.85f);
    int matTealThrd  = m.add("teal_thread", M_DIFFUSE, v3(0.12f, 0.56f, 0.40f), 0.85f);
    int matStitch    = m.add("stitch", M_DIFFUSE, v3(0.12f, 0.10f, 0.09f), 0.85f);

    // Steaming Hot Cocoa Mug Materials
    int matMugOuter   = m.add("mug_outer", M_PLASTIC, v3(0.42f, 0.055f, 0.065f), 0.14f, P_CERAMIC, v3(0.18f, 0.02f, 0.02f));
    int matMugInner   = m.add("mug_inner", M_PLASTIC, v3(0.86f, 0.80f, 0.72f), 0.12f, P_CERAMIC, v3(0.55f, 0.46f, 0.36f));
    int matHotCocoa   = m.add("hot_cocoa", M_PLASTIC, v3(0.085f, 0.032f, 0.014f), 0.08f);
    int matMarshmallow = m.add("marshmallow", M_VELVET, v3(0.92f, 0.88f, 0.82f), 0.90f);
    int matSteam      = m.add("cocoa_steam", M_ADDITIVE, v3(1), 0.0f, P_STEAM, v3(1), v3(0.4f, 0.35f, 0.28f));

    // ------------------------------------------------------------------ Lights
    L_CANDLE = m.light({"candle"}, 3.0f, false);
    L_CABIN  = m.light({"cabin"},  2.0f, false);
    L_KEY    = m.light({"key"},    1.2f, false);
    L_RIM    = m.light({"rim"},    0.8f, false);

    // ------------------------------------------------------------------ 1. Round Oak Side Table (y = 0 at tabletop)
    {
      const float tableR = 6.2f * S;      // 0.155 m
      const float topT   = 0.32f * S;     // 0.008 m
      const float underY = -topT;
      const float floorY = -8.2f * S;     // -0.205 m

      // Tabletop slab + bullnose rim
      cyl(m.stat, Mid(), tableR, underY, 0.0f, matOak, 72, true);
      addTorus(m.stat, Mt(v3(0, -topT * 0.5f, 0)), tableR - 0.0005f, topT * 0.5f, 72, 16, matOak);

      // Hollow circular apron skirt (revolve closed rectangular ring)
      const float apOut = 5.45f * S, apIn = 5.12f * S, apH = 0.62f * S;
      std::vector<float> ar = {apIn, apOut, apOut, apIn, apIn};
      std::vector<float> ay = {underY - apH, underY - apH, underY + 0.0005f, underY + 0.0005f, underY - apH};
      revolve(m.stat, Mid(), 64, ar, ay, matOakDark);
      addTorus(m.stat, Mt(v3(0, underY - apH, 0)), (apOut + apIn) * 0.5f, 0.06f * S, 64, 12, matOak);

      // Structural cross-battens under the tabletop
      for (int i = 0; i < 2; i++) {
        box(m.stat, Mt(v3(0, underY - 0.14f * S, 0)) * Mry(i * PI * 0.5f + PI * 0.25f),
            v3(0), v3(apIn * 1.01f, 0.14f * S, 0.24f * S), matOakDark);
      }

      // 4 Lathe-turned oak legs
      const float legOrbit = 5.15f * S;
      const float legH = (underY + 0.0005f) - floorY;
      std::vector<float> lr = {
        0.0f, 0.16f*S, 0.20f*S, 0.17f*S, 0.23f*S, 0.18f*S,
        0.24f*S, 0.29f*S, 0.24f*S, 0.28f*S, 0.34f*S, 0.26f*S, 0.35f*S, 0.35f*S, 0.0f
      };
      std::vector<float> ly = {
        0.0f, 0.0f, 0.12f*S, 0.30f*S, 0.55f*S, 0.72f*S,
        2.0f*S, 2.2f*S, 2.4f*S, legH - 1.5f*S, legH - 1.15f*S, legH - 0.85f*S, legH - 0.65f*S, legH, legH
      };
      for (int i = 0; i < 4; i++) {
        float ang = (i / 4.0f) * 2.0f * PI + PI * 0.25f;
        revolve(m.stat, Mt(v3(cosf(ang) * legOrbit, floorY, sinf(ang) * legOrbit)), 24, lr, ly, matOak);
      }

      // Lower circular oak shelf + X-stretchers
      const float shelfY = floorY + 2.2f * S;
      const float shelfR = 4.92f * S;
      const float shelfT = 0.22f * S;
      cyl(m.stat, Mid(), shelfR, shelfY - shelfT * 0.5f, shelfY + shelfT * 0.5f, matOak, 64, true);
      addTorus(m.stat, Mt(v3(0, shelfY, 0)), shelfR - 0.0003f, shelfT * 0.48f, 64, 14, matOak);
      for (int i = 0; i < 2; i++) {
        box(m.stat, Mt(v3(0, shelfY - shelfT * 0.5f - 0.10f * S, 0)) * Mry(i * PI * 0.5f + PI * 0.25f),
            v3(0), v3(legOrbit, 0.12f * S, 0.17f * S), matOakDark);
      }
    }

    // ------------------------------------------------------------------ 2. Turned Mahogany Pedestal & "Nome, Sweet Nome" Plaque
    {
      const M34 Xg = Mt(v3(GLOBE_OX, 0.0f, GLOBE_OZ));
      // Turned profile from y = 0.0 (tabletop) up to y = 1.27*S (base of glass dome)
      std::vector<float> pr = {
        0.0f, 3.16f*S, 3.12f*S, 3.05f*S, 2.74f*S, 2.83f*S, 2.75f*S, 2.58f*S, 0.0f
      };
      std::vector<float> py = {
        0.0f, 0.0f, 0.16f*S, 0.16f*S, 0.80f*S, 0.85f*S, 0.90f*S, 1.27f*S, 1.27f*S
      };
      revolve(m.stat, Xg, 64, pr, py, matMahogany);

      // Gold brass decorative collar
      addTorus(m.stat, Xg * Mt(v3(0, 1.27f * S, 0)), 2.59f * S, 0.048f * S, 64, 14, matBrass);

      // Curved engraved brass nameplate ("Nome, Sweet Nome") on the front (+Z) of the pedestal
      // u runs 0..1 left-to-right (angle -0.38 to +0.38 around +Z), v runs 0..1 bottom-to-top
      auto Pplaque = [=](float u, float v) {
        float ang = flerp(-0.38f, 0.38f, u);
        float y = flerp(0.32f * S, 0.68f * S, v);
        // Match the tapered mahogany lowerBase radius plus 0.6 mm stand-off
        float r = flerp(2.99f * S, 2.83f * S, v) + 0.0006f;
        return v3(r * sinf(ang), y, r * cosf(ang));
      };
      param(m.stat, Xg, 32, 8, matPlaque, Pplaque, facesIn(Pplaque, 0.5f, 0.5f, v3(0, 0, 1)));
    }

    // ------------------------------------------------------------------ 3. Snowy Woodland Floor & Stepping Stones
    {
      // Snow base cap inside the lower globe
      cyl(m.stat, Mt(v3(GLOBE_OX, 0.0f, GLOBE_OZ)), 2.60f * S, 1.02f * S, 1.48f * S, matSnow, 56, true);

      struct Mound { float x, y, z, rx, ry, rz; };
      Mound mounds[4] = {
        {-0.9f, -1.38f, -0.5f, 1.5f, 0.35f, 1.4f},
        { 1.0f, -1.40f, -0.6f, 1.3f, 0.32f, 1.3f},
        { 0.2f, -1.42f,  0.85f, 1.6f, 0.30f, 1.2f},
        {-0.7f, -1.44f,  0.9f, 1.2f, 0.26f, 1.1f}
      };
      for (const auto& md : mounds) {
        rbox(m.stat, Mt(fromThree(md.x, md.y, md.z)), v3(0),
             v3(md.rx * S, md.ry * S, md.rz * S), 1.0f, matSnow, 24, 14);
      }

      // Stepping stones
      float stones[3][3] = {{-0.52f, 0.35f, 0.16f}, {-0.32f, 0.62f, 0.14f}, {-0.08f, 0.84f, 0.15f}};
      for (int i = 0; i < 3; i++) {
        rbox(m.stat, Mt(fromThree(stones[i][0], -1.16f, stones[i][1])), v3(0),
             v3(stones[i][2] * 1.2f * S, stones[i][2] * 0.35f * S, stones[i][2] * S), 0.6f, matStone, 12, 8);
      }
    }

    // ------------------------------------------------------------------ 4. Glowing Miniature Resin Cabin
    {
      M34 Xc = Mt(fromThree(-0.88f, -1.14f, -0.45f)) * Mry(0.38f) * Ms(S);
      const float W = 1.35f, H = 0.95f, D = 1.15f;

      // Core walls
      box(m.stat, Xc, v3(0, H * 0.5f, 0), v3((W - 0.1f) * 0.5f, H * 0.5f, (D - 0.1f) * 0.5f), matResinLog);

      // Stacked horizontal logs on all 4 walls
      const int numLogs = 7;
      const float logR = (H / numLogs) * 0.56f;
      for (int i = 0; i < numLogs; i++) {
        float y = logR + i * (H / numLogs);
        for (int s = -1; s <= 1; s += 2) {
          cyl(m.stat, Xc * Mt(v3(0, y, s * D * 0.5f)) * Mrz(PI * 0.5f),
              logR, -(W + 0.14f) * 0.5f, (W + 0.14f) * 0.5f, matResinLog, 12, true);
          cyl(m.stat, Xc * Mt(v3(s * W * 0.5f, y + 0.02f, 0)) * Mrx(PI * 0.5f),
              logR, -(D + 0.14f) * 0.5f, (D + 0.14f) * 0.5f, matResinLog, 12, true);
        }
      }

      // Gable triangle under roof
      std::vector<float> gxy = {-W * 0.5f, 0.0f, W * 0.5f, 0.0f, 0.0f, 0.62f};
      extrude(m.stat, Xc * Mt(v3(0, H, 0)), gxy, D * 0.5f, matResinLog);

      // Pitched roof slopes + thick snow drifts
      float pitch = atan2f(0.62f, W * 0.5f);
      float slopeLen = hypotf(W * 0.5f, 0.62f) + 0.24f;
      for (int side = -1; side <= 1; side += 2) {
        M34 Xr = Xc * Mt(v3(0, H + 0.62f, 0)) * Mrz(-side * pitch);
        box(m.stat, Xr, v3(side * (slopeLen * 0.5f - 0.05f), 0, 0),
            v3(slopeLen * 0.5f, 0.04f, (D + 0.32f) * 0.5f), matResinRoof);
        roundBox(m.stat, Xr, v3(side * (slopeLen * 0.5f - 0.04f), 0.08f, 0),
                 v3((slopeLen + 0.04f) * 0.5f, 0.058f, (D + 0.36f) * 0.5f), 0.03f, matSnow, 3);
      }
      // Snow ridge along roof peak
      cyl(m.stat, Xc * Mt(v3(0, H + 0.67f, 0)) * Mrx(PI * 0.5f),
          0.11f, -(D + 0.36f) * 0.5f, (D + 0.36f) * 0.5f, matSnow, 14, true);

      // Front door, holiday wreath, berries
      box(m.stat, Xc, v3(-0.22f, 0.31f, D * 0.5f + 0.02f), v3(0.19f, 0.31f, 0.07f), matResinRoof);
      box(m.stat, Xc, v3(-0.22f, 0.29f, D * 0.5f + 0.03f), v3(0.15f, 0.28f, 0.08f), matResinDoor);
      addTorus(m.stat, Xc * Mt(v3(-0.22f, 0.41f, D * 0.5f + 0.12f)) * Mrx(PI * 0.5f),
               0.08f, 0.028f, 20, 10, matWreath);
      for (int b = 0; b < 4; b++) {
        float ang = (b / 4.0f) * 2.0f * PI + 0.4f;
        m.sph.push_back({xfP(Xc, v3(-0.22f + cosf(ang) * 0.08f, 0.41f + sinf(ang) * 0.08f, D * 0.5f + 0.145f)),
                         0.022f * S, matBerry, -1});
      }

      // Glowing front and side windows with muntin crossbars and snow sills
      auto addWindow = [&](V3 pos, float rotY) {
        M34 Xw = Xc * Mt(pos) * Mry(rotY);
        box(m.stat, Xw, v3(0), v3(0.19f, 0.19f, 0.06f), matResinRoof);
        box(m.stat, Xw, v3(0, 0, 0.008f), v3(0.15f, 0.15f, 0.065f), matWindowGlow);
        box(m.stat, Xw, v3(0, 0, 0.014f), v3(0.015f, 0.16f, 0.072f), matResinRoof);
        box(m.stat, Xw, v3(0, 0, 0.014f), v3(0.16f, 0.015f, 0.072f), matResinRoof);
        roundBox(m.stat, Xw, v3(0, -0.19f, 0.03f), v3(0.21f, 0.032f, 0.09f), 0.015f, matSnow, 2);
      };
      addWindow(v3(0.30f, 0.48f, D * 0.5f + 0.02f), 0.0f);
      addWindow(v3(W * 0.5f + 0.02f, 0.48f, 0.0f), PI * 0.5f);

      // Stone chimney + gentle smoke puffs
      box(m.stat, Xc, v3(-W * 0.5f - 0.08f, 0.78f, -0.18f), v3(0.17f, 0.675f, 0.17f), matStone);
      for (int s = 0; s < 4; s++) {
        float t = (s + 0.35f) / 4.0f;
        V3 sp = xfP(Xc, v3(-W * 0.5f - 0.08f + sinf(t * 4.5f) * 0.06f, 1.56f + t * 0.55f, -0.18f));
        m.sph.push_back({sp, (0.06f + t * 0.07f) * S, matSmoke, -1});
      }
    }

    // ------------------------------------------------------------------ 5. Snow-Dusted Pine Trees
    addPineTree(m.stat, Mt(fromThree(1.05f, -1.18f, -0.42f)), 0.95f, matTrunk, matPine, matSnow);
    addPineTree(m.stat, Mt(fromThree(0.22f, -1.16f, -1.45f)), 0.48f, matTrunk, matPine, matSnow);

    // ------------------------------------------------------------------ 6. Felt Mother Mouse & Baby Mouse
    M34 Xmice = Mt(fromThree(0.32f, -1.17f, 0.72f));
    addFeltMouse(m.stat, Xmice * Mt(v3(-0.18f * S, 0, -0.04f * S)) * Mry(0.28f), 0.92f,
                 matMomFelt, matBellyFelt, matPinkFelt, matRedScarf,
                 matButton, matBtnHole, matRedThread, matStitch,
                 v3(0.12f, -0.12f, -0.14f), false);

    addFeltMouse(m.stat, Xmice * Mt(v3(0.22f * S, 0, 0.12f * S)) * Mry(-0.48f), 0.54f,
                 matBabyFelt, matBellyFelt, matPinkFelt, matTealScarf,
                 matButton, matBtnHole, matTealThrd, matStitch,
                 v3(-0.22f, 0.15f, 0.18f), true);

    // ------------------------------------------------------------------ 7. Animated Swirling Snowflakes Inside the Water (220 instances)
    {
      // Tiny sphere triangle prototype scaled per snowflake instance (protos use TriBlas)
      rbox(m.protos["flake"].m, Mid(), v3(0), v3(0.001f), 1.0f, matSnowFlake, 8, 6);

      flakes.clear();
      Rng rng(2026);
      float maxR = GLOBE_R_IN - 0.0045f;
      for (int i = 0; i < 220; i++) {
        // Uniform disk distribution weighted gently across the globe interior
        float rOrbit = sqrtf(rng.u()) * (maxR * 0.92f);
        flakes.push_back({
          rOrbit,
          rng.r(0.0f, 2.0f * PI),
          rng.u(),                    // initial vertical fall phase [0..1)
          rng.r(0.085f, 0.130f),      // gentle fall speed (~8-12 s top-to-bottom)
          rng.r(0.16f, 0.34f),        // gentle water vortex swirl (rad/s)
          rng.r(1.2f, 2.6f),          // subtle horizontal flutter frequency
          rng.r(0.60f, 1.15f)         // flake radius multiplier (0.6 - 1.15 mm)
        });
      }
    }

    // ------------------------------------------------------------------ 8. Optically Accurate Water-Filled Glass Globe & Top Air Bubble
    {
      const V3 gc = v3(GLOBE_OX, GLOBE_CY, GLOBE_OZ);
      const float thBase  = acosf(-0.038f / GLOBE_R_OUT);      // where dome meets mahogany collar (~120 deg)
      const float thWater = acosf(WATER_Y_LOC / GLOBE_R_IN);   // polar angle of top air-bubble waterline (~30 deg)

      // A) Air <-> Glass boundary:
      //    Use an exact analytic sphere (m.sph) for the outer dome so its geometric normal s.ng is 100% smooth
      //    with zero faceting! (Its bottom at y=-0.005 m is completely enclosed inside the pedestal & oak tabletop.)
      m.sph.push_back({gc, GLOBE_R_OUT, matGlass, -1});

      //    Upper inner glass dome facing into the top air bubble (high-res tessellation, crown -> waterline)
      {
        std::vector<float> ri, yi;
        int nAir = 48;
        for (int i = 0; i <= nAir; i++) {
          float th = flerp(0.0f, thWater, (float)i / nAir);
          ri.push_back(i == 0 ? 0.0f : GLOBE_R_IN * sinf(th));
          yi.push_back(GLOBE_R_IN * cosf(th));
        }
        revolve(m.stat, Mt(gc), 256, ri, yi, matGlass);
      }

      // B) Submerged Glass <-> Water boundary (high-res 256x128 tessellation, waterline -> base => inward normal, IOR = 1.125)
      {
        std::vector<float> r, y;
        int nSub = 128;
        for (int i = 0; i <= nSub; i++) {
          float th = flerp(thWater, thBase, (float)i / nSub);
          r.push_back(GLOBE_R_IN * sinf(th));
          y.push_back(GLOBE_R_IN * cosf(th));
        }
        revolve(m.stat, Mt(gc), 256, r, y, matGlassWater);
      }

      // C) Top Water <-> Air meniscus surface at WATER_Y_LOC (smoothly curved capillary edge, normal UP into Air bubble)
      {
        float rW = GLOBE_R_IN * sinf(thWater) + 0.0001f;
        std::vector<float> rw, yw;
        int nMen = 16;
        for (int i = 0; i <= nMen; i++) {
          float t = (float)i / nMen; // 0 at outer glass wall -> 1 at center
          float rr = flerp(rW, 0.0f, t);
          // Smooth exponential capillary rise right near the inner glass wall
          float distFromWall = rW - rr;
          float rise = 0.0016f * expf(-distFromWall / 0.0014f);
          rw.push_back(i == nMen ? 0.0f : rr);
          yw.push_back(WATER_Y_LOC + rise);
        }
        revolve(m.stat, Mt(gc), 192, rw, yw, matWaterTop);
      }

      // D) Trapped micro air bubbles clinging beneath the waterline meniscus
      {
        Rng rng(777);
        float rW = GLOBE_R_IN * sinf(thWater);
        for (int b = 0; b < 22; b++) {
          bool edge = b < 16;
          float ang = (b / 16.0f) * 2.0f * PI + rng.r(-0.15f, 0.15f);
          float dist = edge ? rW - rng.r(0.0012f, 0.0030f) : rng.r(0.0f, rW * 0.72f);
          float br = edge ? rng.r(0.0006f, 0.0012f) : rng.r(0.0007f, 0.0015f);
          m.sph.push_back({gc + v3(cosf(ang) * dist, WATER_Y_LOC - br * 1.15f, sinf(ang) * dist),
                           br, matAirBubble, -1});
        }
      }
    }

    // ------------------------------------------------------------------ 9. Small Light-Emitting Votive Candle (Left of Globe)
    {
      const V3 vc = v3(-4.45f * S, 0.0f, 1.15f * S);
      const float cupH = 1.18f * S;   // 2.95 cm tall
      const float topR = 0.58f * S;   // 1.45 cm
      const float botR = 0.46f * S;   // 1.15 cm
      const float wall = 0.055f * S;  // 1.4 mm glass wall
      const float baseH = 0.18f * S;

      // Hollow frosted amber glass votive cup (high-res 128 segments for smooth glass refraction)
      std::vector<float> vr = {
        0.0f, botR, topR, topR - wall * 0.5f, topR - wall, botR - wall, 0.0f
      };
      std::vector<float> vy = {
        0.0f, 0.0f, cupH, cupH + wall * 0.4f, cupH, baseH, baseH
      };
      revolve(m.stat, Mt(vc), 128, vr, vy, matVotiveGlass);

      // Creamy warm beeswax cylinder inside cup
      const float waxH = 0.84f * S;
      std::vector<float> wr = {0.0f, botR - wall - 0.0004f, topR - wall - 0.0006f, 0.0f};
      std::vector<float> wy = {baseH + 0.0003f, baseH + 0.0003f, baseH + waxH, baseH + waxH};
      revolve(m.stat, Mt(vc), 36, wr, wy, matWax);

      // Melted glowing liquid wax pool at top of candle
      cyl(m.stat, Mt(vc), topR - wall - 0.001f, baseH + waxH, baseH + waxH + 0.0008f, matWaxPool, 32, true);

      // Charred cotton wick
      cyl(m.stat, Mt(vc + v3(0, baseH + waxH, 0)) * Mrz(0.06f),
          0.00055f, 0.0f, 0.0042f, matWick, 8, true);

      // Sculpted additive teardrop flame prototype (animated flicker in instances())
      auto Pflame = [=](float u, float v) {
        float th = u * 2.0f * PI;
        float r = 0.0032f * sinf(v * PI) * (v > 0.35f ? 1.0f - powf((v - 0.35f) / 0.65f, 1.3f) * 0.72f : 1.0f);
        float y = v * 0.011f;
        return v3(r * cosf(th), y, -r * sinf(th));
      };
      param(m.protos["flame"].m, Mid(), 16, 16, matFlame, Pflame);
    }

    // ------------------------------------------------------------------ 10. Steaming Mug of Hot Cocoa with Floating Marshmallows (Right of Globe)
    {
      const float mugScale = 1.15f;
      const V3 mc = v3(4.25f * S, 0.0f, 0.85f * S); // (+0.106 m, 0, +0.021 m)
      const M34 Xm = Mt(mc) * Mry(-0.32f) * Ms(mugScale);
      const float mugH   = 2.15f * S; // 5.38 cm tall
      const float mugR   = 0.94f * S; // 2.35 cm radius
      const float wallT  = 0.11f * S; // 2.75 mm ceramic wall
      const float cocoaY = mugH * 0.92f;

      // Glazed cranberry ceramic outer body (turned with subtle cozy belly & foot ring)
      {
        std::vector<float> r = {
          0.0f, mugR * 0.82f, mugR * 0.86f, mugR * 0.94f, mugR * 1.01f, mugR * 1.02f, mugR * 1.00f,
          mugR - wallT * 0.35f
        };
        std::vector<float> y = {
          0.0f, 0.0f, 0.10f * S, 0.32f * S, mugH * 0.45f, mugH * 0.78f, mugH - 0.04f * S,
          mugH + 0.03f * S
        };
        revolve(m.stat, Xm, 64, r, y, matMugOuter);
      }

      // Glazed cream stoneware inner lip & interior wall down to bottom
      {
        std::vector<float> r = {
          mugR - wallT * 0.35f, mugR - wallT * 0.75f, mugR - wallT, mugR - wallT * 1.08f, mugR * 0.74f, 0.0f
        };
        std::vector<float> y = {
          mugH + 0.03f * S, mugH + 0.02f * S, mugH - 0.06f * S, mugH * 0.50f, 0.22f * S, 0.20f * S
        };
        revolve(m.stat, Xm, 64, r, y, matMugInner);
      }

      // C-shaped ceramic mug handle swept along a Catmull-Rom curve on the +X side
      {
        std::vector<V3> hCtrl = {
          v3(mugR * 0.94f, mugH * 0.76f, 0.0f),
          v3(mugR * 1.48f, mugH * 0.79f, 0.0f),
          v3(mugR * 1.62f, mugH * 0.49f, 0.0f),
          v3(mugR * 1.44f, mugH * 0.23f, 0.0f),
          v3(mugR * 0.90f, mugH * 0.25f, 0.0f)
        };
        auto hPts = curve(hCtrl, 10);
        std::vector<V3> hWorld;
        std::vector<float> hRad;
        for (size_t i = 0; i < hPts.size(); i++) {
          hWorld.push_back(xfP(Xm, hPts[i]));
          float u = (float)i / (hPts.size() - 1);
          float swell = 1.0f + 0.14f * sinf(u * PI);
          hRad.push_back(0.115f * S * mugScale * swell);
        }
        tube(m.stat, hWorld, hRad, 16, matMugOuter, true);
      }

      // Rich glossy dark hot cocoa liquid surface
      cyl(m.stat, Xm, mugR - wallT + 0.0004f, cocoaY - 0.004f, cocoaY, matHotCocoa, 56, true);

      // 8 Pillowy floating mini-marshmallows half-submerged in the hot cocoa
      struct MarshSpec { float x, z, tiltX, tiltZ, yaw, r, h; };
      MarshSpec marshmallows[8] = {
        { 0.05f,  0.04f,  0.22f, -0.18f, 0.4f, 0.145f, 0.19f},
        {-0.34f,  0.18f, -0.26f,  0.20f, 1.2f, 0.138f, 0.18f},
        { 0.36f, -0.16f,  0.15f,  0.30f, 2.1f, 0.142f, 0.19f},
        {-0.18f, -0.34f,  0.32f,  0.12f, 0.8f, 0.135f, 0.17f},
        { 0.24f,  0.34f, -0.18f, -0.28f, 1.7f, 0.132f, 0.18f},
        {-0.46f, -0.14f,  0.25f, -0.22f, 2.6f, 0.130f, 0.17f},
        { 0.44f,  0.16f, -0.20f,  0.25f, 0.2f, 0.128f, 0.16f},
        { 0.08f, -0.44f, -0.14f, -0.16f, 1.0f, 0.136f, 0.18f}
      };
      for (const auto& ms : marshmallows) {
        M34 Xmm = Xm * Mt(v3(ms.x * S, cocoaY + 0.0014f, ms.z * S))
                     * Mry(ms.yaw) * Mrx(ms.tiltX) * Mrz(ms.tiltZ);
        // Pillowy rounded cylinder superquadric (e = 0.38 looks just like a soft mini marshmallow!)
        rbox(m.stat, Xmm, v3(0), v3(ms.r * 1.15f * S, ms.h * 0.58f * S, ms.r * 1.15f * S), 0.38f, matMarshmallow, 20, 14);
      }

      // 4 Delicate curling wisps of rising steam above the hot cocoa (prototype animated via P_STEAM time + gentle sway)
      for (int w = 0; w < 4; w++) {
        float ang = w * (PI * 0.42f) + 0.25f;
        float ox = cosf(ang * 2.1f) * 0.22f * S;
        float oz = sinf(ang * 1.7f) * 0.22f * S;
        float steamH = (2.8f + (w % 2) * 0.7f) * S;
        float phase = w * 1.65f;
        auto Psteam = [=](float u, float v) {
          float width = flerp(0.32f * S, 0.85f * S, v);
          float s = (u - 0.5f) * width;
          float curlX = sinf(v * 5.2f + phase) * (0.28f * S) * v;
          float curlZ = cosf(v * 4.4f + phase * 1.3f) * (0.22f * S) * v;
          float ca = cosf(ang), sa = sinf(ang);
          return v3(ox + curlX + s * ca, 0.002f + v * steamH, oz + curlZ + s * sa);
        };
        param(m.protos["steam"].m, Mid(), 12, 28, matSteam, Psteam);
      }
    }
  }

  void instances(float t, std::vector<PlacedInst>& out) {
    // 1. Flickering candle flame (subtle sway + breathing scale)
    const float fl = candleFlicker(t);
    const V3 flameBase = v3(-4.45f * S, (0.18f + 0.84f) * S + 0.0028f, 1.15f * S);
    out.push_back({
      "flame",
      Mt(flameBase)
        * Mrz(sinf(t * 5.8f) * 0.09f)
        * Mrx(cosf(t * 4.9f) * 0.07f)
        * Ms3(v3(1.0f - fl * 0.35f, 1.0f + fl * 0.85f, 1.0f - fl * 0.35f))
    });

    // 2. Gently swaying curling steam ribbons above the hot cocoa
    const float mugScale = 1.15f;
    const float cocoaY   = (2.15f * S) * 0.92f;
    const V3 mc = v3(4.25f * S, 0.0f, 0.85f * S);
    out.push_back({
      "steam",
      Mt(mc) * Mry(-0.32f + sinf(t * 0.85f) * 0.09f)
        * Ms(mugScale)
        * Mt(v3(0.0f, cocoaY, 0.0f))
        * Mrz(sinf(t * 1.25f) * 0.045f)
        * Mrx(cosf(t * 1.05f) * 0.035f)
    });

    // 3. 220 Drifting, gently swirling snowflakes falling inside the water-filled snow globe
    const float maxR = GLOBE_R_IN - 0.0045f;
    for (const auto& fk : flakes) {
      float u = fract(fk.phase + t * fk.speed);
      float yMin = -0.024f;
      float yMax = fminf(WATER_Y_LOC - 0.003f, sqrtf(fmaxf(1e-5f, maxR * maxR - fk.rOrbit * fk.rOrbit)));
      if (yMax <= yMin + 0.004f) yMax = yMin + 0.005f;
      float y = flerp(yMax, yMin, u);
      float maxHoriz = sqrtf(fmaxf(1e-6f, maxR * maxR - y * y)) * 0.95f;
      float rr = fminf(fk.rOrbit, maxHoriz);
      float ang = fk.ang0 + t * fk.swirlRate + sinf(t * fk.wobbleFreq + fk.phase * 6.2831853f) * 0.12f;
      // Smoothly materialize near the top waterline and fade out as each flake settles onto the snow
      float fade = smooth(0.0f, 0.08f, u) * smooth(1.0f, 0.90f, u);
      float sc = fk.size * fmaxf(fade, 0.001f);
      out.push_back({
        "flake",
        Mt(v3(GLOBE_OX + cosf(ang) * rr, GLOBE_CY + y, GLOBE_OZ + sinf(ang) * rr)) * Ms(sc)
      });
    }
  }

  void frame(float t, ember::Frame& f) {
    // 1. Flickering Votive Candle Light (warm golden flame illuminating the oak table & snow globe)
    const float fl = candleFlicker(t);
    const V3 candlePos = v3(
      -4.45f * S + sinf(t * 5.8f) * 0.0005f,
      (0.18f + 0.84f + 0.30f) * S + fl * 0.0006f,
      1.15f * S + cosf(t * 4.9f) * 0.0005f
    );
    f.lights[L_CANDLE] = ember::sphereLight(candlePos, 0.0045f, v3(220.0f, 95.0f, 24.0f) * (1.0f + fl * 1.45f));
    f.mats[f.model.M("wax_pool")].e = v3(3.2f, 1.4f, 0.35f) * (1.0f + fl * 0.95f);

    // 2. Glowing Resin Cabin Interior/Window Light (casts cozy warm glow onto the snow, pine, and felt mice!)
    const V3 cabinLightPos = fromThree(-0.55f, -0.62f, 0.25f);
    f.lights[L_CABIN] = ember::sphereLight(cabinLightPos, 0.0055f, v3(36.0f, 17.0f, 4.2f));

    // 3. Soft warm parlor key fill light (keeps the oak grain, felt mice, mug, and brass plaque nicely sculpted)
    f.lights[L_KEY] = ember::sphereLight(v3(0.38f, 0.44f, 0.48f), 0.14f, v3(6.5f, 5.6f, 4.4f));

    // 4. Cool winter moonlit rim light from back-right (catches the glass dome, top air bubble, and felt edges)
    f.lights[L_RIM] = ember::sphereLight(v3(0.42f, 0.32f, -0.45f), 0.12f, v3(4.5f, 6.8f, 11.5f));

    // Subtle filmic bloom so the candle flame and glowing resin cabin windows have a natural soft halo
    f.look.bloom = 0.14f;
  }

  Camera camera(float) {
    // Frame the votive candle (left), snow globe (center), and steaming hot cocoa mug (right) cleanly in 16:9
    return Camera{
      v3(-0.005f, 0.142f, 0.368f), // pos
      v3( 0.004f, 0.060f, 0.000f), // tgt
      40.0f,                        // fov (vertical degrees)
      0.0042f,                      // soft shallow depth of field for cozy fireplace bokeh
      0.37f                         // focus right on the snow globe, candle, and mug
    };
  }

  float exposure(float) { return 1.15f; }
};

static_assert(has_pattern<SnowGlobeScene>::value, "SnowGlobeScene::pattern signature mismatch");
static_assert(ember::has_host_frame<SnowGlobeScene>::value, "SnowGlobeScene::frame signature mismatch");

int main(int c, char** v) { return ember::run<SnowGlobeScene>(c, v); }
