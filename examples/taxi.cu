// taxi.cu - a complex, detailed model of an iconic yellow taxi cab
// Features:
//   - Classic NYC taxi cab (Crown Victoria style) with sculpted hood, crowned roof, and trunk
//   - Vibrant taxi yellow automotive paint with deep clearcoat and black-and-yellow checkerboard beltline
//   - Heavy-duty chrome bumpers with rubber impact strips and push bumper guards
//   - Chrome front grille, quad headlights with chrome reflector cups and glass lenses, amber turn signals
//   - Wide rear tail light clusters, chrome trunk lip garnish, dual chrome exhausts, NYC medallion license plates
//   - 4 detailed wheels: radial rubber tires, steel rims, chrome "dog dish" hubcaps, brake rotors
//   - Steered front wheels for dynamic automotive hero presentation
//   - Aerodynamic illuminated taxi roof sign ("Medallion Topper") with glowing faces and ad rack
//   - Detailed interior: dash, steering wheel, taxi partition, glowing red LED taximeter
//   - Cinematic NYC street environment: wet asphalt roadway, sidewalk, cast-iron street lamp,
//     classic fire hydrant, and warm brick building facade with illuminated shop window

#include "ember/run.h"
#include "ember/geom.h"
#include <cmath>
#include <vector>
#include <filesystem>

namespace {

inline float flerp(float a, float b, float t) { return a + (b - a) * t; }

// Catmull-Rom spline through control points
std::vector<V3> curve(const std::vector<V3>& p, int n) {
  std::vector<V3> o;
  for (size_t i = 0; i + 1 < p.size(); i++) {
    V3 p0 = p[i ? i - 1 : 0], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2 < p.size() ? i + 2 : i + 1];
    for (int k = 0; k < n; k++) {
      float t = (float)k / n, t2 = t * t, t3 = t2 * t;
      o.push_back((p1 * 2.0f + (p2 - p0) * t + (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * t2 + (-p0 + p1 * 3.0f - p2 * 3.0f + p3) * t3) * 0.5f);
    }
  }
  o.push_back(p.back());
  return o;
}

constexpr int SKY_W = 1024, SKY_H = 512;
inline V3 sunsetDir() { return norm(v3(0.65f, 0.40f, -0.65f)); }

// Generate an authentic NYC twilight / golden-hour HDR equirectangular sky dome
void writeSky(const char* path) {
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunsetDir();
  const float cosSun = cosf(2.8f * 3.14159265f / 180.0f);
  for (int y = 0; y < SKY_H; y++) {
    for (int x = 0; x < SKY_W; x++) {
      float th = (y + 0.5f) / SKY_H * 3.14159265f;
      float ph = ((x + 0.5f) / SKY_W - 0.5f) * 2.0f * 3.14159265f;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));
      V3 c;
      if (d.y > 0) {
        // Upper sky: deep royal dusk blue zenith to warm golden-salmon horizon
        V3 zenith = v3(0.08f, 0.16f, 0.45f);
        V3 horizon = v3(1.25f, 0.78f, 0.42f);
        c = lerp(horizon, zenith, powf(d.y, 0.45f));
        // Sunset azimuthal glow
        float sunAngle = fmaxf(0.0f, dot(d, sd));
        c = c + v3(1.8f, 0.95f, 0.35f) * powf(sunAngle, 3.2f);
        // Soft evening clouds catching sunset glow
        float cloudPattern = sinf(ph * 4.0f + 1.2f) * sinf(d.y * 10.0f + ph * 1.5f) * 0.5f + 0.5f;
        float cloudMask = smooth(0.52f, 0.88f, cloudPattern) * smooth(0.03f, 0.50f, d.y);
        c = lerp(c, v3(1.45f, 0.98f, 0.72f), cloudMask * 0.7f);
        // Sun disc
        if (dot(d, sd) > cosSun) c = v3(750.0f, 540.0f, 260.0f);
      } else {
        // Ground in reflections: wet city pavement reflecting warm city ambient
        c = lerp(v3(0.20f, 0.16f, 0.12f), v3(0.04f, 0.04f, 0.05f), -d.y);
      }
      for (int k = 0; k < 3; k++) {
        px[((size_t)y * SKY_W + x) * 3 + k] = (k == 0 ? c.x : k == 1 ? c.y : c.z);
      }
    }
  }
  ember::writeEXR(path, px.data(), SKY_W, SKY_H);
}

