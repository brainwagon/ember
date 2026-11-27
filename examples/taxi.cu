// taxi.cu - Photorealistic classic New York City yellow taxi cab on a Manhattan street at twilight.
//
// Features:
// - Sculpted automotive body with barrel-curved fenders, genuine circular wheel-arch cutouts,
//   flared fender lips, crowned hood with power dome, and watertight greenhouse with tumblehome windows
// - Custom device pattern() shader: NYC Medallion Yellow clearcoat paint, flush black-and-white
//   checkerboard waistline stripe, crisp door/hood/trunk panel shut lines, and subtle clearcoat flake
// - Backlit aerodynamic "TAXI" roof topper with crisp glowing amber acrylic and dark silhouetted lettering
// - True recessed chrome eggcrate front grille, recessed quad headlights with parabolic reflectors,
//   glowing bulbs, clear lenses, wraparound amber turn signals, and heavy push bumpers
// - Properly oriented outward-facing wheels: radial tread tires (P_TIRE), steel dish rims,
//   chrome trim rings, polished chrome "dog dish" hubcaps, lug nuts, and disc brakes; steered front stance
// - Detailed interior visible through tinted safety glass: dash, steering wheel, rearview mirror,
//   acrylic taxi partition, bucket/bench seats, and glowing red digital LED taximeter
// - Grounded Manhattan twilight streetscape: damp textured asphalt (P_ASPHALT) with lane markings,
//   concrete sidewalk, multi-story brick brownstone with recessed warm storefronts and striped awnings,
//   cast-iron street lamps, fire hydrant, and a procedural Manhattan twilight HDRI sky dome
//
//   bin/ember-build examples/taxi.cu -o out/taxi
//   out/taxi --still 0 --size 1280x720 --spp 128 --out out/taxi.png
#include <ember/run.h>
#include <filesystem>
#include <cmath>
#include <vector>

enum TaxiPattern {
  P_TAXI_BODY = P_SCENE,
  P_TAXI_SIGN,
  P_TIRE,
  P_ASPHALT,
  P_CONCRETE,
  P_AWNING
};

namespace {

HD float flerp(float a, float b, float t) { return a + (b - a) * t; }

// Catmull-Rom spline through control points
std::vector<V3> curve(const std::vector<V3>& p, int n) {
  std::vector<V3> o;
  for (size_t i = 0; i + 1 < p.size(); i++) {
    V3 p0 = p[i ? i - 1 : 0], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2 < p.size() ? i + 2 : i + 1];
    for (int k = 0; k < n; k++) {
      float t = (float)k / n, t2 = t * t, t3 = t2 * t;
      o.push_back((p1 * 2.0f + (p2 - p0) * t + (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * t2 + (p1 * 3.0f - p0 - p2 * 3.0f + p3) * t3) * 0.5f);
    }
  }
  o.push_back(p.back());
  return o;
}

// ------------------------------------------------------------------ Procedural HDRI Manhattan Sky Dome
constexpr int SKY_W = 1024, SKY_H = 512;
inline V3 sunsetDir() { return norm(v3(0.68f, 0.24f, 0.69f)); }

void writeSky(const char* path) {
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunsetDir();
  for (int y = 0; y < SKY_H; y++) {
    for (int x = 0; x < SKY_W; x++) {
      float th = (y + 0.5f) / SKY_H * PI;
      float ph = ((x + 0.5f) / SKY_W - 0.5f) * 2.0f * PI;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));
      V3 c;
      if (d.y > 0) {
        // Blue-hour / post-sunset Manhattan twilight sky: smooth broad radiance (zero pinhole fireflies through car glass!)
        V3 zenith  = v3(0.12f, 0.24f, 0.56f);
        V3 midSky  = v3(0.30f, 0.38f, 0.60f);
        V3 horizon = v3(0.85f, 0.56f, 0.38f);
        c = d.y < 0.25f ? lerp(horizon, midSky, powf(d.y / 0.25f, 0.7f))
                        : lerp(midSky, zenith, powf((d.y - 0.25f) / 0.75f, 0.65f));
        // Broad golden post-sunset horizon glow (smooth low-variance illumination)
        float sunDot = fmaxf(0.0f, dot(d, sd));
        c = c + v3(1.15f, 0.62f, 0.26f) * powf(sunDot, 3.0f) + v3(1.40f, 0.85f, 0.40f) * powf(sunDot, 12.0f);
        // Sculpted evening clouds catching sunset highlights
        float cl1 = sinf(ph * 3.0f + 0.7f) * sinf(d.y * 12.0f + ph * 1.4f) * 0.5f + 0.5f;
        float cl2 = sinf(ph * 7.0f - 1.1f) * cosf(d.y * 19.0f - ph * 2.1f) * 0.5f + 0.5f;
        float cloudMask = smooth(0.48f, 0.85f, cl1 * 0.65f + cl2 * 0.35f) * smooth(0.04f, 0.45f, d.y);
        V3 cloudCol = lerp(v3(0.45f, 0.46f, 0.58f), v3(1.15f, 0.76f, 0.50f), powf(sunDot, 1.5f));
        c = lerp(c, cloudCol, cloudMask * 0.65f);
        // Distant Manhattan skyscraper skyline silhouette near horizon (d.y < 0.09)
        int bCol = (int)floorf((ph + PI) * 14.0f);
        unsigned bh = hcell(bCol, 7, 3);
        float bHeight = 0.025f + 0.065f * h01(bh) * (0.4f + 0.6f * h01(bh ^ 0x45a1u));
        if (d.y < bHeight) {
          c = v3(0.03f, 0.035f, 0.055f);
          // Occasional tiny warm lit office windows in distant skyscrapers
          int wx = (int)floorf((ph + PI) * 210.0f);
          int wy = (int)floorf(d.y * 280.0f);
          unsigned wh = hcell(wx, wy, bCol);
          if (h01(wh) > 0.78f && (wx & 1) && (wy & 1)) {
            c = c + lerp(v3(0.7f, 0.55f, 0.30f), v3(0.55f, 0.68f, 0.80f), h01(wh ^ 99u)) * 0.55f;
          }
        }
      } else {
        // Urban ground reflection
        c = lerp(v3(0.10f, 0.09f, 0.09f), v3(0.025f, 0.028f, 0.035f), -d.y);
      }
      for (int k = 0; k < 3; k++) px[((size_t)y * SKY_W + x) * 3 + k] = (&c.x)[k];
    }
  }
  if (!ember::writeEXR(path, px.data(), SKY_W, SKY_H)) exit(1);
}

// ------------------------------------------------------------------ Procedural License Plate PNG
// Crisp NYC yellow/white taxi license plate ("7Y24" with "NEW YORK" header)
void writePlatePNG(const char* path) {
  const int W = 256, H = 128;
  std::vector<unsigned char> img(W * H * 3);
  auto put = [&](int x, int y, unsigned char r, unsigned char g, unsigned char b) {
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    int i = (y * W + x) * 3;
    img[i] = r; img[i + 1] = g; img[i + 2] = b;
  };
  auto fillRect = [&](int x0, int y0, int x1, int y1, unsigned char r, unsigned char g, unsigned char b) {
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) put(x, y, r, g, b);
  };
  // Plate background (classic NY warm gold/white taxi plate)
  fillRect(0, 0, W, H, 232, 186, 42);
  // Dark navy embossed border
  fillRect(4, 4, W - 4, 12, 22, 34, 72);
  fillRect(4, H - 12, W - 4, H - 4, 22, 34, 72);
  fillRect(4, 4, 12, H - 4, 22, 34, 72);
  fillRect(W - 12, 4, W - 4, H - 4, 22, 34, 72);
  // Top navy banner bar
  fillRect(14, 14, W - 14, 34, 22, 38, 84);
  // Subtle cream band for "NEW YORK" dots
  for (int i = 0; i < 8; i++) fillRect(64 + i * 16, 20, 74 + i * 16, 28, 240, 210, 90);
  // Bold navy registration characters: "7 Y 2 4"
  // '7'
  fillRect(28, 46, 70, 56, 18, 28, 62);
  for (int t = 0; t < 52; t++) fillRect(62 - t / 2, 54 + t, 72 - t / 2, 56 + t, 18, 28, 62);
  // 'Y'
  for (int t = 0; t < 26; t++) {
    fillRect(84 + t / 2, 46 + t, 94 + t / 2, 49 + t, 18, 28, 62);
    fillRect(118 - t / 2, 46 + t, 128 - t / 2, 49 + t, 18, 28, 62);
  }
  fillRect(101, 70, 111, 106, 18, 28, 62);
  // '2'
  fillRect(138, 46, 178, 56, 18, 28, 62);
  fillRect(168, 54, 178, 76, 18, 28, 62);
  fillRect(138, 71, 178, 81, 18, 28, 62);
  fillRect(138, 79, 148, 106, 18, 28, 62);
  fillRect(138, 96, 178, 106, 18, 28, 62);
  // '4'
  fillRect(190, 46, 200, 82, 18, 28, 62);
  fillRect(190, 74, 230, 84, 18, 28, 62);
  fillRect(216, 46, 226, 106, 18, 28, 62);
  if (!ember::writePNG(path, img.data(), W, H)) exit(1);
}

// ------------------------------------------------------------------ Shared Automotive Body Shape Functions
// Wheel arch centers & radii
constexpr float Z_FRONT_AXLE = -1.42f;
constexpr float Z_REAR_AXLE  =  1.38f;
constexpr float Y_AXLE       =  0.335f;
constexpr float R_WHEEL      =  0.335f;
constexpr float R_ARCH       =  0.390f;

