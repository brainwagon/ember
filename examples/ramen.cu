// ramen.cu - A bowl of ramen with two halves of hard-boiled eggs, chopsticks, and a bamboo mat.
//
// Demonstrates:
// - Lathe-turned ceramic donburi bowl using revolve()
// - Multi-element food modeling: glossy broth, curved ramen noodles, ajitama egg halves with rich yolks
// - Nori seaweed sheet, savory chashu pork, and fresh chopped scallion rings
// - Slatted bamboo placemat and tapered wooden chopsticks on a ceramic hashioki rest
// - Warm restaurant lighting with dual soft area quad lights and depth of field
//
//   bin/ember-build examples/ramen.cu -o out/ramen
//   out/ramen --still 0 --size 1280x720 --spp 128 --out out/ramen.png
#include <ember/run.h>

namespace {

// Helper: Catmull-Rom spline through control points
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

// Add a single hard-boiled egg half (half ellipsoid white + golden yolk dome)
void addEggHalf(Mesh& m, const M34& X, int matWhite, int matYolk) {
  // 1. Egg white dome: half ellipsoid (rx ~ 17mm, rz ~ 22mm, ry ~ 14mm)
  // u in [0, 1] (angle 0..2*PI), v in [0, 1] (0 at flat cut face, 1 at bottom apex)
  const float rx = 0.017f, rz = 0.022f, ry = 0.014f;
  param(m, X, 28, 14, matWhite, [=](float u, float v) {
    float th = u * 6.2831853f;
    float ph = v * 1.5707963f; // 0 to PI/2
    // slight egg taper along z: narrower towards +z
    float taper = 1.0f - 0.15f * sinf(th);
    float x = rx * cosf(th) * cosf(ph) * taper;
    float z = rz * sinf(th) * cosf(ph);
    float y = -ry * sinf(ph); // under the flat cut face
    return v3(x, y, z);
  });

  // 2. Flat cut face of the egg white: oval ring surrounding the central yolk
  const float yk_r = 0.0105f; // yolk radius
  const int nRadial = 28;
  for (int i = 0; i < nRadial; i++) {
    float th0 = i * 6.2831853f / nRadial, th1 = (i + 1) * 6.2831853f / nRadial;
    float tap0 = 1.0f - 0.15f * sinf(th0), tap1 = 1.0f - 0.15f * sinf(th1);
    V3 w0 = v3(rx * cosf(th0) * tap0, 0.0f, rz * sinf(th0));
    V3 w1 = v3(rx * cosf(th1) * tap1, 0.0f, rz * sinf(th1));
    V3 y0 = v3(yk_r * cosf(th0), 0.0f, yk_r * sinf(th0) * 1.15f);
    V3 y1 = v3(yk_r * cosf(th1), 0.0f, yk_r * sinf(th1) * 1.15f);
    tri(m, xfP(X, w0), xfP(X, w1), xfP(X, y1), matWhite);
    tri(m, xfP(X, w0), xfP(X, y1), xfP(X, y0), matWhite);
  }

  // 3. Golden yolk dome (slightly rising above the cut plane)
  param(m, X, 20, 10, matYolk, [=](float u, float v) {
    float th = u * 6.2831853f;
    float ph = (1.0f - v) * 1.5707963f; // dome curving upward
    float x = yk_r * cosf(th) * cosf(ph);
    float z = yk_r * 1.15f * sinf(th) * cosf(ph);
    float y = 0.0055f * sinf(ph); // 5.5mm dome height
    return v3(x, y, z);
  });
}

// Add a chopped scallion / green onion ring
void addScallionRing(Mesh& m, V3 pos, float angleY, int mat) {
  M34 X = Mt(pos) * Mry(angleY);
  const float r = 0.0045f, h = 0.0025f;
  // outer and inner ring walls
  cyl(m, X, r, 0.0f, h, mat, 14, false);
  cyl(m, X, r - 0.0010f, 0.0f, h, mat, 14, false);
  // top and bottom lips
  for (int i = 0; i < 14; i++) {
    float a0 = i * 6.2831853f / 14, a1 = (i + 1) * 6.2831853f / 14;
    V3 o0 = v3(r * cosf(a0), h, r * sinf(a0)), o1 = v3(r * cosf(a1), h, r * sinf(a1));
    V3 i0 = v3((r - 0.001f) * cosf(a0), h, (r - 0.001f) * sinf(a0));
    V3 i1 = v3((r - 0.001f) * cosf(a1), h, (r - 0.001f) * sinf(a1));
    tri(m, xfP(X, o0), xfP(X, o1), xfP(X, i1), mat);
    tri(m, xfP(X, o0), xfP(X, i1), xfP(X, i0), mat);
  }
}

} // namespace