// Helper to add a detailed automotive wheel
void addWheel(Mesh& m, V3 center, float steerAngle, bool isRight,
              int matTire, int matRim, int matChrome, int matBlack) {
  // Wheel axle runs along local x; revolve rotates around local y, so Mrz(PI/2) aligns axle with x
  M34 Xw = Mt(center) * Mry(steerAngle) * Mrz(1.5707963f);

  // 1. Rubber Tire (outer radius 0.33m, width 0.22m with rounded shoulders and bead)
  std::vector<float> rTire = {0.200f, 0.285f, 0.320f, 0.330f, 0.330f, 0.320f, 0.285f, 0.200f};
  std::vector<float> yTire = {-0.105f, -0.105f, -0.095f, -0.065f, 0.065f, 0.095f, 0.105f, 0.105f};
  revolve(m, Xw, 28, rTire, yTire, matTire);

  // 2. Steel Wheel Rim (dish depth facing outward)
  float faceSign = isRight ? 1.0f : -1.0f;
  std::vector<float> rRim = {0.080f, 0.140f, 0.185f, 0.205f, 0.205f};
  std::vector<float> yRim = {0.040f * faceSign, 0.030f * faceSign, 0.055f * faceSign, 0.075f * faceSign, 0.090f * faceSign};
  revolve(m, Xw, 24, rRim, yRim, matRim);

  // Inner rim barrel
  cyl(m, Xw, 0.20f, -0.09f, 0.08f, matRim, 20, false);

  // 3. Polished Chrome "Dog Dish" Hubcap (center dome)
  std::vector<float> rCap = {0.095f, 0.090f, 0.075f, 0.045f, 0.000f};
  std::vector<float> yCap = {0.052f * faceSign, 0.068f * faceSign, 0.088f * faceSign, 0.098f * faceSign, 0.100f * faceSign};
  revolve(m, Xw, 20, rCap, yCap, matChrome);

  // 4. Chrome Wheel Lug Nuts (5 lugs around hubcap rim)
  for (int i = 0; i < 5; i++) {
    float a = i * 6.2831853f / 5.0f;
    float lx = 0.065f * cosf(a), lz = 0.065f * sinf(a);
    M34 Xlug = Xw * Mt(v3(lx, 0.075f * faceSign, lz));
    cyl(m, Xlug, 0.008f, -0.008f, 0.008f, matChrome, 8, true);
  }

  // 5. Disc Brake Rotor and Caliper inside wheel
  cyl(m, Xw, 0.165f, -0.015f, 0.005f, matRim, 16, true);
  box(m, Xw, v3(0.0f, 0.00f, 0.125f), v3(0.025f, 0.025f, 0.035f), matBlack);
}

// Helper to add bumper with rubber guards and license plate
void addBumper(Mesh& m, float zPos, bool isFront,
               int matChrome, int matRubber, int matPlate, int matBlack) {
  float sign = isFront ? -1.0f : 1.0f;
  M34 Xb = Mt(v3(0, 0.39f, zPos));

  // Main chrome bumper bar spanning width 1.76m
  roundBox(m, Xb, v3(0, 0, 0), v3(0.86f, 0.058f, 0.045f), 0.022f, matChrome, 4);

  // Curved wraparound bumper ends
  roundBox(m, Xb * Mt(v3(-0.88f, 0, -0.05f * sign)) * Mry(0.40f * sign),
           v3(0, 0, 0), v3(0.09f, 0.056f, 0.040f), 0.018f, matChrome, 3);
  roundBox(m, Xb * Mt(v3( 0.88f, 0.40f - 0.39f, -0.05f * sign)) * Mry(-0.40f * sign),
           v3(0, 0, 0), v3(0.09f, 0.056f, 0.040f), 0.018f, matChrome, 3);

  // Black rubber impact rub strip along bumper face
  roundBox(m, Xb * Mt(v3(0, 0, 0.048f * sign)),
           v3(0, 0, 0), v3(0.83f, 0.024f, 0.012f), 0.008f, matRubber, 2);

  // Dual heavy-duty vertical push bumper guards (police/taxi style)
  for (float xGuard : {-0.30f, 0.30f}) {
    roundBox(m, Xb * Mt(v3(xGuard, 0.035f, 0.052f * sign)),
             v3(0, 0, 0), v3(0.035f, 0.115f, 0.022f), 0.012f, matRubber, 2);
  }
  // Steel horizontal spreader bar connecting push guards
  cyl(m, Xb * Mt(v3(0, 0.105f, 0.055f * sign)) * Mrz(1.5707963f),
      0.012f, -0.30f, 0.30f, matRubber, 12, true);

  // Medallion license plate in bumper center
  M34 Xp = Xb * Mt(v3(0, -0.015f, 0.058f * sign));
  box(m, Xp, v3(0, 0, 0), v3(0.155f, 0.080f, 0.002f), matBlack); // black frame
  box(m, Xp * Mt(v3(0, 0, 0.002f * sign)), v3(0, 0, 0), v3(0.148f, 0.072f, 0.001f), matPlate); // plate face
}

} // namespace

struct TaxiScene {
  static constexpr float fps = 24, duration = 1;

  void options(ember::Cli& cli) {
    cli.args.maxDepth = 6; // deep bounces for clear automotive paint, glass, and chrome reflections
  }