// Sculpted automotive side width (barrel tumblehome curve + subtle nose/tail plan taper)
inline float bodyHalfW(float y, float z) {
  float yn = (y - 0.56f) / 0.34f;
  float barrel = 0.935f - 0.072f * yn * yn;
  float nose = smooth(-1.45f, -2.30f, z);
  float tail = smooth( 1.50f,  2.32f, z);
  return barrel - 0.055f * nose * nose - 0.048f * tail * tail;
}

// Beltline / shoulder height along Z (slight wedge rake: gently higher at trunk, lower at nose)
inline float sideTopY(float z) {
  if (z < -0.88f) {
    float t = (z - (-2.30f)) / (-0.88f - (-2.30f)); // 0 at nose, 1 at windshield cowl
    return flerp(0.710f, 0.805f, powf(clampf(t, 0.0f, 1.0f), 0.75f));
  }
  if (z <= 1.48f) {
    float t = (z - (-0.88f)) / (1.48f - (-0.88f));
    return flerp(0.805f, 0.825f, t);
  }
  float t = (z - 1.48f) / (2.32f - 1.48f);
  return flerp(0.825f, 0.775f, clampf(t, 0.0f, 1.0f));
}

// Lower body edge along Z with genuine semicircular wheel-arch cutouts!
inline float sideBottomY(float z) {
  float base = 0.225f;
  if (z < -1.81f) base = flerp(0.285f, 0.235f, (z - (-2.30f)) / (-1.81f - (-2.30f)));
  if (z >  1.77f) base = flerp(0.235f, 0.295f, (z - 1.77f) / (2.32f - 1.77f));
  float df = fabsf(z - Z_FRONT_AXLE);
  if (df < R_ARCH) {
    float ay = Y_AXLE + sqrtf(fmaxf(0.0f, R_ARCH * R_ARCH - df * df));
    if (ay > base) base = ay;
  }
  float dr = fabsf(z - Z_REAR_AXLE);
  if (dr < R_ARCH) {
    float ay = Y_AXLE + sqrtf(fmaxf(0.0f, R_ARCH * R_ARCH - dr * dr));
    if (ay > base) base = ay;
  }
  return base;
}

// Add a detailed automotive wheel with OUTWARD-facing steel rim, chrome trim ring, and chrome "dog dish" hubcap!
void addWheel(Mesh& m, V3 center, float steerAngle, bool isRight,
              int matTire, int matRim, int matChrome, int matBlack) {
  // CRITICAL ORIENTATION:
  // revolve() sweeps around local +Y.
  // Mrz(-PI/2) maps local +Y -> world +X (OUTWARD on right/passenger side).
  // Mrz(+PI/2) maps local +Y -> world -X (OUTWARD on left/driver side).
  M34 Xw = Mt(center) * Mry(steerAngle) * Mrz(isRight ? -1.5707963f : 1.5707963f);

  // 1. Sculpted radial rubber tire (outer radius 0.335m, width 0.224m)
  std::vector<float> rTire = {0.195f, 0.230f, 0.285f, 0.322f, 0.335f, 0.335f, 0.322f, 0.285f, 0.230f, 0.195f};
  std::vector<float> yTire = {-0.110f, -0.114f, -0.112f, -0.098f, -0.072f, 0.072f, 0.098f, 0.112f, 0.114f, 0.110f};
  revolve(m, Xw, 36, rTire, yTire, matTire);

  // 2. Deep-dish dark steel police/taxi wheel rim (outer face on +Y)
  std::vector<float> rRim = {0.060f, 0.135f, 0.168f, 0.192f, 0.200f, 0.195f};
  std::vector<float> yRim = {0.032f, 0.025f, 0.052f, 0.088f, 0.096f, 0.096f};
  revolve(m, Xw, 28, rRim, yRim, matRim);

  // Inner barrel
  cyl(m, Xw, 0.195f, -0.095f, 0.085f, matRim, 24, false);

  // 3. Chrome outer rim beauty ring (catches bright street & sky reflections!)
  std::vector<float> rRing = {0.172f, 0.193f, 0.202f, 0.195f};
  std::vector<float> yRing = {0.064f, 0.092f, 0.100f, 0.100f};
  revolve(m, Xw, 28, rRing, yRing, matChrome);

  // 4. Polished Chrome "Dog Dish" Center Hubcap (classic NYC Crown Vic / Checker cap on +Y!)
  std::vector<float> rCap = {0.108f, 0.104f, 0.088f, 0.054f, 0.000f};
  std::vector<float> yCap = {0.044f, 0.068f, 0.092f, 0.105f, 0.109f};
  revolve(m, Xw, 28, rCap, yCap, matChrome);

  // 5. 5 Chrome lug nuts + 10 cooling vent accents around steel dish
  for (int i = 0; i < 5; i++) {
    float a = i * 6.2831853f / 5.0f;
    M34 Xlug = Xw * Mt(v3(0.068f * cosf(a), 0.082f, 0.068f * sinf(a)));
    cyl(m, Xlug, 0.008f, -0.010f, 0.010f, matChrome, 8, true);
  }
  for (int i = 0; i < 10; i++) {
    float a = i * 6.2831853f / 10.0f;
    M34 Xslot = Xw * Mt(v3(0.142f * cosf(a), 0.042f, 0.142f * sinf(a)));
    cyl(m, Xslot, 0.013f, -0.006f, 0.006f, matBlack, 8, true);
  }

  // 6. Disc brake rotor & caliper tucked behind wheel center
  cyl(m, Xw, 0.155f, -0.025f, -0.005f, matRim, 20, true);
  box(m, Xw, v3(0.0f, -0.015f, 0.120f), v3(0.026f, 0.024f, 0.036f), matBlack);
}

// Heavy-duty chrome bumper with wraparound corners, rubber rub strip, dual push guards, and textured plate
void addBumper(Mesh& m, float zPos, bool isFront,
               int matChrome, int matRubber, int matPlate, int matBlack) {
  float s = isFront ? -1.0f : 1.0f;
  M34 Xb = Mt(v3(0, 0.375f, zPos));

  // Main chrome bumper beam
  roundBox(m, Xb, v3(0, 0, 0), v3(0.84f, 0.062f, 0.048f), 0.022f, matChrome, 4);

  // Wraparound bumper corners following fender contour
  for (float side : {-1.0f, 1.0f}) {
    roundBox(m, Xb * Mt(v3(side * 0.855f, 0.0f, -0.095f * s)) * Mry(side * -0.42f * s),
             v3(0, 0, 0), v3(0.105f, 0.060f, 0.042f), 0.018f, matChrome, 3);
    // Rubber bumper corner endcap
    roundBox(m, Xb * Mt(v3(side * 0.90f, 0.0f, -0.155f * s)),
             v3(0, 0, 0), v3(0.022f, 0.056f, 0.070f), 0.014f, matRubber, 3);
  }

  // Continuous black rubber impact rub strip across bumper face
  roundBox(m, Xb * Mt(v3(0, 0.0f, 0.048f * s)), v3(0, 0, 0), v3(0.82f, 0.020f, 0.014f), 0.008f, matRubber, 2);

  // Iconic NYC taxi vertical rubber-faced push bumper guards
  for (float xG : {-0.29f, 0.29f}) {
    roundBox(m, Xb * Mt(v3(xG, 0.045f, 0.056f * s)), v3(0, 0, 0), v3(0.032f, 0.115f, 0.024f), 0.010f, matRubber, 2);
  }
  if (isFront) {
    // Horizontal steel push bar connecting the front guards (aligned along X using Mrz(-PI/2))
    cyl(m, Xb * Mt(v3(0, 0.115f, 0.062f * s)) * Mrz(-1.5707963f), 0.013f, -0.29f, 0.29f, matRubber, 12, true);
  }

  // Textured NYC license plate mounted cleanly proud of bumper rub strip
  float zp = zPos + 0.072f * s;
  box(m, Mt(v3(0, 0.365f, zp - 0.005f * s)), v3(0, 0, 0), v3(0.156f, 0.078f, 0.004f), matBlack);
  if (isFront) {
    quad(m, v3( 0.150f, 0.292f, zp), v3(-0.150f, 0.292f, zp),
            v3(-0.150f, 0.438f, zp), v3( 0.150f, 0.438f, zp), matPlate);
  } else {
    quad(m, v3(-0.150f, 0.292f, zp), v3( 0.150f, 0.292f, zp),
            v3( 0.150f, 0.438f, zp), v3(-0.150f, 0.438f, zp), matPlate);
  }
}

// Helper for a hollow rectangular bezel frame (4 bars so the inside stays genuinely recessed!)
void addHollowFrame(Mesh& m, V3 c, float hw, float hh, float depth, float barT, int mat) {
  // Top & bottom bars
  roundBox(m, Mt(c + v3(0,  hh, 0)), v3(0, 0, 0), v3(hw + barT, barT, depth), barT * 0.45f, mat, 2);
  roundBox(m, Mt(c + v3(0, -hh, 0)), v3(0, 0, 0), v3(hw + barT, barT, depth), barT * 0.45f, mat, 2);
  // Left & right bars
  roundBox(m, Mt(c + v3(-hw, 0, 0)), v3(0, 0, 0), v3(barT, hh + barT, depth), barT * 0.45f, mat, 2);
  roundBox(m, Mt(c + v3( hw, 0, 0)), v3(0, 0, 0), v3(barT, hh + barT, depth), barT * 0.45f, mat, 2);
}