struct RamenScene {
  static constexpr float fps = 24, duration = 1;

  void options(ember::Cli& cli) {
    cli.args.maxDepth = 6; // realistic bounces through clear translucent broth reflections
  }

  void build(Model& m) {
    // ------------------------------------------------------------------ Materials
    // Table: dark warm walnut wood
    int matTable = m.add("table", M_DIFFUSE, v3(0.18f, 0.12f, 0.08f), 0.4f);

    // Bamboo placemat: natural golden straw tone with gentle gloss
    int matBamboo = m.add("bamboo", M_PLASTIC, v3(0.72f, 0.56f, 0.34f), 0.32f);
    int matString = m.add("string", M_DIFFUSE, v3(0.85f, 0.82f, 0.74f), 0.7f);

    // Donburi bowl: glossy Japanese indigo ceramic
    int matBowl = m.add("bowl", M_PLASTIC, v3(0.06f, 0.07f, 0.09f), 0.08f);

    // Ramen broth: clear, translucent golden-amber shoyu broth (M_THIN transmits with amber tint)
    int matBroth = m.add("broth", M_THIN, v3(0), 0.0f, P_NONE, v3(0.84f, 0.64f, 0.26f));

    // Noodles: golden wheat ramen noodles
    int matNoodle = m.add("noodle", M_PLASTIC, v3(0.92f, 0.76f, 0.46f), 0.26f);

    // Hard-boiled eggs (Ajitama)
    int matEggWhite = m.add("egg_white", M_PLASTIC, v3(0.94f, 0.92f, 0.88f), 0.18f);
    int matEggYolk  = m.add("egg_yolk",  M_PLASTIC, v3(0.98f, 0.50f, 0.04f), 0.12f);

    // Nori sheet (crisp dried seaweed)
    int matNori = m.add("nori", M_VELVET, v3(0.035f, 0.055f, 0.030f));

    // Chashu pork slice
    int matChashu = m.add("chashu", M_PLASTIC, v3(0.64f, 0.40f, 0.30f), 0.30f);
    int matFat    = m.add("fat",    M_PLASTIC, v3(0.88f, 0.82f, 0.74f), 0.25f);

    // Scallions / green onions
    int matScallion = m.add("scallion", M_PLASTIC, v3(0.14f, 0.65f, 0.16f), 0.22f);

    // Chopsticks: dark lacquered wood
    int matChopsticks = m.add("chopsticks", M_PLASTIC, v3(0.24f, 0.12f, 0.07f), 0.12f);
    // Hashioki rest: pale celadon glazed ceramic
    int matHashioki   = m.add("hashioki",   M_PLASTIC, v3(0.76f, 0.86f, 0.82f), 0.06f);

    // ------------------------------------------------------------------ Table
    box(m.stat, Mid(), v3(0, -0.02f, 0), v3(0.50f, 0.02f, 0.50f), matTable);

    // ------------------------------------------------------------------ Bamboo Mat
    // 38 parallel bamboo slats running along x (-0.16 to +0.16 m), spaced along z
    const int nSlats = 38;
    const float slatZ0 = -0.125f, slatSpacing = 0.0068f, slatR = 0.0028f;
    for (int i = 0; i < nSlats; i++) {
      float z = slatZ0 + i * slatSpacing;
      M34 X = Mt(v3(0, slatR, z)) * Mrz(1.5707963f);
      cyl(m.stat, X, slatR, -0.16f, 0.16f, matBamboo, 12, true);
    }
    // Woven string ties binding the slats across z (at x = -0.12m and x = +0.12m)
    for (float xTie : {-0.125f, 0.125f}) {
      box(m.stat, Mid(), v3(xTie, slatR * 2.05f, 0.001f), v3(0.0015f, 0.0004f, nSlats * slatSpacing * 0.51f), matString);
    }

    // ------------------------------------------------------------------ Ramen Bowl
    // Traditional deep donburi bowl (revolve)
    const V3 bowlCenter = v3(-0.025f, 0.0056f, -0.015f);
    {
      std::vector<float> r, y;
      // Foot ring
      r.push_back(0.040f); y.push_back(0.000f);
      r.push_back(0.040f); y.push_back(0.011f);
      // Flared outer curve
      for (int i = 0; i <= 24; i++) {
        float s = (float)i / 24;
        r.push_back(0.040f + 0.064f * powf(s, 0.72f));
        y.push_back(0.011f + 0.082f * s);
      }
      // Rounded lip
      r.push_back(0.105f); y.push_back(0.095f);
      r.push_back(0.101f); y.push_back(0.095f);
      // Inside bowl curve down to bottom
      for (int i = 24; i >= 0; i--) {
        float s = (float)i / 24;
        r.push_back(0.034f + 0.067f * powf(s, 0.78f));
        y.push_back(0.019f + 0.074f * s);
      }
      r.push_back(0.000f); y.push_back(0.019f);
      revolve(m.stat, Mt(bowlCenter), 64, r, y, matBowl);
    }

    // ------------------------------------------------------------------ Broth (Soup)
    // Clear, glistening broth surface inside the bowl at height 0.070m
    const float brothLocalY = 0.070f;
    revolve(m.stat, Mt(bowlCenter + v3(0, brothLocalY, 0)), 48, {0.088f, 0.0f}, {0.0f, 0.0f}, matBroth);

    // ------------------------------------------------------------------ Noodles
    // Tangled strands of ramen noodles swirling through the soup; visible through the clear broth
    for (int strand = 0; strand < 18; strand++) {
      float aBase = strand * 0.38f;
      float rBase = 0.022f + 0.048f * ((strand % 6) / 5.0f);
      std::vector<V3> pts;
      for (int k = 0; k < 14; k++) {
        float ang = aBase + k * 0.32f;
        float rad = rBase + 0.010f * sinf(k * 1.3f + strand);
        // Deeper strands visible under the clear soup, surfacing strands breaking through
        float depthOffset = ((strand % 3) == 0) ? -0.010f : -0.003f;
        float ny = brothLocalY + depthOffset + 0.006f * sinf(k * 1.4f + strand * 0.8f);
        pts.push_back(bowlCenter + v3(rad * cosf(ang), ny, rad * sinf(ang)));
      }
      auto sm = curve(pts, 4);
      std::vector<float> nRad(sm.size(), 0.0013f);
      tube(m.stat, sm, nRad, 8, matNoodle, false);
    }

    // ------------------------------------------------------------------ Two Halves of Hard-Boiled Eggs
    // Half 1: Nestled in broth and noodles on the left, angled towards the camera
    {
      M34 X1 = Mt(bowlCenter + v3(-0.038f, brothLocalY + 0.003f, 0.005f))
             * Mry(0.40f)
             * Mrx(0.35f)
             * Mrz(-0.15f);
      addEggHalf(m.stat, X1, matEggWhite, matEggYolk);
    }

    // Half 2: Resting alongside on the right, slightly turned for a natural pairing
    {
      M34 X2 = Mt(bowlCenter + v3(-0.008f, brothLocalY + 0.004f, 0.035f))
             * Mry(-0.65f)
             * Mrx(0.38f)
             * Mrz(0.12f);
      addEggHalf(m.stat, X2, matEggWhite, matEggYolk);
    }

    // ------------------------------------------------------------------ Chashu Pork Slices
    // Tender rolled braised pork belly slices resting across the bowl
    for (int k = 0; k < 2; k++) {
      M34 Xc = Mt(bowlCenter + v3(0.035f + k * 0.012f, brothLocalY + 0.002f + k * 0.003f, -0.020f - k * 0.022f))
             * Mry(0.8f + k * 0.5f)
             * Mrx(0.25f);
      // Main pork meat slice
      cyl(m.stat, Xc, 0.030f, 0.0f, 0.004f, matChashu, 24, true);
      // Savory fat ribbon ring around circumference
      cyl(m.stat, Xc, 0.028f, 0.0005f, 0.0042f, matFat, 24, true);
    }

    // ------------------------------------------------------------------ Nori Sheet
    // Crisp dark seaweed sheet standing upright against the back rim
    {
      M34 Xn = Mt(bowlCenter + v3(-0.035f, brothLocalY + 0.018f, -0.065f))
             * Mry(-0.35f)
             * Mrx(0.42f);
      box(m.stat, Xn, v3(0, 0.032f, 0), v3(0.028f, 0.036f, 0.0008f), matNori);
    }

    // ------------------------------------------------------------------ Scallions (Negi)
    // Fresh green onion rings scattered across the broth
    float scPos[10][2] = {
      {0.020f, 0.025f}, {0.030f, 0.015f}, {0.015f, 0.035f},
      {0.005f, -0.020f}, {-0.015f, -0.032f}, {0.025f, -0.005f},
      {-0.045f, 0.045f}, {0.040f, 0.038f}, {-0.010f, 0.055f},
      {0.035f, -0.035f}
    };
    for (int i = 0; i < 10; i++) {
      addScallionRing(m.stat, bowlCenter + v3(scPos[i][0], brothLocalY + 0.0015f, scPos[i][1]), i * 0.7f, matScallion);
    }

    // ------------------------------------------------------------------ Hashioki & Chopsticks
    // Ceramic chopstick rest beside the bowl on the bamboo mat
    const V3 restPos = v3(0.125f, 0.0056f, 0.020f);
    roundBox(m.stat, Mt(restPos), v3(0, 0.005f, 0), v3(0.012f, 0.005f, 0.024f), 0.0035f, matHashioki);

    // Pair of tapered wooden chopsticks resting on the hashioki
    for (int k = 0; k < 2; k++) {
      float xOffset = 0.120f + k * 0.011f;
      // Chopstick points: from thick square handle (z = -0.09) over hashioki to thin tip (z = +0.13)
      std::vector<V3> cPts = {
        v3(xOffset, 0.009f, -0.095f),
        v3(xOffset, 0.014f, 0.020f), // elevated on rest
        v3(xOffset, 0.006f, 0.130f)  // tip touching mat
      };
      auto csm = curve(cPts, 6);
      std::vector<float> cRad;
      for (size_t i = 0; i < csm.size(); i++) {
        float s = (float)i / (csm.size() - 1);
        cRad.push_back(0.0032f * (1.0f - s * 0.55f)); // tapers from 3.2mm to 1.4mm radius
      }
      tube(m.stat, csm, cRad, 12, matChopsticks, true);
    }

    // ------------------------------------------------------------------ Lights
    // Main key light: soft overhead-left warm rectangular area light
    m.light({"key"});
    // Accent rim light: subtle backlight from behind to highlight the broth and bowl rim
    m.light({"rim"});
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) {
    // 3/4 appetizing close-up food photography angle
    V3 pos = v3(0.025f, 0.235f, 0.255f);
    V3 tgt = v3(-0.015f, 0.072f, -0.005f); // focus on the ramen eggs & noodles
    return Camera{pos, tgt, 33.0f, 0.0035f, len(tgt - pos)};
  }

  float exposure(float) { return 1.45f; }

  void frame(float, ember::Frame& f) {
    // Key light: warm overhead softbox illumination
    f.lights[0] = ember::quadLight(v3(-0.25f, 0.42f, 0.12f), v3(0.24f, 0, 0), v3(0, -0.08f, 0.24f), v3(16.0f, 13.5f, 10.5f));
    // Rim light: soft cool-white accent light from the rear
    f.lights[1] = ember::quadLight(v3(0.08f, 0.32f, -0.26f), v3(0.20f, 0, 0), v3(0, -0.12f, 0.18f), v3(7.5f, 8.0f, 9.5f));

    // Warm aesthetic finish with subtle bloom
    f.look.bloom = 0.06f;
    f.look.grain = 0.008f;
    f.look.grade = v3(1.03f, 1.01f, 0.98f); // slight warm cast
  }
};

int main(int c, char** v) { return ember::run<RamenScene>(c, v); }