  void build(Model& m) {
    // ------------------------------------------------------------------ HDR Sky Dome
    std::filesystem::create_directories("out");
    writeSky("out/taxi_sky.exr");
    // Load HDR sky dome: scale 1.25, rotated to catch the golden sunset on the car's hood & side
    m.envMap("out/taxi_sky.exr", 1.25f, 0.35f);

    // ------------------------------------------------------------------ Materials
    // Iconic NYC Taxi Yellow: glossy automotive paint with deep clearcoat
    int matYellow = m.add("taxi_yellow", M_PLASTIC, v3(0.96f, 0.72f, 0.04f), 0.06f);
    // Darker yellow for lower chassis/shadowed areas
    int matYellowDark = m.add("taxi_yellow_dark", M_PLASTIC, v3(0.82f, 0.60f, 0.03f), 0.12f);

    // Iconic black-and-yellow checkerboard stripe along waistline (5cm tiles)
    int matChecker = m.add("checker_stripe", M_PLASTIC, v3(0.04f, 0.04f, 0.04f), 0.14f,
                           P_CHECK, v3(0.96f, 0.72f, 0.04f), v3(0), 0.05f);

    // Polished automotive chrome: bumpers, grille, mirror backs, hubcaps, door handles
    int matChrome = m.add("chrome", M_METAL, v3(0.96f, 0.96f, 0.98f), 0.04f);

    // Matte black trim: bumper strips, wipers, window frames, door recesses
    int matBlackTrim = m.add("black_trim", M_PLASTIC, v3(0.035f, 0.035f, 0.035f), 0.40f);

    // Dark grey steel wheels
    int matSteelWheel = m.add("steel_wheel", M_PLASTIC, v3(0.065f, 0.065f, 0.070f), 0.25f);

    // Vulcanized radial rubber tires
    int matTire = m.add("tire_rubber", M_DIFFUSE, v3(0.038f, 0.038f, 0.042f), 0.65f);

    // Clear automotive window glass (thin dielectric pane)
    int matGlass = m.add("car_glass", M_THIN, v3(0), 0.0f, P_NONE, v3(0.78f, 0.86f, 0.88f));

    // Clear textured headlight lens
    int matHeadlightLens = m.add("headlight_lens", M_THIN, v3(0), 0.0f, P_NONE, v3(0.95f, 0.96f, 0.98f));
    // Headlight chrome reflector bowl
    int matReflector = m.add("headlight_reflector", M_METAL, v3(0.98f, 0.98f, 0.98f), 0.02f);
    // Glowing headlight bulb
    int matBulb = m.add("headlight_bulb", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(14.0f, 12.5f, 9.5f));

    // Amber turn signals & roof lights
    int matAmber = m.add("amber_lens", M_PLASTIC, v3(0.98f, 0.52f, 0.02f), 0.08f);

    // Deep ruby red acrylic tail lights
    int matTailRed = m.add("tail_light_red", M_PLASTIC, v3(0.85f, 0.03f, 0.02f), 0.08f);
    // Reverse light lens
    int matReverse = m.add("reverse_white", M_PLASTIC, v3(0.86f, 0.86f, 0.86f), 0.12f);

    // Glowing Taxi Roof Sign (white/warm-amber illuminated acrylic)
    int matTaxiRoofEmit = m.add("taxi_sign_emit", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(8.5f, 7.8f, 5.2f));
    // Roof advertising panel
    int matRoofAd = m.add("roof_ad", M_PLASTIC, v3(0.90f, 0.88f, 0.82f), 0.22f);

    // Medallion license plate tin
    int matPlate = m.add("license_plate", M_PLASTIC, v3(0.92f, 0.89f, 0.78f), 0.28f);

    // Charcoal interior upholstery & dashboard
    int matInterior = m.add("interior", M_PLASTIC, v3(0.05f, 0.05f, 0.055f), 0.45f);
    // Glowing red LED digital taximeter display
    int matMeter = m.add("taximeter_led", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(9.5f, 0.3f, 0.1f));

    // Wet dark city asphalt roadway
    int matAsphalt = m.add("asphalt", M_PLASTIC, v3(0.055f, 0.055f, 0.060f), 0.18f);
    // Painted street lane line
    int matRoadLine = m.add("road_line", M_PLASTIC, v3(0.88f, 0.86f, 0.80f), 0.35f);
    // Concrete curb and sidewalk
    int matCurb = m.add("curb", M_DIFFUSE, v3(0.42f, 0.40f, 0.38f), 0.75f);
    int matSidewalk = m.add("sidewalk", M_DIFFUSE, v3(0.48f, 0.46f, 0.44f), 0.80f);

    // NYC Brownstone brick building wall
    int matBrick = m.add("brick_wall", M_DIFFUSE, v3(0.55f, 0.24f, 0.18f), 0.85f, P_BRICK);
    // Storefront dark green wood trim
    int matStoreTrim = m.add("store_trim", M_PLASTIC, v3(0.04f, 0.12f, 0.06f), 0.30f);
    // Warm illuminated shop window interior
    int matStoreGlow = m.add("store_glow", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(3.8f, 3.2f, 2.2f));

    // Cast-iron green municipal paint (street lamp post & fire hydrant)
    int matGreenIron = m.add("green_iron", M_PLASTIC, v3(0.05f, 0.11f, 0.07f), 0.35f);
    // Street lamp glowing lantern
    int matLampGlow = m.add("lamp_glow", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(28.0f, 22.0f, 14.0f));

    // Fire hydrant yellow paint
    int matHydrantYellow = m.add("hydrant_yellow", M_PLASTIC, v3(0.92f, 0.68f, 0.05f), 0.25f);

    // ------------------------------------------------------------------ 1. Street, Sidewalk & Architecture
    // Wet dark asphalt roadway plane (slight gloss for reflective vehicle highlights)
    box(m.stat, Mid(), v3(0.5f, -0.05f, 0.0f), v3(4.0f, 0.05f, 6.0f), matAsphalt);

    // Painted white dashed lane markings along the street
    for (float zLine = -4.5f; zLine <= 4.5f; zLine += 2.0f) {
      box(m.stat, Mid(), v3(1.65f, 0.001f, zLine), v3(0.08f, 0.001f, 0.65f), matRoadLine);
    }
    // Solid white edge line near curb
    box(m.stat, Mid(), v3(-1.45f, 0.001f, 0.0f), v3(0.06f, 0.001f, 5.8f), matRoadLine);

    // Concrete curb and raised sidewalk along passenger side
    box(m.stat, Mid(), v3(-2.05f, 0.06f, 0.0f), v3(0.12f, 0.06f, 5.8f), matCurb);
    box(m.stat, Mid(), v3(-3.05f, 0.12f, 0.0f), v3(0.90f, 0.001f, 5.8f), matSidewalk);
    // Sidewalk expansion grooves
    for (float zJoint = -4.0f; zJoint <= 4.0f; zJoint += 1.6f) {
      box(m.stat, Mid(), v3(-3.05f, 0.122f, zJoint), v3(0.90f, 0.001f, 0.015f), matCurb);
    }

    // Cast iron city manhole cover
    cyl(m.stat, Mt(v3(1.1f, 0.002f, -1.8f)), 0.38f, -0.002f, 0.002f, matSteelWheel, 32, true);

    // NYC Brownstone building facade along sidewalk edge (x = -3.95m)
    box(m.stat, Mid(), v3(-3.95f, 2.80f, 0.0f), v3(0.05f, 2.70f, 5.8f), matBrick);

    // Ground floor storefront (warmly lit shop window and door)
    // Dark green wooden storefront frame
    box(m.stat, Mid(), v3(-3.90f, 1.60f, -0.40f), v3(0.04f, 1.45f, 2.40f), matStoreTrim);
    // Warm glowing shop display window
    box(m.stat, Mid(), v3(-3.88f, 1.55f, -0.40f), v3(0.01f, 1.15f, 2.10f), matStoreGlow);
    // Storefront glass window pane
    quad(m.stat,
         v3(-3.86f, 0.40f, -2.50f), v3(-3.86f, 0.40f, 1.70f),
         v3(-3.86f, 2.70f,  1.70f), v3(-3.86f, 2.70f, -2.50f), matGlass);

    // ------------------------------------------------------------------ 2. Street Furniture (Lamp Post & Hydrant)
    // Classic NYC Cast-Iron Street Lamp on sidewalk
    {
      const V3 lpPos = v3(-2.25f, 0.12f, -2.60f);
      // Ornamental octagonal base
      revolve(m.stat, Mt(lpPos), 12, {0.18f, 0.16f, 0.11f, 0.08f}, {0.00f, 0.25f, 0.55f, 0.70f}, matGreenIron);
      // Fluted pole column rising to 3.5m
      cyl(m.stat, Mt(lpPos + v3(0, 0.70f, 0)), 0.065f, 0.0f, 2.60f, matGreenIron, 16, true);
      // Decorative capital ring
      cyl(m.stat, Mt(lpPos + v3(0, 3.30f, 0)), 0.095f, 0.0f, 0.08f, matGreenIron, 16, true);

      // Curved arched lamp arm arching towards the street
      std::vector<V3> armPts = {
        lpPos + v3(0, 3.35f, 0),
        lpPos + v3(0.20f, 3.65f, 0),
        lpPos + v3(0.55f, 3.75f, 0),
        lpPos + v3(0.75f, 3.65f, 0)
      };
      auto smArm = curve(armPts, 4);
      std::vector<float> rArm(smArm.size(), 0.028f);
      tube(m.stat, smArm, rArm, 10, matGreenIron, true);

      // Lamp head fixture hanging over street
      V3 lampHead = lpPos + v3(0.75f, 3.55f, 0);
      revolve(m.stat, Mt(lampHead), 16, {0.14f, 0.11f, 0.03f}, {0.00f, 0.06f, 0.12f}, matGreenIron);
      // Glowing teardrop luminaire lantern
      revolve(m.stat, Mt(lampHead), 16, {0.02f, 0.10f, 0.08f, 0.00f}, {0.00f, -0.05f, -0.15f, -0.22f}, matLampGlow);
    }

    // Classic NYC Fire Hydrant on sidewalk
    {
      const V3 hydPos = v3(-2.25f, 0.12f, 0.90f);
      // Yellow hydrant body barrel
      revolve(m.stat, Mt(hydPos), 16,
              {0.14f, 0.13f, 0.11f, 0.12f, 0.11f, 0.07f, 0.00f},
              {0.00f, 0.10f, 0.12f, 0.48f, 0.55f, 0.62f, 0.66f}, matHydrantYellow);
      // Silver side nozzle outlet caps
      for (float side : {-0.12f, 0.12f}) {
        cyl(m.stat, Mt(hydPos + v3(0, 0.35f, side)), 0.042f, -0.06f, 0.06f, matChrome, 12, true);
      }
      // Top operating pentagon nut
      cyl(m.stat, Mt(hydPos + v3(0, 0.66f, 0)), 0.025f, 0.0f, 0.045f, matChrome, 5, true);
    }

    // ------------------------------------------------------------------ 3. Chassis Undercarriage
    // Main dark structural underbody block
    box(m.stat, Mid(), v3(0, 0.24f, 0.0f), v3(0.72f, 0.05f, 2.15f), matBlackTrim);

    // Dual chrome exhaust pipes under rear bumper
    for (float xEx : {-0.42f, 0.42f}) {
      cyl(m.stat, Mt(v3(xEx, 0.22f, 2.22f)), 0.026f, -0.16f, 0.16f, matChrome, 16, true);
      cyl(m.stat, Mt(v3(xEx, 0.22f, 2.30f)), 0.022f, 0.0f, 0.09f, matBlackTrim, 16, true);
    }

    // Inner wheel well splash guards (prevent seeing through wheel openings)
    for (float zAxle : {-1.45f, 1.40f}) {
      for (float xSide : {-0.78f, 0.78f}) {
        cyl(m.stat, Mt(v3(xSide, 0.33f, zAxle)) * Mrz(1.5707963f), 0.37f, -0.06f, 0.06f, matBlackTrim, 16, false);
      }
    }

    // ------------------------------------------------------------------ 4. Four Wheels
    // Front wheels steered slightly (+7.5 degrees) for an aggressive hero stance
    const float frontSteer = 0.13f;
    addWheel(m.stat, v3(-0.80f, 0.33f, -1.45f), frontSteer, false, matTire, matSteelWheel, matChrome, matBlackTrim);
    addWheel(m.stat, v3( 0.80f, 0.33f, -1.45f), frontSteer, true,  matTire, matSteelWheel, matChrome, matBlackTrim);
    // Rear wheels straight
    addWheel(m.stat, v3(-0.80f, 0.33f,  1.40f), 0.0f,       false, matTire, matSteelWheel, matChrome, matBlackTrim);
    addWheel(m.stat, v3( 0.80f, 0.33f,  1.40f), 0.0f,       true,  matTire, matSteelWheel, matChrome, matBlackTrim);

    // ------------------------------------------------------------------ 5. Main Car Body
    // Lower body rocker panels & sills between wheels
    for (float xSide : {-0.87f, 0.87f}) {
      box(m.stat, Mid(), v3(xSide, 0.34f, 0.0f), v3(0.04f, 0.08f, 1.05f), matYellowDark);
      // Front & rear fender lower sections outside wheel wells
      box(m.stat, Mid(), v3(xSide, 0.38f, -2.05f), v3(0.04f, 0.08f, 0.22f), matYellowDark);
      box(m.stat, Mid(), v3(xSide, 0.38f,  2.02f), v3(0.04f, 0.08f, 0.24f), matYellowDark);

      // Mid door side body panels
      box(m.stat, Mid(), v3(xSide, 0.55f, 0.0f), v3(0.038f, 0.13f, 2.18f), matYellow);

      // Black rubber side protective rub strips
      box(m.stat, Mid(), v3(xSide * 1.01f, 0.48f, 0.0f), v3(0.008f, 0.018f, 2.15f), matBlackTrim);

      // Iconic NYC Taxi Checkerboard beltline stripe along the flanks
      box(m.stat, Mid(), v3(xSide * 1.015f, 0.69f, 0.0f), v3(0.006f, 0.032f, 2.16f), matChecker);

      // Recessed door cut lines
      for (float zCut : {-0.92f, 0.08f, 1.02f}) {
        box(m.stat, Mid(), v3(xSide * 1.02f, 0.55f, zCut), v3(0.004f, 0.17f, 0.004f), matBlackTrim);
      }
    }

    // ------------------------------------------------------------------ 6. Hood (Front Bonnet)
    // Smooth sculpted hood with forward slope, crowned profile, and subtle central power bulge
    param(m.stat, Mid(), 16, 14, matYellow, [](float u, float v) {
      float z = flerp(-2.26f, -0.90f, v);
      float halfW = flerp(0.81f, 0.87f, v);
      float x = (u - 0.5f) * 2.0f * halfW;
      float ySlope = flerp(0.665f, 0.745f, v);
      float crown = 0.032f * (1.0f - 4.0f * (u - 0.5f) * (u - 0.5f));
      float bulge = 0.012f * expf(-45.0f * (u - 0.5f) * (u - 0.5f)) * sinf(v * 3.14159f);
      return v3(x, ySlope + crown + bulge, z);
    });

    // Hood side bevel panels joining fenders
    for (float side : {-1.0f, 1.0f}) {
      param(m.stat, Mid(), 14, 2, matYellow, [side](float u, float v) {
        float z = flerp(-2.26f, -0.90f, u);
        float halfW = flerp(0.81f, 0.87f, u);
        float x = side * (halfW + 0.04f * v);
        float y = flerp(0.67f + 0.08f * u, 0.60f + 0.07f * u, v);
        return v3(x, y, z);
      });
    }

    // Cowl intake vent panel at base of windshield
    box(m.stat, Mid(), v3(0, 0.74f, -0.87f), v3(0.78f, 0.006f, 0.045f), matBlackTrim);

    // ------------------------------------------------------------------ 7. Front Fascia, Grille & Headlights
    // Recessed radiator opening
    box(m.stat, Mid(), v3(0, 0.57f, -2.25f), v3(0.42f, 0.075f, 0.015f), matBlackTrim);

    // Chrome grille perimeter surround
    roundBox(m.stat, Mt(v3(0, 0.57f, -2.26f)), v3(0, 0, 0), v3(0.43f, 0.078f, 0.018f), 0.014f, matChrome, 3);

    // Vertical chrome grille slats (13 slats)
    for (int s = -6; s <= 6; s++) {
      box(m.stat, Mid(), v3(s * 0.065f, 0.57f, -2.27f), v3(0.004f, 0.068f, 0.008f), matChrome);
    }
    // Horizontal central chrome grille bar
    box(m.stat, Mid(), v3(0, 0.57f, -2.275f), v3(0.42f, 0.008f, 0.008f), matChrome);

    // Quad rectangular headlights (two per side)
    float hlOffsets[2] = {0.53f, 0.68f};
    for (float side : {-1.0f, 1.0f}) {
      for (float hlX : hlOffsets) {
        V3 hlCenter = v3(side * hlX, 0.57f, -2.26f);
        // Chrome bezel housing
        roundBox(m.stat, Mt(hlCenter), v3(0, 0, 0), v3(0.062f, 0.048f, 0.020f), 0.008f, matChrome, 3);
        // Chrome parabolic reflector cup inside
        revolve(m.stat, Mt(hlCenter + v3(0, 0, -0.005f)) * Mrx(1.5707963f),
                16, {0.048f, 0.035f, 0.000f}, {0.000f, -0.015f, -0.025f}, matReflector);
        // Subtle glowing filament bulb inside reflector
        cyl(m.stat, Mt(hlCenter + v3(0, 0, -0.010f)), 0.009f, -0.006f, 0.006f, matBulb, 8, true);
        // Headlight clear glass lens on front
        roundBox(m.stat, Mt(hlCenter + v3(0, 0, -0.012f)), v3(0, 0, 0), v3(0.052f, 0.040f, 0.004f), 0.005f, matHeadlightLens, 2);
      }
      // Amber wraparound corner parking / turn indicator
      roundBox(m.stat, Mt(v3(side * 0.84f, 0.565f, -2.22f)) * Mry(side * -0.32f),
               v3(0, 0, 0), v3(0.048f, 0.040f, 0.032f), 0.010f, matAmber, 3);
    }

    // Front Bumper (chrome, rubber guards, NYC medallion plate)
    addBumper(m.stat, -2.31f, true, matChrome, matBlackTrim, matPlate, matBlackTrim);

    // ------------------------------------------------------------------ 8. Trunk & Rear Fascia
    // Crowned trunk lid
    param(m.stat, Mid(), 16, 12, matYellow, [](float u, float v) {
      float z = flerp(1.40f, 2.26f, v);
      float halfW = flerp(0.86f, 0.82f, v);
      float x = (u - 0.5f) * 2.0f * halfW;
      float ySlope = flerp(0.765f, 0.710f, v);
      float crown = 0.028f * (1.0f - 4.0f * (u - 0.5f) * (u - 0.5f));
      return v3(x, ySlope + crown, z);
    });

    // Rear vertical fascia panel
    box(m.stat, Mid(), v3(0, 0.58f, 2.26f), v3(0.84f, 0.12f, 0.015f), matYellow);
    // Chrome trunk lip garnish strip
    box(m.stat, Mid(), v3(0, 0.69f, 2.27f), v3(0.82f, 0.012f, 0.008f), matChrome);

    // Wide rear tail light clusters (left & right)
    for (float side : {-1.0f, 1.0f}) {
      V3 tlCenter = v3(side * 0.64f, 0.58f, 2.268f);
      // Chrome perimeter trim frame
      roundBox(m.stat, Mt(tlCenter), v3(0, 0, 0), v3(0.185f, 0.065f, 0.012f), 0.008f, matChrome, 3);
      // Outer brake light segment (ruby red)
      roundBox(m.stat, Mt(tlCenter + v3(side * 0.08f, 0, 0.004f)), v3(0, 0, 0), v3(0.085f, 0.052f, 0.006f), 0.006f, matTailRed, 2);
      // Center reverse light window (white)
      roundBox(m.stat, Mt(tlCenter + v3(0, 0, 0.004f)), v3(0, 0, 0), v3(0.032f, 0.052f, 0.006f), 0.004f, matReverse, 2);
      // Inner turn signal segment (amber/red)
      roundBox(m.stat, Mt(tlCenter + v3(side * -0.10f, 0, 0.004f)), v3(0, 0, 0), v3(0.045f, 0.052f, 0.006f), 0.005f, matAmber, 2);
    }

    // Rear Bumper (chrome, rubber guards, rear NYC medallion plate)
    addBumper(m.stat, 2.31f, false, matChrome, matBlackTrim, matPlate, matBlackTrim);

    // ------------------------------------------------------------------ 9. Cabin Greenhouse & Windows
    // Windshield (angled safety glass pane)
    param(m.stat, Mid(), 14, 12, matGlass, [](float u, float v) {
      float z = flerp(-0.86f, -0.32f, v);
      float halfW = flerp(0.81f, 0.66f, v);
      float x = (u - 0.5f) * 2.0f * halfW;
      float y = flerp(0.745f, 1.340f, v);
      float arch = 0.035f * (1.0f - 4.0f * (u - 0.5f) * (u - 0.5f));
      return v3(x, y, z - arch);
    });

    // Slanted yellow A-pillars framing windshield
    for (float side : {-1.0f, 1.0f}) {
      std::vector<V3> aPts = {
        v3(side * 0.83f, 0.74f, -0.87f),
        v3(side * 0.76f, 1.04f, -0.60f),
        v3(side * 0.67f, 1.34f, -0.32f)
      };
      auto smA = curve(aPts, 4);
      std::vector<float> rA(smA.size(), 0.024f);
      tube(m.stat, smA, rA, 8, matYellow, true);
    }

    // Crowned roof metal panel
    param(m.stat, Mid(), 14, 14, matYellow, [](float u, float v) {
      float z = flerp(-0.32f, 0.92f, v);
      float halfW = 0.66f;
      float x = (u - 0.5f) * 2.0f * halfW;
      float crownY = 1.345f + 0.025f * (1.0f - 4.0f * (u - 0.5f) * (u - 0.5f));
      return v3(x, crownY, z);
    });

    // Roof rain gutters / drip rails
    for (float side : {-0.665f, 0.665f}) {
      cyl(m.stat, Mt(v3(side, 1.345f, 0.30f)), 0.008f, -0.62f, 0.62f, matChrome, 8, true);
    }

    // Rear window (angled safety glass pane)
    param(m.stat, Mid(), 14, 12, matGlass, [](float u, float v) {
      float z = flerp(0.92f, 1.40f, v);
      float halfW = flerp(0.66f, 0.82f, v);
      float x = (u - 0.5f) * 2.0f * halfW;
      float y = flerp(1.340f, 0.765f, v);
      float arch = 0.030f * (1.0f - 4.0f * (u - 0.5f) * (u - 0.5f));
      return v3(x, y, z + arch);
    });

    // Slanted yellow C-pillars framing rear window
    for (float side : {-1.0f, 1.0f}) {
      std::vector<V3> cPts = {
        v3(side * 0.67f, 1.34f, 0.92f),
        v3(side * 0.77f, 1.05f, 1.16f),
        v3(side * 0.84f, 0.76f, 1.40f)
      };
      auto smC = curve(cPts, 4);
      std::vector<float> rC(smC.size(), 0.032f);
      tube(m.stat, smC, rC, 8, matYellow, true);
    }

    // Side windows (driver, front passenger, rear passenger windows)
    for (float side : {-1.0f, 1.0f}) {
      float xWin = side * 0.675f;
      // Front door window pane
      quad(m.stat,
           v3(xWin, 0.76f, -0.30f), v3(xWin, 0.76f, 0.08f),
           v3(xWin, 1.30f,  0.08f), v3(xWin, 1.30f, -0.30f), matGlass);
      // Rear door window pane
      quad(m.stat,
           v3(xWin, 0.76f,  0.12f), v3(xWin, 0.76f, 0.70f),
           v3(xWin, 1.30f,  0.70f), v3(xWin, 1.30f, 0.12f), matGlass);
      // Rear quarter window
      quad(m.stat,
           v3(xWin, 0.76f,  0.72f), v3(xWin, 0.76f, 0.90f),
           v3(xWin, 1.25f,  0.90f), v3(xWin, 1.30f, 0.72f), matGlass);

      // Matte black B-pillar divider
      box(m.stat, Mid(), v3(xWin, 1.04f, 0.10f), v3(0.015f, 0.28f, 0.025f), matBlackTrim);
      // Chrome window bottom beltline trim strip
      box(m.stat, Mid(), v3(xWin * 1.02f, 0.745f, 0.30f), v3(0.006f, 0.008f, 0.65f), matChrome);
    }

    // ------------------------------------------------------------------ 10. Iconic Taxi Roof Sign & Ad Rack
    // Chrome roof rack crossbars clamped to drip rails
    for (float zBar : {0.10f, 0.50f}) {
      cyl(m.stat, Mt(v3(0, 1.37f, zBar)) * Mrz(1.5707963f), 0.009f, -0.58f, 0.58f, matChrome, 12, true);
      for (float xFoot : {-0.56f, 0.56f}) {
        box(m.stat, Mid(), v3(xFoot, 1.355f, zBar), v3(0.025f, 0.018f, 0.025f), matBlackTrim);
      }
    }

    // Main illuminated Taxi Roof Sign ("Medallion Roof Topper")
    V3 signCenter = v3(0, 1.44f, 0.30f);
    // Aerodynamic white acrylic sign housing
    roundBox(m.stat, Mt(signCenter), v3(0, 0, 0), v3(0.26f, 0.065f, 0.125f), 0.025f, matBlackTrim, 3);
    // Glowing front and rear translucent panels (emits warm taxi sign glow)
    roundBox(m.stat, Mt(signCenter + v3(0, 0, -0.015f)), v3(0, 0, 0), v3(0.24f, 0.055f, 0.105f), 0.020f, matTaxiRoofEmit, 3);
    // Two amber off-duty indicator lamps on outer edges
    for (float side : {-0.265f, 0.265f}) {
      roundBox(m.stat, Mt(signCenter + v3(side, 0, 0)), v3(0, 0, 0), v3(0.015f, 0.040f, 0.050f), 0.008f, matAmber, 2);
    }

    // Rooftop advertising billboard display ("Visit NYC / Broadway" billboard)
    V3 adCenter = v3(0, 1.58f, 0.30f);
    // Black aluminum ad frame
    roundBox(m.stat, Mt(adCenter), v3(0, 0, 0), v3(0.14f, 0.075f, 0.36f), 0.012f, matBlackTrim, 3);
    // Slanted triangular ad panels (two sides facing left and right)
    for (float side : {-0.142f, 0.142f}) {
      box(m.stat, Mid(), v3(side, adCenter.y, adCenter.z), v3(0.002f, 0.065f, 0.34f), matRoofAd);
    }

    // ------------------------------------------------------------------ 11. Mirrors, Handles & Details
    // Aerodynamic side view mirrors (left & right front doors)
    for (float side : {-1.0f, 1.0f}) {
      V3 mPos = v3(side * 0.86f, 0.78f, -0.70f);
      // Support stalk from door sill
      cyl(m.stat, Mt(mPos + v3(side * -0.04f, -0.03f, 0)) * Mrz(side * 0.65f),
          0.012f, 0.0f, 0.06f, matBlackTrim, 8, true);
      // Aerodynamic painted mirror shell
      roundBox(m.stat, Mt(mPos) * Mry(side * -0.15f), v3(0, 0, 0), v3(0.042f, 0.038f, 0.065f), 0.015f, matYellow, 3);
      // Flat reflective chrome mirror glass facing rearwards
      quad(m.stat,
           mPos + v3(side * 0.035f, -0.030f, 0.055f),
           mPos + v3(side * -0.035f, -0.030f, 0.055f),
           mPos + v3(side * -0.035f,  0.030f, 0.055f),
           mPos + v3(side * 0.035f,  0.030f, 0.055f), matChrome);
    }

    // Chrome flush door handles (4 doors)
    for (float side : {-0.88f, 0.88f}) {
      for (float zHandle : {-0.42f, 0.52f}) {
        // Recessed handle pocket
        box(m.stat, Mid(), v3(side, 0.64f, zHandle), v3(0.005f, 0.018f, 0.055f), matBlackTrim);
        // Chrome pull bar
        roundBox(m.stat, Mt(v3(side * 1.01f, 0.64f, zHandle)), v3(0, 0, 0), v3(0.006f, 0.010f, 0.048f), 0.004f, matChrome, 2);
      }
    }

    // Windshield wiper arms resting on cowl
    for (float xWiper : {-0.42f, 0.12f}) {
      std::vector<V3> wPts = {
        v3(xWiper, 0.745f, -0.86f),
        v3(xWiper + 0.18f, 0.795f, -0.74f),
        v3(xWiper + 0.38f, 0.840f, -0.62f)
      };
      auto smW = curve(wPts, 3);
      std::vector<float> rW(smW.size(), 0.004f);
      tube(m.stat, smW, rW, 6, matBlackTrim, true);
    }

    // Rear radio dispatch antenna on right rear fender
    cyl(m.stat, Mt(v3(0.81f, 0.74f, 1.85f)), 0.0025f, 0.0f, 0.65f, matChrome, 8, true);
    cyl(m.stat, Mt(v3(0.81f, 0.73f, 1.85f)), 0.009f, 0.0f, 0.02f, matBlackTrim, 8, true);

    // ------------------------------------------------------------------ 12. Interior Details
    // Dark dashboard visible through windshield
    box(m.stat, Mid(), v3(0, 0.82f, -0.58f), v3(0.65f, 0.08f, 0.22f), matInterior);
    // Steering column and wheel on driver side (left)
    M34 Xwheel = Mt(v3(-0.35f, 0.90f, -0.48f)) * Mrx(0.45f);
    cyl(m.stat, Xwheel, 0.018f, -0.15f, 0.0f, matBlackTrim, 8, true); // column
    cyl(m.stat, Xwheel, 0.170f, -0.01f, 0.01f, matBlackTrim, 16, false); // wheel rim
    box(m.stat, Xwheel, v3(0, 0, 0), v3(0.16f, 0.015f, 0.015f), matBlackTrim); // spokes

    // Digital Red LED Taximeter mounted on center dash (glowing)
    box(m.stat, Mid(), v3(0.04f, 0.91f, -0.56f), v3(0.055f, 0.035f, 0.045f), matBlackTrim); // casing
    box(m.stat, Mid(), v3(0.04f, 0.91f, -0.51f), v3(0.042f, 0.022f, 0.002f), matMeter);     // glowing digits

    // Taxi partition screen (clear acrylic security barrier behind front seats)
    quad(m.stat,
         v3(-0.64f, 0.52f, 0.10f), v3( 0.64f, 0.52f, 0.10f),
         v3( 0.64f, 1.25f, 0.10f), v3(-0.64f, 1.25f, 0.10f), matGlass);

    // Front bucket seats
    for (float xSeat : {-0.32f, 0.32f}) {
      box(m.stat, Mid(), v3(xSeat, 0.48f, -0.22f), v3(0.24f, 0.10f, 0.22f), matInterior); // cushion
      box(m.stat, Mid(), v3(xSeat, 0.72f, -0.02f), v3(0.22f, 0.22f, 0.08f), matInterior); // backrest
      box(m.stat, Mid(), v3(xSeat, 0.98f, -0.02f), v3(0.12f, 0.07f, 0.06f), matInterior); // headrest
    }
    // Rear passenger bench seat
    box(m.stat, Mid(), v3(0, 0.48f, 0.62f), v3(0.64f, 0.10f, 0.26f), matInterior);
    box(m.stat, Mid(), v3(0, 0.74f, 0.90f), v3(0.64f, 0.24f, 0.08f), matInterior);

    // ------------------------------------------------------------------ 13. Lights
    // Main warm street lamp luminaire
    m.light({"key"});
    // Cool accent rim light from rear
    m.light({"rim"});
    // Note: The HDR sky dome is automatically registered as the environment light ("env")
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) {
    // Classic 3/4 automotive hero camera angle capturing front, side, and roof topper
    V3 pos = v3(3.20f, 1.25f, -3.65f);
    V3 tgt = v3(-0.15f, 0.65f, -0.35f);
    return Camera{pos, tgt, 33.0f, 0.005f, len(tgt - pos)};
  }

  float exposure(float) { return 1.35f; }

  void frame(float, ember::Frame& f) {
    // Key Light: warm streetlamp illumination matching the cast-iron lamp fixture
    f.lights[0] = ember::quadLight(v3(-1.50f, 3.65f, -2.60f),
                                   v3(1.20f, -0.40f, 0.0f),
                                   v3(0.0f, -0.40f, 1.20f),
                                   v3(42.0f, 34.0f, 20.0f));

    // Rim Light: cool evening accent light from high-rear-right
    f.lights[1] = ember::quadLight(v3(3.2f, 3.8f, 3.2f),
                                   v3(-1.4f, 0.0f, -1.4f),
                                   v3(0.8f, -1.2f, 0.8f),
                                   v3(14.0f, 16.0f, 22.0f));

    // Post-processing: subtle cinematic bloom and warm grade
    f.look.bloom = 0.05f;
    f.look.grain = 0.006f;
    f.look.grade = v3(1.02f, 1.00f, 0.98f);
  }
};

int main(int c, char** v) { return ember::run<TaxiScene>(c, v); }