// Classic NYC cast-iron street lamp post
void addStreetLamp(Mesh& m, V3 basePos, float yaw, int matIron, int matGlow) {
  M34 X = Mt(basePos) * Mry(yaw);
  // Ornamental octagonal cast-iron plinth
  revolve(m, X, 12, {0.20f, 0.18f, 0.14f, 0.11f, 0.085f}, {0.00f, 0.22f, 0.42f, 0.65f, 0.80f}, matIron);
  // Tapered fluted pole rising to 3.85m
  revolve(m, X, 16, {0.082f, 0.068f, 0.056f, 0.090f, 0.055f}, {0.80f, 2.20f, 3.65f, 3.72f, 3.80f}, matIron);
  // Curved swan-neck arm arching out toward +x (over the roadway)
  std::vector<V3> armPts;
  std::vector<V3> localArm = {
    v3(0.00f, 3.76f, 0), v3(0.22f, 4.10f, 0), v3(0.65f, 4.22f, 0), v3(0.95f, 4.02f, 0)
  };
  for (V3 q : curve(localArm, 5)) armPts.push_back(xfP(X, q));
  std::vector<float> rArm(armPts.size(), 0.028f);
  tube(m, armPts, rArm, 10, matIron, true);
  // Pendant bell hood and glowing glass luminaire
  M34 Xh = X * Mt(v3(0.95f, 3.92f, 0));
  revolve(m, Xh, 18, {0.16f, 0.14f, 0.08f, 0.03f}, {0.00f, 0.04f, 0.09f, 0.14f}, matIron);
  revolve(m, Xh, 18, {0.11f, 0.12f, 0.09f, 0.00f}, {0.00f, -0.07f, -0.17f, -0.23f}, matGlow);
}

} // namespace

// ------------------------------------------------------------------ Device Shaders
struct TaxiDevice {
  // Vector glyph helper for crisp backlit "TAXI" letters on the roof topper (x in [-1, 1], y in [-1, 1])
  static __device__ __forceinline__ float segDist(float px, float py, float ax, float ay, float bx, float by) {
    float dx = bx - ax, dy = by - ay;
    float t = clampf(((px - ax) * dx + (py - ay) * dy) / fmaxf(dx * dx + dy * dy, 1e-6f), 0.0f, 1.0f);
    float rx = px - (ax + t * dx), ry = py - (ay + t * dy);
    return sqrtf(rx * rx + ry * ry);
  }

  static __device__ __forceinline__ float taxiTextMask(float x, float y) {
    // Crisp bold "TAXI" letters centered cleanly with generous margin inside x in [-0.74, 0.74], y in [-0.38, 0.38]
    float d = 10.0f;
    // 'T' around x = -0.54
    d = fminf(d, segDist(x, y, -0.74f,  0.34f, -0.36f,  0.34f));
    d = fminf(d, segDist(x, y, -0.55f,  0.34f, -0.55f, -0.38f));
    // 'A' around x = -0.18
    d = fminf(d, segDist(x, y, -0.32f, -0.38f, -0.18f,  0.38f));
    d = fminf(d, segDist(x, y, -0.04f, -0.38f, -0.18f,  0.38f));
    d = fminf(d, segDist(x, y, -0.26f, -0.08f, -0.10f, -0.08f));
    // 'X' around x = +0.18
    d = fminf(d, segDist(x, y,  0.05f,  0.38f,  0.31f, -0.38f));
    d = fminf(d, segDist(x, y,  0.31f,  0.38f,  0.05f, -0.38f));
    // 'I' around x = +0.52
    d = fminf(d, segDist(x, y,  0.44f,  0.38f,  0.60f,  0.38f));
    d = fminf(d, segDist(x, y,  0.52f,  0.38f,  0.52f, -0.38f));
    d = fminf(d, segDist(x, y,  0.44f, -0.38f,  0.60f, -0.38f));
    return smooth(0.082f, 0.052f, d);
  }

  static __device__ __forceinline__ void pattern(int id, const Mat& M, int, Surf& s, bool, const M34&, float) {
    V3 p = s.po;
    if (id == P_TAXI_BODY) {
      // Authentic NYC Medallion Yellow automotive clearcoat paint + flush checkerboard livery + panel shut lines
      V3 yellow = v3(0.92f, 0.65f, 0.035f);
      float micro = fbm(p * 180.0f, 2);
      V3 col = yellow * (0.985f + 0.03f * micro);
      float rough = 0.065f + 0.015f * micro;

      // Flush black-and-white NYC checkerboard stripe along sculpted side flanks (y in [0.655, 0.725])
      if (fabsf(s.no.x) > 0.55f && p.y > 0.648f && p.y < 0.732f && p.z > -2.18f && p.z < 2.20f) {
        if (p.y < 0.655f || p.y > 0.725f) {
          // Crisp thin black border pinstripes
          col = v3(0.025f, 0.025f, 0.028f);
          rough = 0.14f;
        } else {
          int cz = (int)floorf((p.z + 4.0f) / 0.038f);
          int cy = (int)floorf((p.y - 0.655f) / 0.035f);
          bool isBlack = ((cz + cy) & 1) != 0;
          col = isBlack ? v3(0.022f, 0.022f, 0.025f) : v3(0.86f, 0.85f, 0.82f);
          rough = 0.11f;
        }
      }

      // Crisp recessed automotive panel shut lines (front door, B-pillar split, rear door, hood & trunk seams)
      float seam = 0.0f;
      if (fabsf(s.no.x) > 0.50f && p.y > 0.25f && p.y < 0.81f) {
        seam = fmaxf(seam, smooth(0.0055f, 0.0020f, fabsf(p.z + 0.90f)));
        seam = fmaxf(seam, smooth(0.0055f, 0.0020f, fabsf(p.z - 0.12f)));
        seam = fmaxf(seam, smooth(0.0055f, 0.0020f, fabsf(p.z - 1.00f)));
      }
      // Subtle lower rocker grime/road-spray darkening near street
      float grime = smooth(0.32f, 0.22f, p.y) * (0.4f + 0.6f * fbm(p * 18.0f, 2));
      col = col * (1.0f - 0.82f * seam) * (1.0f - 0.28f * grime);
      rough = flerp(rough, 0.42f, grime * 0.6f);
      s.alb = col;
      s.rough = rough;
    } else if (id == P_TAXI_SIGN) {
      // Backlit translucent amber-white NYC roof topper with sharp dark "TAXI" lettering on front & back faces
      // Center of sign is at (0, 1.495, 0.06), width +-0.27m, height +-0.062m
      bool isFrontOrBack = fabsf(s.no.z) > 0.55f;
      float lx = p.x / 0.24f;
      float ly = (p.y - 1.495f) / 0.054f;
      if (isFrontOrBack && fabsf(lx) < 1.0f && fabsf(ly) < 1.0f) {
        // Flip x on front face (-z) so "TAXI" reads left-to-right when viewed from the front!
        float tx = s.no.z < 0.0f ? -lx : lx;
        float ink = taxiTextMask(tx, ly);
        // Subtle dark side frame only so top/bottom of "TAXI" stay razor-sharp
        float border = smooth(0.90f, 0.98f, fabsf(lx));
        float mask = fmaxf(ink, border * 0.85f);
        // Warm glowing amber-white translucent acrylic background vs opaque black lettering
        s.alb = lerp(v3(0.95f, 0.78f, 0.26f), v3(0.015f, 0.015f, 0.018f), mask);
        s.em  = lerp(v3(3.6f, 2.7f, 0.95f), v3(0.0f), mask);
        s.rough = 0.14f;
      } else {
        // Side/top amber casing glow
        s.alb = v3(0.85f, 0.55f, 0.08f);
        s.em  = v3(1.1f, 0.68f, 0.14f);
        s.rough = 0.18f;
      }
    } else if (id == P_TIRE) {
      // Radial rubber tire: dark vulcanized charcoal with subtle sidewall rib & tread texture
      float agg = fbm(p * 95.0f, 2);
      float tread = sinf(p.z * 110.0f) * sinf(p.y * 110.0f);
      s.alb = v3(0.026f, 0.026f, 0.030f) * (0.88f + 0.24f * agg);
      s.rough = 0.58f + 0.15f * agg;
      s.n = norm(s.n + v3(0.0f, tread * 0.03f, (agg - 0.5f) * 0.06f));
    } else if (id == P_ASPHALT) {
      // Damp Manhattan city asphalt: fine tarmac aggregate micro-bump + glossy rain-dampened puddle patches
      float fine = fbm(p * 38.0f, 3);
      float med  = fbm(p * 2.4f, 3);
      float damp = smooth(0.38f, 0.68f, med); // wet reflective sheen patches
      V3 dryTar = lerp(v3(0.048f, 0.049f, 0.054f), v3(0.072f, 0.073f, 0.078f), fine);
      V3 wetTar = dryTar * 0.58f; // wet asphalt is darker & much glossier
      s.alb = lerp(dryTar, wetTar, damp);
      s.rough = flerp(0.46f, 0.075f, damp) + (fine - 0.5f) * 0.06f;
      // Fine stone aggregate micro-bump (stronger on dry tarmac, smoother on wet puddles)
      float bump = (1.0f - 0.72f * damp) * 0.08f;
      float nx = (fbm(p * 42.0f + v3(3.1f, 0, 1.7f), 2) - 0.5f) * bump;
      float nz = (fbm(p * 42.0f + v3(8.3f, 0, 5.2f), 2) - 0.5f) * bump;
      s.n = norm(s.n + v3(nx, 0.0f, nz));
    } else if (id == P_CONCRETE) {
      // Manhattan sidewalk concrete slabs with expansion joints & subtle weathering
      float n1 = fbm(p * 8.0f, 3);
      float n2 = fbm(p * 45.0f, 2);
      float jz = fabsf(fract(p.z / 1.55f) - 0.5f);
      float jx = fabsf(fract(p.x / 1.55f) - 0.5f);
      float seam = fmaxf(smooth(0.010f, 0.003f, jz), smooth(0.010f, 0.003f, jx));
      V3 col = lerp(v3(0.24f, 0.235f, 0.225f), v3(0.36f, 0.35f, 0.335f), n1 * 0.65f + n2 * 0.35f);
      s.alb = col * (1.0f - 0.55f * seam);
      s.rough = 0.65f + 0.18f * n2;
    } else if (id == P_AWNING) {
      // Classic NYC striped storefront fabric awning (forest green & cream stripes)
      float st = fract(p.z / 0.26f);
      float stripe = smooth(0.48f, 0.52f, st);
      float weave = fbm(p * 120.0f, 2);
      V3 green = v3(0.04f, 0.17f, 0.08f);
      V3 cream = v3(0.76f, 0.72f, 0.62f);
      s.alb = lerp(green, cream, stripe) * (0.92f + 0.16f * weave);
      s.rough = 0.78f;
    }
  }
};

struct TaxiScene : TaxiDevice {
  static constexpr float fps = 24, duration = 1;

  void options(ember::Cli& cli) {
    cli.args.maxDepth = 6; // clearcoat, tinted glass, chrome, and wet street reflections
  }

  void build(Model& m) {
    // ------------------------------------------------------------------ Procedural Assets
    std::filesystem::create_directories("out");
    writeSky("out/taxi_sky.exr");
    writePlatePNG("out/taxi_plate.png");
    // Manhattan golden/blue-hour HDRI sky dome
    m.envMap("out/taxi_sky.exr", 0.92f, 2.35f);

    // ------------------------------------------------------------------ Materials
    int matBody       = m.add("taxi_body", M_PLASTIC, v3(0.92f, 0.65f, 0.035f), 0.07f, P_TAXI_BODY);
    int matChrome     = m.add("chrome", M_METAL, v3(0.94f, 0.95f, 0.97f), 0.04f);
    int matBlackTrim  = m.add("black_trim", M_PLASTIC, v3(0.028f, 0.028f, 0.032f), 0.36f);
    int matRubber     = m.add("rubber_guard", M_PLASTIC, v3(0.022f, 0.022f, 0.025f), 0.58f);
    int matSteelWheel = m.add("steel_wheel", M_PLASTIC, v3(0.07f, 0.072f, 0.078f), 0.28f);
    int matTire       = m.add("tire", M_PLASTIC, v3(0.028f, 0.028f, 0.032f), 0.60f, P_TIRE);
    int matGlass      = m.add("car_glass", M_THIN, v3(0), 0.0f, P_NONE, v3(0.84f, 0.89f, 0.91f));
    int matPartition  = m.add("partition_glass", M_THIN, v3(0), 0.0f, P_NONE, v3(0.94f, 0.96f, 0.97f));
    int matHeadLens   = m.add("headlight_lens", M_THIN, v3(0), 0.0f, P_NONE, v3(0.94f, 0.95f, 0.97f));
    int matReflector  = m.add("reflector", M_METAL, v3(0.97f, 0.97f, 0.98f), 0.02f);
    int matBulb       = m.add("headlight_bulb", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(12.0f, 10.5f, 8.0f));
    int matAmber      = m.add("amber_lens", M_PLASTIC, v3(0.92f, 0.42f, 0.02f), 0.08f);
    int matTailRed    = m.add("tail_red", M_PLASTIC, v3(0.75f, 0.03f, 0.02f), 0.08f);
    int matReverse    = m.add("reverse_lens", M_PLASTIC, v3(0.84f, 0.84f, 0.86f), 0.12f);
    int matTaxiSign   = m.add("taxi_sign", M_PLASTIC, v3(0.92f, 0.72f, 0.18f), 0.14f, P_TAXI_SIGN);
    int matPlate      = m.image("license_plate", "out/taxi_plate.png", M_PLASTIC, 0.22f, 0.85f);
    int matInterior   = m.add("interior", M_PLASTIC, v3(0.085f, 0.085f, 0.095f), 0.52f);
    int matMeter      = m.add("taximeter", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(6.5f, 0.25f, 0.10f));

    // Streetscape materials
    int matAsphalt    = m.add("asphalt", M_PLASTIC, v3(0.05f, 0.05f, 0.055f), 0.22f, P_ASPHALT);
    int matLineWhite  = m.add("line_white", M_PLASTIC, v3(0.78f, 0.77f, 0.74f), 0.40f);
    int matLineYellow = m.add("line_yellow", M_PLASTIC, v3(0.78f, 0.58f, 0.08f), 0.40f);
    int matCurb       = m.add("curb", M_DIFFUSE, v3(0.32f, 0.31f, 0.30f), 0.75f);
    int matSidewalk   = m.add("sidewalk", M_PLASTIC, v3(0.32f, 0.31f, 0.30f), 0.65f, P_CONCRETE);
    int matBrick      = m.add("brick", M_DIFFUSE, v3(0.46f, 0.19f, 0.14f), 0.85f, P_BRICK);
    int matBrownstone = m.add("brownstone", M_DIFFUSE, v3(0.32f, 0.25f, 0.21f), 0.78f);
    int matStoreTrim  = m.add("store_trim", M_PLASTIC, v3(0.035f, 0.095f, 0.055f), 0.28f);
    int matStoreGlass = m.add("store_glass", M_PLASTIC, v3(0.14f, 0.16f, 0.18f), 0.05f);
    int matStoreWarm  = m.add("store_interior", M_PLASTIC, v3(0.28f, 0.21f, 0.15f), 0.06f, P_NONE, v3(0), v3(0.48f, 0.33f, 0.16f));
    int matStoreDim   = m.add("apt_window", M_PLASTIC, v3(0.10f, 0.10f, 0.11f), 0.06f, P_NONE, v3(0), v3(0.26f, 0.19f, 0.10f));
    int matStoreDark  = m.add("apt_dark", M_PLASTIC, v3(0.03f, 0.035f, 0.045f), 0.06f);
    int matAwning     = m.add("awning", M_DIFFUSE, v3(0.08f, 0.22f, 0.10f), 0.8f, P_AWNING);
    int matGreenIron  = m.add("green_iron", M_PLASTIC, v3(0.04f, 0.10f, 0.065f), 0.30f);
    int matLampGlow   = m.add("lamp_glow", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(18.0f, 13.5f, 7.5f));
    int matHydrant    = m.add("hydrant", M_PLASTIC, v3(0.84f, 0.60f, 0.05f), 0.25f);

    // ------------------------------------------------------------------ 1. Manhattan Avenue & Sidewalk
    // Large wet asphalt street extending far into the distance so there is no empty void edge
    box(m.stat, Mid(), v3(3.0f, -0.05f, 4.0f), v3(11.0f, 0.05f, 34.0f), matAsphalt);

    // Double yellow center avenue lines (far right of car) & white lane dashes
    for (float dx : {4.20f, 4.38f}) {
      box(m.stat, Mid(), v3(dx, 0.001f, 4.0f), v3(0.055f, 0.001f, 32.0f), matLineYellow);
    }
    for (float zDash = -14.0f; zDash <= 26.0f; zDash += 3.2f) {
      box(m.stat, Mid(), v3(1.85f, 0.001f, zDash), v3(0.075f, 0.001f, 0.95f), matLineWhite);
    }
    // White pedestrian crosswalk zebra stripes further up the avenue
    for (float xWalk = -1.6f; xWalk <= 7.0f; xWalk += 0.95f) {
      box(m.stat, Mid(), v3(xWalk, 0.001f, 8.2f), v3(0.26f, 0.001f, 1.30f), matLineWhite);
    }
    // Cast-iron manhole cover set flush in the avenue
    cyl(m.stat, Mt(v3(1.15f, 0.002f, -2.10f)), 0.36f, -0.002f, 0.002f, matSteelWheel, 28, true);

    // Granite curb & concrete sidewalk on driver's side (x = -2.15 .. -4.60m)
    box(m.stat, Mid(), v3(-2.15f, 0.065f, 4.0f), v3(0.11f, 0.065f, 34.0f), matCurb);
    box(m.stat, Mid(), v3(-3.45f, 0.065f, 4.0f), v3(1.20f, 0.065f, 34.0f), matSidewalk);

    // ------------------------------------------------------------------ 2. Multi-Story NYC Brick & Brownstone Facade
    // Main brick facade wall set back at x = -5.05 +/- 0.20 (front face at -4.85) so storefronts recess cleanly in front!
    box(m.stat, Mid(), v3(-5.05f, 4.60f, 3.0f), v3(0.20f, 4.50f, 20.0f), matBrick);
    // Upper brick facade flush above storefronts (y = 3.1 .. 9.0, front face at -4.64)
    box(m.stat, Mid(), v3(-4.84f, 6.05f, 3.0f), v3(0.20f, 2.95f, 20.0f), matBrick);
    // Stone ground-floor base cornice & upper story molding belt courses
    box(m.stat, Mid(), v3(-4.60f, 3.15f, 3.0f), v3(0.14f, 0.14f, 20.0f), matBrownstone);
    box(m.stat, Mid(), v3(-4.60f, 6.20f, 3.0f), v3(0.14f, 0.12f, 20.0f), matBrownstone);

    // Ground-floor storefronts along the avenue (dark green wood frames, recessed warm windows, striped awnings!)
    for (int bay = -2; bay <= 3; bay++) {
      float zc = bay * 4.4f - 0.5f;
      // Dark green wooden pilasters & kickplate
      box(m.stat, Mid(), v3(-4.64f, 0.35f, zc), v3(0.16f, 0.25f, 1.95f), matStoreTrim);
      box(m.stat, Mid(), v3(-4.64f, 1.65f, zc - 1.95f), v3(0.18f, 1.55f, 0.20f), matStoreTrim);
      box(m.stat, Mid(), v3(-4.64f, 1.65f, zc + 1.95f), v3(0.18f, 1.55f, 0.20f), matStoreTrim);
      box(m.stat, Mid(), v3(-4.64f, 2.88f, zc), v3(0.18f, 0.22f, 2.05f), matStoreTrim);
      // Recessed warm glossy storefront window (single-layer glossy window avoids multi-pane Russian roulette noise)
      box(m.stat, Mid(), v3(-4.72f, 1.65f, zc), v3(0.02f, 1.15f, 1.78f), (bay & 1) ? matStoreDim : matStoreWarm);
      // Interior display shelf / counter molding & wooden transom bar
      box(m.stat, Mid(), v3(-4.66f, 0.92f, zc), v3(0.06f, 0.36f, 1.68f), matBrownstone);
      box(m.stat, Mid(), v3(-4.56f, 2.22f, zc), v3(0.03f, 0.035f, 1.78f), matStoreTrim);
      // Vertical wooden mullion dividing display window
      box(m.stat, Mid(), v3(-4.56f, 1.65f, zc), v3(0.04f, 1.15f, 0.04f), matStoreTrim);
      // Slanted striped canvas awning overhanging sidewalk
      quad(m.stat,
           v3(-4.55f, 2.85f, zc - 1.88f), v3(-4.55f, 2.85f, zc + 1.88f),
           v3(-3.55f, 2.38f, zc + 1.88f), v3(-3.55f, 2.38f, zc - 1.88f), matAwning);
      // Awning front valance flap
      quad(m.stat,
           v3(-3.55f, 2.38f, zc - 1.88f), v3(-3.55f, 2.38f, zc + 1.88f),
           v3(-3.55f, 2.20f, zc + 1.88f), v3(-3.55f, 2.20f, zc - 1.88f), matAwning);
    }

    // Upper-story apartment windows with brownstone sills & lintels
    for (int col = -4; col <= 6; col++) {
      float zw = col * 2.2f + 0.3f;
      for (int fl = 0; fl < 2; fl++) {
        float yw = 4.35f + fl * 2.65f;
        box(m.stat, Mid(), v3(-4.60f, yw - 0.80f, zw), v3(0.10f, 0.07f, 0.58f), matBrownstone); // sill
        box(m.stat, Mid(), v3(-4.60f, yw + 0.82f, zw), v3(0.10f, 0.11f, 0.62f), matBrownstone); // lintel
        int winMat = ((col + fl * 3) % 3 == 0) ? matStoreDim : matStoreDark;
        box(m.stat, Mid(), v3(-4.63f, yw, zw), v3(0.02f, 0.72f, 0.48f), winMat);
      }
    }

    // Distant cross-street brick building block down the avenue (z = +24m) so the avenue has realistic urban depth!
    box(m.stat, Mid(), v3(-4.5f, 7.0f, 24.5f), v3(6.0f, 7.0f, 1.0f), matBrick);
    box(m.stat, Mid(), v3( 8.5f, 8.5f, 26.0f), v3(5.5f, 8.5f, 1.0f), matBrownstone);

    // Opposite-side Manhattan brick buildings behind the camera (x = +11.5m) so the taxi's side windows,
    // yellow clearcoat doors, and chrome hubcaps reflect an authentic two-sided NYC avenue instead of bright glare!
    box(m.stat, Mid(), v3(12.2f, 5.5f, 2.0f), v3(0.5f, 5.5f, 22.0f), matBrick);
    for (int col = -5; col <= 6; col++) {
      float zw = col * 3.0f;
      box(m.stat, Mid(), v3(11.65f, 2.2f, zw), v3(0.05f, 1.1f, 0.9f), (col & 1) ? matStoreDim : matStoreDark);
      box(m.stat, Mid(), v3(11.65f, 5.2f, zw), v3(0.05f, 0.8f, 0.6f), ((col + 1) % 3 == 0) ? matStoreDim : matStoreDark);
    }

    // Classic NYC Cast-Iron Street Lamps on the sidewalk
    addStreetLamp(m.stat, v3(-2.45f, 0.13f,  2.40f), 0.0f, matGreenIron, matLampGlow);
    addStreetLamp(m.stat, v3(-2.45f, 0.13f, 11.80f), 0.0f, matGreenIron, matLampGlow);

    // Classic NYC Fire Hydrant on sidewalk
    {
      const V3 hp = v3(-2.48f, 0.13f, -1.75f);
      revolve(m.stat, Mt(hp), 16,
              {0.14f, 0.13f, 0.105f, 0.115f, 0.11f, 0.068f, 0.00f},
              {0.00f, 0.09f, 0.12f,  0.46f,  0.54f, 0.61f,  0.65f}, matHydrant);
      // Side hose nozzle caps (oriented along Z with Mrx(PI/2))
      cyl(m.stat, Mt(hp + v3(0, 0.36f, 0)) * Mrx(1.5707963f), 0.040f, -0.14f, 0.14f, matChrome, 12, true);
      // Front pumper nozzle cap (oriented along X with Mrz(-PI/2))
      cyl(m.stat, Mt(hp + v3(0.06f, 0.34f, 0)) * Mrz(-1.5707963f), 0.052f, 0.0f, 0.09f, matChrome, 12, true);
      cyl(m.stat, Mt(hp + v3(0, 0.65f, 0)), 0.024f, 0.0f, 0.045f, matChrome, 5, true);
    }

    // ------------------------------------------------------------------ 3. Taxi Undercarriage & Inner Wheel Wells
    // Dark chassis floorpan & underbody
    box(m.stat, Mid(), v3(0, 0.24f, 0.0f), v3(0.70f, 0.045f, 2.08f), matBlackTrim);
    // Recessed dark inner wheel-well housings (strictly INSIDE |x| <= 0.78m so they never poke through the fenders!)
    for (float zAx : {Z_FRONT_AXLE, Z_REAR_AXLE}) {
      for (float side : {-1.0f, 1.0f}) {
        // Semicircular wheel-well drum oriented along X via Mrz(-PI/2)
        cyl(m.stat, Mt(v3(side * 0.64f, Y_AXLE, zAx)) * Mrz(-1.5707963f),
            R_ARCH - 0.006f, -0.15f, 0.15f, matBlackTrim, 20, true);
      }
    }
    // Dual chrome exhaust tips oriented properly along Z (Mrx(PI/2)!) peeking below rear bumper
    for (float xEx : {-0.46f, 0.46f}) {
      cyl(m.stat, Mt(v3(xEx, 0.23f, 2.18f)) * Mrx(1.5707963f), 0.028f, -0.16f, 0.18f, matChrome, 16, true);
      cyl(m.stat, Mt(v3(xEx, 0.23f, 2.31f)) * Mrx(1.5707963f), 0.023f,  0.00f, 0.055f, matBlackTrim, 16, true);
    }

    // ------------------------------------------------------------------ 4. Four Properly-Oriented Wheels
    const float frontSteer = 0.16f; // steered right (+9 deg) toward the camera for dynamic hero presentation
    addWheel(m.stat, v3(-0.80f, Y_AXLE, Z_FRONT_AXLE), frontSteer, false, matTire, matSteelWheel, matChrome, matBlackTrim);
    addWheel(m.stat, v3( 0.80f, Y_AXLE, Z_FRONT_AXLE), frontSteer, true,  matTire, matSteelWheel, matChrome, matBlackTrim);
    addWheel(m.stat, v3(-0.80f, Y_AXLE, Z_REAR_AXLE),  0.0f,       false, matTire, matSteelWheel, matChrome, matBlackTrim);
    addWheel(m.stat, v3( 0.80f, Y_AXLE, Z_REAR_AXLE),  0.0f,       true,  matTire, matSteelWheel, matChrome, matBlackTrim);

    // ------------------------------------------------------------------ 5. Sculpted Automotive Lower Body with Real Wheel Arches
    // 5 continuous Z-segments per side so grid edges align cleanly with the semicircular wheel arch cutouts
    const float zSegs[6] = {-2.30f, Z_FRONT_AXLE - R_ARCH, Z_FRONT_AXLE + R_ARCH,
                             Z_REAR_AXLE - R_ARCH,  Z_REAR_AXLE + R_ARCH,  2.32f};
    const int zDivs[5] = {6, 20, 12, 20, 6};

    for (float side : {-1.0f, 1.0f}) {
      for (int seg = 0; seg < 5; seg++) {
        float z0 = zSegs[seg], z1 = zSegs[seg + 1];
        auto Pside = [=](float u, float v) {
          float z = flerp(z0, z1, u);
          float y = flerp(sideBottomY(z), sideTopY(z), v);
          float x = side * bodyHalfW(y, z);
          return v3(x, y, z);
        };
        param(m.stat, Mid(), zDivs[seg], 10, matBody, Pside, facesIn(Pside, 0.5f, 0.5f, v3(side, 0, 0)));
      }

      // Flared fender wheel-arch lip moldings cleanly rimming the semicircular wheel cutouts
      for (float zAx : {Z_FRONT_AXLE, Z_REAR_AXLE}) {
        std::vector<V3> archPts;
        for (int k = 0; k <= 18; k++) {
          float a = -0.10f + (PI + 0.20f) * (k / 18.0f);
          float z = zAx - (R_ARCH + 0.008f) * cosf(a);
          float y = fmaxf(0.24f, Y_AXLE + (R_ARCH + 0.008f) * sinf(a));
          archPts.push_back(v3(side * (bodyHalfW(y, z) + 0.006f), y, z));
        }
        std::vector<float> archRad(archPts.size(), 0.014f);
        tube(m.stat, archPts, archRad, 8, matBody, true);
      }

      // Contoured black rubber protective door rub strip with chrome center accent along mid-doors
      {
        std::vector<V3> rubPts;
        for (int k = 0; k <= 10; k++) {
          float z = flerp(-0.98f, 0.96f, k / 10.0f);
          rubPts.push_back(v3(side * (bodyHalfW(0.47f, z) + 0.008f), 0.47f, z));
        }
        std::vector<float> rubRad(rubPts.size(), 0.015f);
        tube(m.stat, rubPts, rubRad, 8, matRubber, true);
      }

      // Subtle chrome rocker sill trim molding between the wheels
      {
        std::vector<V3> sillPts;
        for (int k = 0; k <= 8; k++) {
          float z = flerp(-1.00f, 0.96f, k / 8.0f);
          sillPts.push_back(v3(side * (bodyHalfW(0.235f, z) + 0.004f), 0.235f, z));
        }
        std::vector<float> sillRad(sillPts.size(), 0.009f);
        tube(m.stat, sillPts, sillRad, 8, matChrome, true);
      }
    }

    // ------------------------------------------------------------------ 6. Sculpted Hood, Trunk & Cowl
    // Front hood: seamlessly joins bodyHalfW(sideTopY(z), z) on both left & right edges!
    {
      auto Phood = [](float u, float v) {
        float z = flerp(-2.30f, -0.88f, v);
        float yEdge = sideTopY(z);
        float hw = bodyHalfW(yEdge, z);
        float x = (u - 0.5f) * 2.0f * hw;
        float ux = (u - 0.5f) * 2.0f; // -1..1
        // Smooth crowned fender shoulders + subtle raised central power dome
        float crown = 0.042f * (1.0f - ux * ux);
        float dome  = 0.016f * smooth(0.55f, 0.18f, fabsf(ux)) * sinf(v * PI);
        return v3(x, yEdge + crown + dome, z);
      };
      param(m.stat, Mid(), 20, 14, matBody, Phood, facesIn(Phood, 0.5f, 0.5f, v3(0, 1, 0)));
    }

    // Black cowl vent grille at base of windshield
    box(m.stat, Mid(), v3(0, 0.825f, -0.87f), v3(0.76f, 0.008f, 0.040f), matBlackTrim);

    // Rear trunk decklid: seamlessly joins rear quarter panels
    {
      auto Ptrunk = [](float u, float v) {
        float z = flerp(1.48f, 2.32f, v);
        float yEdge = sideTopY(z);
        float hw = bodyHalfW(yEdge, z);
        float x = (u - 0.5f) * 2.0f * hw;
        float ux = (u - 0.5f) * 2.0f;
        float crown = 0.036f * (1.0f - ux * ux);
        return v3(x, yEdge + crown, z);
      };
      param(m.stat, Mid(), 18, 12, matBody, Ptrunk, facesIn(Ptrunk, 0.5f, 0.5f, v3(0, 1, 0)));
    }

    // ------------------------------------------------------------------ 7. Front Fascia, Recessed Grille & Quad Headlights
    // Front nose upper header panel (curved to meet hood crown seamlessly with zero gap!) & lower valence
    {
      auto Pheader = [](float u, float v) {
        float ux = (u - 0.5f) * 2.0f;
        float hw = bodyHalfW(0.71f, -2.30f);
        float x = ux * hw;
        float yTop = sideTopY(-2.30f) + 0.042f * (1.0f - ux * ux);
        float yBot = 0.665f;
        float y = flerp(yBot, yTop, v);
        float z = flerp(-2.305f, -2.300f, v);
        return v3(x, y, z);
      };
      param(m.stat, Mid(), 16, 4, matBody, Pheader, facesIn(Pheader, 0.5f, 0.5f, v3(0, 0, -1)));
    }
    box(m.stat, Mid(), v3(0, 0.305f, -2.26f), v3(0.83f, 0.055f, 0.040f), matBody);
    // Recessed dark front fascia housing behind grille & headlights (set back at z = -2.22m!)
    box(m.stat, Mid(), v3(0, 0.560f, -2.21f), v3(0.84f, 0.145f, 0.025f), matBlackTrim);

    // TRUE RECESSED CHROME GRILLE: hollow perimeter frame + 15 crisp vertical chrome slats
    addHollowFrame(m.stat, v3(0, 0.575f, -2.295f), 0.39f, 0.088f, 0.022f, 0.011f, matChrome);
    for (int s = -7; s <= 7; s++) {
      box(m.stat, Mid(), v3(s * 0.052f, 0.575f, -2.288f), v3(0.0045f, 0.082f, 0.014f), matChrome);
    }
    // Horizontal chrome divider bar & small central badge
    box(m.stat, Mid(), v3(0, 0.575f, -2.298f), v3(0.39f, 0.008f, 0.010f), matChrome);
    roundBox(m.stat, Mt(v3(0, 0.575f, -2.306f)), v3(0, 0, 0), v3(0.036f, 0.022f, 0.008f), 0.005f, matChrome, 2);

    // Recessed Quad Rectangular Headlights (hollow chrome bezels + deep reflectors + bulbs + glass lenses)
    float hlOffsets[2] = {0.515f, 0.675f};
    for (float side : {-1.0f, 1.0f}) {
      for (float hlX : hlOffsets) {
        V3 hc = v3(side * hlX, 0.575f, -2.285f);
        // Hollow chrome bezel frame
        addHollowFrame(m.stat, hc, 0.066f, 0.056f, 0.018f, 0.007f, matChrome);
        // Parabolic chrome reflector bowl opening FORWARD (-Z via Mrx(-PI/2)!)
        revolve(m.stat, Mt(hc + v3(0, 0, 0.012f)) * Mrx(-1.5707963f),
                18, {0.054f, 0.040f, 0.018f, 0.000f}, {0.000f, -0.022f, -0.042f, -0.048f}, matReflector);
        // Glowing halogen bulb centered inside reflector
        cyl(m.stat, Mt(hc + v3(0, 0, 0.032f)) * Mrx(-1.5707963f), 0.011f, -0.010f, 0.010f, matBulb, 10, true);
        // Flush clear glass lens pane across headlight opening
        quad(m.stat,
             hc + v3(-0.062f, -0.052f, -0.014f), hc + v3( 0.062f, -0.052f, -0.014f),
             hc + v3( 0.062f,  0.052f, -0.014f), hc + v3(-0.062f,  0.052f, -0.014f), matHeadLens);
      }
      // Flush wraparound amber corner parking / turn indicator
      roundBox(m.stat, Mt(v3(side * 0.835f, 0.575f, -2.260f)) * Mry(side * -0.26f),
               v3(0, 0, 0), v3(0.045f, 0.058f, 0.036f), 0.010f, matAmber, 3);
    }

    // Heavy-duty front chrome bumper + push bar + textured NYC license plate
    addBumper(m.stat, -2.355f, true, matChrome, matRubber, matPlate, matBlackTrim);

    // ------------------------------------------------------------------ 8. Rear Fascia & Tail Light Clusters
    box(m.stat, Mid(), v3(0, 0.56f, 2.295f), v3(0.84f, 0.19f, 0.030f), matBody);
    // Dark recessed center trunk panel + chrome lip trim
    box(m.stat, Mid(), v3(0, 0.59f, 2.318f), v3(0.40f, 0.085f, 0.010f), matBlackTrim);
    box(m.stat, Mid(), v3(0, 0.72f, 2.326f), v3(0.82f, 0.012f, 0.008f), matChrome);

    for (float side : {-1.0f, 1.0f}) {
      V3 tc = v3(side * 0.625f, 0.59f, 2.325f);
      addHollowFrame(m.stat, tc, 0.185f, 0.068f, 0.014f, 0.008f, matChrome);
      roundBox(m.stat, Mt(tc + v3(side * 0.075f, 0, 0.003f)), v3(0, 0, 0), v3(0.095f, 0.056f, 0.008f), 0.006f, matTailRed, 2);
      roundBox(m.stat, Mt(tc + v3(side * -0.045f, 0, 0.003f)), v3(0, 0, 0), v3(0.032f, 0.056f, 0.008f), 0.004f, matReverse, 2);
      roundBox(m.stat, Mt(tc + v3(side * -0.118f, 0, 0.003f)), v3(0, 0, 0), v3(0.045f, 0.056f, 0.008f), 0.005f, matAmber, 2);
    }

    // Heavy-duty rear chrome bumper + textured NYC license plate
    addBumper(m.stat, 2.365f, false, matChrome, matRubber, matPlate, matBlackTrim);

    // ------------------------------------------------------------------ 9. Watertight Automotive Greenhouse (Roof, Pillars & Tumblehome Glass)
    // Shared exact greenhouse coordinates so every pillar, roof rail, and window pane meets cleanly with ZERO gaps!
    const float yBelt = 0.805f, yRoof = 1.385f;
    const float wBelt = 0.855f, wRoof = 0.655f;
    const float zWsB  = -0.88f, zWsR  = -0.30f; // Windshield base -> top
    const float zBpB  =  0.12f, zBpR  =  0.16f; // B-pillar base -> top
    const float zCpFB =  1.02f, zCpFR =  0.86f; // C-pillar front edge base -> top
    const float zRwB  =  1.48f, zRwR  =  0.98f; // Rear window base -> top

    // Helper: curved roof crown height at normalized x (ux in [-1, 1]) and z
    auto roofY = [&](float ux, float z) {
      float zMid = (z - 0.34f) / 0.66f;
      return yRoof + 0.042f * (1.0f - ux * ux) + 0.015f * (1.0f - zMid * zMid);
    };

    // Crowned painted steel roof panel (solid shell with 2.2cm thickness/header edge!)
    {
      auto Proof = [&](float u, float v) {
        float ux = (u - 0.5f) * 2.0f;
        float z = flerp(zWsR, zRwR, v);
        return v3(ux * wRoof, roofY(ux, z), z);
      };
      param(m.stat, Mid(), 16, 16, matBody, Proof, facesIn(Proof, 0.5f, 0.5f, v3(0, 1, 0)));
    }
    // Roof side header rails + rain gutters oriented cleanly along Z (using tube/box, NEVER vertical!)
    for (float side : {-1.0f, 1.0f}) {
      std::vector<V3> railPts;
      for (int k = 0; k <= 8; k++) {
        float z = flerp(zWsR, zRwR, k / 8.0f);
        railPts.push_back(v3(side * wRoof, roofY(1.0f, z) - 0.012f, z));
      }
      std::vector<float> rRail(railPts.size(), 0.022f);
      tube(m.stat, railPts, rRail, 8, matBody, true);
      // Thin chrome drip rail trim along roof edge
      std::vector<V3> dripPts;
      for (V3 q : railPts) dripPts.push_back(q + v3(side * 0.016f, -0.008f, 0));
      std::vector<float> rDrip(dripPts.size(), 0.0055f);
      tube(m.stat, dripPts, rDrip, 6, matChrome, true);
    }
    // Front & rear roof header bars
    {
      std::vector<V3> fhPts, rhPts;
      for (int k = 0; k <= 10; k++) {
        float ux = -1.0f + 2.0f * (k / 10.0f);
        fhPts.push_back(v3(ux * wRoof, roofY(ux, zWsR) - 0.012f, zWsR));
        rhPts.push_back(v3(ux * wRoof, roofY(ux, zRwR) - 0.012f, zRwR));
      }
      std::vector<float> rH(fhPts.size(), 0.020f);
      tube(m.stat, fhPts, rH, 8, matBody, true);
      tube(m.stat, rhPts, rH, 8, matBody, true);
    }

    // Curved tinted front windshield + black rubber perimeter gasket
    {
      auto Pws = [&](float u, float v) {
        float ux = (u - 0.5f) * 2.0f;
        float hw = flerp(wBelt - 0.02f, wRoof - 0.01f, v);
        float z = flerp(zWsB, zWsR, v) - 0.045f * (1.0f - ux * ux);
        float y = flerp(yBelt + 0.01f, roofY(ux, zWsR) - 0.012f, v);
        return v3(ux * hw, y, z);
      };
      param(m.stat, Mid(), 16, 12, matGlass, Pws, facesIn(Pws, 0.5f, 0.5f, v3(0, 0.5f, -0.8f)));
    }

    // Curved tinted rear window (backlight)
    {
      auto Prw = [&](float u, float v) {
        float ux = (u - 0.5f) * 2.0f;
        float hw = flerp(wRoof - 0.01f, wBelt - 0.02f, v);
        float z = flerp(zRwR, zRwB, v) + 0.040f * (1.0f - ux * ux);
        float y = flerp(roofY(ux, zRwR) - 0.012f, yBelt + 0.02f, v);
        return v3(ux * hw, y, z);
      };
      param(m.stat, Mid(), 16, 12, matGlass, Prw, facesIn(Prw, 0.5f, 0.5f, v3(0, 0.5f, 0.8f)));
    }

    // Sculpted A-pillars, B-pillars, WIDE sculpted C-pillars, AND exact tumblehome side glass panes!
    for (float side : {-1.0f, 1.0f}) {
      // 1. Sturdy sculpted A-pillar (painted yellow + inner black gasket)
      std::vector<V3> aPts = {
        v3(side * (wBelt - 0.01f), yBelt, zWsB),
        v3(side * flerp(wBelt, wRoof, 0.5f), flerp(yBelt, yRoof, 0.5f), flerp(zWsB, zWsR, 0.5f)),
        v3(side * wRoof, yRoof - 0.01f, zWsR)
      };
      auto smA = curve(aPts, 4);
      std::vector<float> rA(smA.size(), 0.026f);
      tube(m.stat, smA, rA, 8, matBody, true);

      // 2. Matte-black automotive B-pillar post matching exact inward tumblehome angle!
      std::vector<V3> bPts = {
        v3(side * (wBelt - 0.015f), yBelt, zBpB),
        v3(side * (wRoof - 0.005f), yRoof - 0.01f, zBpR)
      };
      std::vector<float> rB = {0.028f, 0.024f};
      tube(m.stat, bPts, rB, 8, matBlackTrim, true);

      // 3. WIDE sculpted automotive C-pillar / sail panel (solid painted trapezoidal surface!)
      auto Pcp = [=](float u, float v) {
        // u: front edge of C-pillar -> rear edge meeting rear window; v: beltline -> roofline
        float zFront = flerp(zCpFB, zCpFR, v);
        float zBack  = flerp(zRwB,  zRwR,  v);
        float z = flerp(zFront, zBack, u);
        float x = side * flerp(wBelt, wRoof, v) * (1.0f - 0.015f * u);
        float y = flerp(yBelt + 0.005f, yRoof - 0.008f, v);
        return v3(x, y, z);
      };
      param(m.stat, Mid(), 6, 8, matBody, Pcp, facesIn(Pcp, 0.5f, 0.5f, v3(side, 0.2f, 0.2f)));

      // 4. Watertight Front Side Window (follows exact A-pillar -> B-pillar slanted boundaries!)
      auto Pwf = [=](float u, float v) {
        float z0 = flerp(zWsB + 0.02f, zWsR + 0.01f, v);
        float z1 = flerp(zBpB, zBpR, v);
        float z = flerp(z0, z1, u);
        float x = side * (flerp(wBelt - 0.025f, wRoof - 0.015f, v) + 0.010f * sinf(v * PI));
        float y = flerp(yBelt + 0.005f, yRoof - 0.015f, v);
        return v3(x, y, z);
      };
      param(m.stat, Mid(), 6, 6, matGlass, Pwf, facesIn(Pwf, 0.5f, 0.5f, v3(side, 0, 0)));

      // 5. Watertight Rear Side Window (follows exact B-pillar -> C-pillar boundaries!)
      auto Pwr = [=](float u, float v) {
        float z0 = flerp(zBpB, zBpR, v);
        float z1 = flerp(zCpFB + 0.01f, zCpFR + 0.01f, v);
        float z = flerp(z0, z1, u);
        float x = side * (flerp(wBelt - 0.025f, wRoof - 0.015f, v) + 0.010f * sinf(v * PI));
        float y = flerp(yBelt + 0.005f, yRoof - 0.015f, v);
        return v3(x, y, z);
      };
      param(m.stat, Mid(), 6, 6, matGlass, Pwr, facesIn(Pwr, 0.5f, 0.5f, v3(side, 0, 0)));

      // 6. Chrome window sill beltline molding running cleanly along the bottom of the side windows (Z-axis)
      std::vector<V3> wbPts = {
        v3(side * (wBelt - 0.012f), yBelt + 0.006f, zWsB + 0.02f),
        v3(side * (wBelt - 0.012f), yBelt + 0.010f, zCpFB + 0.02f)
      };
      std::vector<float> rWb = {0.007f, 0.007f};
      tube(m.stat, wbPts, rWb, 6, matChrome, true);
    }

    // ------------------------------------------------------------------ 10. Sleek Backlit NYC "TAXI" Roof Topper
    {
      // Mounted prominently forward on the roof crown (z = 0.06m) so the entire "TAXI" lettering is unobstructed!
      const V3 sc = v3(0, 1.495f, 0.06f);
      // Low-profile rubber mounting base hugging roof crown
      roundBox(m.stat, Mt(sc + v3(0, -0.064f, 0)), v3(0, 0, 0), v3(0.28f, 0.022f, 0.095f), 0.008f, matRubber, 3);
      // Aerodynamic tapered translucent backlit "TAXI" sign wedge (painted & lit by P_TAXI_SIGN!)
      auto Psign = [&](float u, float v) {
        float th = u * 6.2831853f;
        float ph = (v - 0.5f) * PI;
        float cp = cosf(ph), sp = sinf(ph);
        float e = 0.22f;
        float ny = sgnpow(sp, e);
        float topTaper = flerp(1.0f, 0.80f, (ny + 1.0f) * 0.5f);
        float x = 0.270f * topTaper * sgnpow(cp, e) * sgnpow(cosf(th), e);
        float z = -0.088f * topTaper * sgnpow(cp, e) * sgnpow(sinf(th), e);
        float y = 0.060f * ny;
        return sc + v3(x, y, z);
      };
      param(m.stat, Mid(), 36, 18, matTaxiSign, Psign, facesIn(Psign, 0.25f, 0.5f, v3(0, 0, -1)));
      // Sleek black endcaps on left/right of topper
      for (float side : {-0.268f, 0.268f}) {
        roundBox(m.stat, Mt(sc + v3(side, -0.004f, 0)), v3(0, 0, 0), v3(0.014f, 0.050f, 0.068f), 0.008f, matBlackTrim, 2);
      }
    }

    // ------------------------------------------------------------------ 11. Mirrors, Handles, Wipers & Antenna
    // Aerodynamic side mirrors mounted cleanly on front door shoulder
    for (float side : {-1.0f, 1.0f}) {
      V3 mBase = v3(side * (wBelt - 0.005f), yBelt - 0.01f, -0.68f);
      V3 mHead = mBase + v3(side * 0.095f, 0.045f, 0.02f);
      std::vector<V3> stalk = {mBase, mHead - v3(side * 0.02f, 0.01f, 0)};
      std::vector<float> rS = {0.014f, 0.012f};
      tube(m.stat, stalk, rS, 8, matBlackTrim, true);
      roundBox(m.stat, Mt(mHead) * Mry(side * -0.15f), v3(0, 0, 0), v3(0.070f, 0.045f, 0.038f), 0.018f, matBody, 3);
      // Mirror glass facing rearward (+Z)
      quad(m.stat,
           mHead + v3(side * 0.055f, -0.032f, 0.040f), mHead + v3(side * -0.055f, -0.032f, 0.040f),
           mHead + v3(side * -0.055f,  0.032f, 0.040f), mHead + v3(side *  0.055f,  0.032f, 0.040f), matChrome);
    }

    // Flush chrome pull door handles (4 doors)
    for (float side : {-1.0f, 1.0f}) {
      for (float zH : {-0.14f, 0.74f}) {
        float xH = side * (bodyHalfW(0.74f, zH) + 0.004f);
        box(m.stat, Mid(), v3(xH, 0.74f, zH), v3(0.005f, 0.017f, 0.056f), matBlackTrim);
        roundBox(m.stat, Mt(v3(xH + side * 0.009f, 0.74f, zH)), v3(0, 0, 0), v3(0.007f, 0.010f, 0.052f), 0.004f, matChrome, 2);
      }
    }

    // Articulated windshield wipers hugging the base of the windshield
    for (float xW : {-0.46f, 0.06f}) {
      std::vector<V3> wPts = {
        v3(xW,          0.822f, -0.88f),
        v3(xW + 0.22f,  0.865f, -0.82f),
        v3(xW + 0.44f,  0.900f, -0.77f)
      };
      auto smW = curve(wPts, 3);
      std::vector<float> rW(smW.size(), 0.005f);
      tube(m.stat, smW, rW, 6, matBlackTrim, true);
    }

    // Subtle angled chrome radio whip antenna on passenger rear quarter panel
    {
      V3 aBase = v3(0.81f, sideTopY(1.86f) + 0.01f, 1.86f);
      cyl(m.stat, Mt(aBase), 0.010f, 0.0f, 0.018f, matBlackTrim, 8, true);
      std::vector<V3> antPts = {aBase, aBase + v3(0.02f, 0.52f, 0.14f)};
      std::vector<float> antRad = {0.0025f, 0.0014f};
      tube(m.stat, antPts, antRad, 6, matChrome, true);
    }

    // ------------------------------------------------------------------ 12. Detailed Interior
    // Sculpted dashboard & instrument binnacle
    roundBox(m.stat, Mt(v3(0, 0.80f, -0.62f)), v3(0, 0, 0), v3(0.74f, 0.11f, 0.24f), 0.03f, matInterior, 3);
    roundBox(m.stat, Mt(v3(-0.36f, 0.91f, -0.62f)), v3(0, 0, 0), v3(0.20f, 0.055f, 0.14f), 0.02f, matInterior, 3);

    // Steering column & tilted 3-spoke steering wheel on driver side (-x)
    M34 Xsw = Mt(v3(-0.36f, 0.90f, -0.42f)) * Mrx(1.12f);
    cyl(m.stat, Xsw, 0.020f, -0.22f, 0.0f, matBlackTrim, 10, true);
    // Steering wheel ring (torus-like tube)
    {
      std::vector<V3> swPts;
      for (int i = 0; i <= 20; i++) {
        float a = i * 6.2831853f / 20.0f;
        swPts.push_back(xfP(Xsw, v3(0.165f * cosf(a), 0.0f, 0.165f * sinf(a))));
      }
      std::vector<float> swRad(swPts.size(), 0.014f);
      tube(m.stat, swPts, swRad, 8, matBlackTrim, false);
    }
    box(m.stat, Xsw, v3(0, 0, 0), v3(0.155f, 0.012f, 0.016f), matBlackTrim);

    // Interior rearview mirror hanging from windshield header
    box(m.stat, Mid(), v3(0, 1.28f, -0.44f), v3(0.105f, 0.028f, 0.014f), matBlackTrim);

    // Glowing Red LED Digital Taximeter mounted on center dash
    roundBox(m.stat, Mt(v3(0.02f, 0.925f, -0.58f)), v3(0, 0, 0), v3(0.060f, 0.036f, 0.042f), 0.008f, matBlackTrim, 2);
    box(m.stat, Mid(), v3(0.02f, 0.925f, -0.537f), v3(0.046f, 0.022f, 0.002f), matMeter);

    // Clear bulletproof acrylic taxi partition with dark frame behind front seats
    box(m.stat, Mid(), v3(0, 0.96f, 0.14f), v3(0.68f, 0.014f, 0.014f), matBlackTrim);
    quad(m.stat,
         v3(-0.68f, 0.56f, 0.14f), v3( 0.68f, 0.56f, 0.14f),
         v3( 0.68f, 1.32f, 0.14f), v3(-0.68f, 1.32f, 0.14f), matPartition);

    // Front bucket seats with headrests & rear passenger bench seat
    for (float xSeat : {-0.34f, 0.34f}) {
      roundBox(m.stat, Mt(v3(xSeat, 0.50f, -0.22f)), v3(0, 0, 0), v3(0.24f, 0.09f, 0.24f), 0.04f, matInterior, 3);
      roundBox(m.stat, Mt(v3(xSeat, 0.78f, -0.01f)) * Mrx(-0.18f), v3(0, 0, 0), v3(0.23f, 0.24f, 0.08f), 0.04f, matInterior, 3);
      roundBox(m.stat, Mt(v3(xSeat, 1.07f,  0.04f)), v3(0, 0, 0), v3(0.11f, 0.075f, 0.055f), 0.025f, matInterior, 3);
    }
    roundBox(m.stat, Mt(v3(0, 0.50f, 0.62f)), v3(0, 0, 0), v3(0.68f, 0.09f, 0.26f), 0.04f, matInterior, 3);
    roundBox(m.stat, Mt(v3(0, 0.80f, 0.90f)) * Mrx(-0.16f), v3(0, 0, 0), v3(0.68f, 0.26f, 0.09f), 0.04f, matInterior, 3);

    // ------------------------------------------------------------------ 13. Lights
    m.light({"key"}); // warm overhead streetlamp key
    m.light({"rim"}); // crisp twilight rim accent
    // Note: The Manhattan HDRI sky dome is automatically added as the environment light ("env")
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) {
    // Low, dramatic 3/4 automotive hero camera angle showcasing front grille, sculpted fenders,
    // steered wheel & chrome hubcap, backlit "TAXI" roof sign, wet street reflections, and NYC avenue
    V3 pos = v3(3.35f, 1.12f, -3.95f);
    V3 tgt = v3(-0.20f, 0.72f, -0.10f);
    return Camera{pos, tgt, 32.0f, 0.008f, len(tgt - pos)};
  }

  float exposure(float) { return 1.08f; }

  void frame(float, ember::Frame& f) {
    // Warm street lamp illuminating the taxi & wet asphalt from front-left/above
    f.lights[0] = ember::quadLight(v3(-1.50f, 3.85f, -2.00f),
                                   v3(1.10f, -0.35f, 0.0f),
                                   v3(0.0f, -0.35f, 1.10f),
                                   v3(26.0f, 21.5f, 15.0f));

    // Broad, soft evening sky-bounce fill from high front-right (wide low-radiance panel prevents harsh glass reflection noise)
    f.lights[1] = ember::quadLight(v3(4.8f, 4.6f, -3.6f),
                                   v3(0.0f, -1.2f, 4.2f),
                                   v3(-2.6f, -1.8f, 0.0f),
                                   v3(2.8f, 3.2f, 4.2f));

    f.look.bloom = 0.025f;
    f.look.grain = 0.004f;
    f.look.grade = v3(1.00f, 1.00f, 1.02f);
  }
};

static_assert(has_pattern<TaxiScene>::value, "TaxiScene::pattern signature mismatch");
static_assert(ember::has_host_frame<TaxiScene>::value, "TaxiScene::frame signature mismatch");

int main(int c, char** v) { return ember::run<TaxiScene>(c, v); }
