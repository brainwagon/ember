// highball.cu - Sunlit highball glass of ice water with a red-and-white striped paper straw,
//               tropical paper cocktail umbrella, condensation droplets, and real refractive caustics.
//
// Features:
// - Optically accurate nested dielectric boundaries (air/glass, glass/water, air/water meniscus)
//   so light refracts cleanly through the heavy-bottomed crystal tumbler, bending the submerged straw
//   and focusing bright physically-traced refractive caustics onto the sunlit travertine tabletop
// - Five organically sculpted, partially melted refractive ice cubes with trapped micro-bubbles
// - Condensation water droplets clinging to the chilled outer glass wall
// - Hollow vintage red-and-white spiral-striped paper straw (custom P_STRAW pattern)
// - Pleated 12-ribbed translucent tropical paper cocktail umbrella (M_TRANSLUCENT + P_UMBRELLA)
//   with bamboo toothpick stem, wooden finial, paper slider collar, and delicate inner ribs
// - Bright Mediterranean summer HDRI sky dome with sun positioned to cast vivid caustics across the table
//
//   bin/ember-build examples/highball.cu -o out/highball
//   out/highball --still 0 --size 1280x720 --spp 128 --out out/highball.png
#include <ember/run.h>
#include <filesystem>
#include <cmath>
#include <vector>

enum HighballPattern {
  P_STRAW = P_SCENE,
  P_UMBRELLA,
  P_BAMBOO_STICK,
  P_TABLE_STONE,
  P_WATER_TOP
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

// ------------------------------------------------------------------ Summer Sunlight HDRI Sky Dome
constexpr int SKY_W = 1024, SKY_H = 512;
// Bright golden summer sun on left-back (~39 deg elevation) casting compact, blazing refractive caustics right beside the glass!
inline V3 sunDir() { return norm(v3(-0.75f, 0.63f, -0.20f)); }

void writeSummerSky(const char* path) {
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunDir();
  // 7.2 deg sun core + warm solar aureole: casts clear sunlit shadows AND focuses vivid, well-converged
  // physically-traced glass & water caustics onto the travertine table at 64-128 spp!
  const float cosSun  = cosf(7.2f * PI / 180.0f);
  const float cosHalo = cosf(14.0f * PI / 180.0f);
  for (int y = 0; y < SKY_H; y++) {
    for (int x = 0; x < SKY_W; x++) {
      float th = (y + 0.5f) / SKY_H * PI;
      float ph = ((x + 0.5f) / SKY_W - 0.5f) * 2.0f * PI;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));
      V3 c;
      if (d.y > 0) {
        // Rich Mediterranean summer blue sky (deeper sky blue keeps shadows cool & lets golden caustics pop!)
        V3 horizon = v3(0.46f, 0.62f, 0.80f);
        V3 zenith  = v3(0.08f, 0.24f, 0.68f);
        c = lerp(horizon, zenith, powf(d.y, 0.50f));
        // Soft fluffy sunlit summer clouds for crisp reflections on the crystal glass
        float cl1 = sinf(ph * 3.0f + 0.5f) * sinf(d.y * 8.0f + ph * 1.2f) * 0.5f + 0.5f;
        float cl2 = cosf(ph * 6.0f - 1.3f) * sinf(d.y * 15.0f - ph * 1.8f) * 0.5f + 0.5f;
        float cm  = smooth(0.56f, 0.88f, cl1 * 0.65f + cl2 * 0.35f) * smooth(0.06f, 0.42f, d.y);
        c = lerp(c, v3(0.95f, 0.94f, 0.90f), cm * 0.68f);
        // Warm bright solar aureole + golden sun disc
        float ds = dot(d, sd);
        if (ds > cosHalo) c = c + v3(20.0f, 16.5f, 11.5f) * powf(smooth(cosHalo, cosSun, ds), 1.5f);
        if (ds > cosSun)  c = v3(130.0f, 114.0f, 84.0f);
      } else {
        // Shimmering coastal blue-turquoise pool/sea bokeh near horizon transitioning to warm terrace bounce
        float seaBand = smooth(-0.22f, -0.02f, d.y);
        V3 seaCol = lerp(v3(0.08f, 0.36f, 0.50f), v3(0.18f, 0.56f, 0.68f), 0.5f + 0.5f * sinf(ph * 18.0f + d.y * 40.0f));
        V3 gndCol = lerp(v3(0.32f, 0.28f, 0.22f), v3(0.14f, 0.12f, 0.10f), -d.y);
        c = lerp(gndCol, seaCol, seaBand * 0.85f);
      }
      for (int k = 0; k < 3; k++) px[((size_t)y * SKY_W + x) * 3 + k] = (&c.x)[k];
    }
  }
  if (!ember::writeEXR(path, px.data(), SKY_W, SKY_H)) exit(1);
}

// ------------------------------------------------------------------ Geometry Helpers

// Partially melted, pillowed organic ice cube (closed outward-wound M_GLASS solid!)
void addIceCube(Mesh& m, const M34& X, V3 h, float seed, int mat) {
  auto Pice = [=](float u, float v) {
    float th = u * 6.2831853f;
    float ph = (v - 0.5f) * PI;
    float cp = cosf(ph), sp = sinf(ph);
    float e = 0.28f; // soft melted rounded-cube superquadric
    float bx = h.x * sgnpow(cp, e) * sgnpow(cosf(th), e);
    float by = h.y * sgnpow(sp, e);
    float bz = -h.z * sgnpow(cp, e) * sgnpow(sinf(th), e);
    // Gentle organic melt dimples & undulations (keeps closed watertight manifold)
    float melt = 1.0f + 0.045f * sinf(th * 3.0f + seed) * cosf(ph * 2.0f + seed * 0.7f)
                      + 0.025f * cosf(th * 5.0f - ph * 3.0f + seed * 1.3f);
    return v3(bx * melt, by * melt, bz * melt);
  };
  param(m, X, 26, 16, mat, Pice, facesIn(Pice, 0.12f, 0.5f, v3(1, 0, 0)));
}

// Hollow diagonal-striped paper drinking straw built along local Y from y = 0 to y = length
// UVs: s.u = angle around straw [0, 1], s.v = length along straw [0, 1] -> crisp helical stripes in P_STRAW!
void addPaperStraw(Mesh& m, const M34& X, float length, float rOut, float wallT, int mat) {
  float rIn = rOut - wallT;
  // Outer wall (u=angle, v=height)
  param(m, X, 28, 32, mat, [=](float u, float v) {
    float th = u * 6.2831853f;
    return v3(rOut * cosf(th), v * length, -rOut * sinf(th));
  });
  // Inner wall near top opening (visible down inside the hollow paper straw)
  param(m, X, 24, 12, mat, [=](float u, float v) {
    float th = u * 6.2831853f;
    float y = flerp(length * 0.55f, length, v);
    return v3(rIn * cosf(th), y, -rIn * sinf(th));
  }, true);
  // Top & bottom annular rims
  for (int end = 0; end < 2; end++) {
    float y = end ? length : 0.0f;
    param(m, X, 24, 2, mat, [=](float u, float v) {
      float th = u * 6.2831853f;
      float r = flerp(rIn, rOut, v);
      return v3(r * cosf(th), y, -r * sinf(th));
    }, end == 0);
  }
}

// Classic folded 12-ribbed tropical paper cocktail umbrella (parasol) built in local frame:
// Stem runs along local Y from y = 0 (bottom tip inside drink) to y = stemLen (wooden finial top)
void addCocktailUmbrella(Mesh& m, const M34& X, int matStick, int matPaper, int matCollar) {
  const float stemLen = 0.132f;
  const float canopyTopY = 0.126f;
  const float canopyR    = 0.046f;
  const float canopyDrop = 0.017f;
  const float runnerY    = 0.098f;
  const int   nRibs      = 12;

  // 1. Slim bamboo toothpick stem with classic decorative turned grooves near the lower-middle
  std::vector<float> rs = {0.0002f, 0.00115f, 0.00115f, 0.0009f, 0.00118f, 0.00118f, 0.0019f, 0.0015f, 0.0000f};
  std::vector<float> ys = {0.000f,  0.008f,   0.045f,   0.048f,  0.051f,   canopyTopY, canopyTopY + 0.002f, stemLen - 0.001f, stemLen};
  revolve(m, X, 12, rs, ys, matStick);

  // 2. Small white paper runner collar sliding on the stem (where the wooden struts attach)
  cyl(m, X * Mt(v3(0, runnerY, 0)), 0.0024f, -0.0035f, 0.0035f, matCollar, 12, true);

  // 3. 12 delicate bamboo ribs & diagonal stretchers visible beneath the translucent paper canopy
  for (int i = 0; i < nRibs; i++) {
    float a = i * 6.2831853f / nRibs;
    float ca = cosf(a), sa = -sinf(a);
    // Main rib along underside of canopy from apex to rim
    V3 pApex = xfP(X, v3(0.002f * ca, canopyTopY - 0.0012f, 0.002f * sa));
    V3 pMid  = xfP(X, v3(canopyR * 0.55f * ca, canopyTopY - canopyDrop * 0.42f - 0.0010f, canopyR * 0.55f * sa));
    V3 pRim  = xfP(X, v3(canopyR * 0.98f * ca, canopyTopY - canopyDrop - 0.0008f, canopyR * 0.98f * sa));
    std::vector<V3> ribPts = {pApex, pMid, pRim};
    std::vector<float> ribRad = {0.00055f, 0.00055f, 0.00045f};
    tube(m, ribPts, ribRad, 5, matStick, true);
    // Diagonal bamboo stretcher from runner collar up to mid-rib
    V3 pRun = xfP(X, v3(0.0020f * ca, runnerY, 0.0020f * sa));
    std::vector<V3> stPts = {pRun, pMid};
    std::vector<float> stRad = {0.00045f, 0.00045f};
    tube(m, stPts, stRad, 5, matStick, true);
  }

  // 4. Pleated 12-panel octagonal-scalloped translucent paper canopy!
  // UVs: u = angle [0,1] across 12 panels, v = radial [0,1] from apex to scalloped edge
  param(m, X, nRibs * 6, 14, matPaper, [=](float u, float v) {
    float th = u * 6.2831853f;
    // Panel phase in [0, 1] between adjacent ribs
    float pf = fract(u * nRibs);
    float midSag = 4.0f * pf * (1.0f - pf); // 0 at ribs, 1 halfway between ribs
    // Subtle straight-chord polygonization + gentle scalloped edge between ribs
    float chord = 1.0f - 0.036f * midSag;
    float r = canopyR * v * chord;
    // Gentle umbrella dome profile + delicate pleated crease dip between ribs
    float domeY = canopyTopY - canopyDrop * (0.45f * v + 0.55f * v * v);
    float pleatY = -0.0014f * midSag * v;
    return v3(r * cosf(th), domeY + pleatY, -r * sinf(th));
  });
}

} // namespace

// ------------------------------------------------------------------ Device Shaders
struct HighballDevice {
  static __device__ __forceinline__ void pattern(int id, const Mat& M, int, Surf& s, bool, const M34&, float) {
    V3 p = s.po;
    if (id == P_STRAW) {
      // Classic red-and-white diagonal helical barber-pole paper straw
      // s.u is angle [0,1], s.v is position along straw [0,1]
      float helix = fract(s.u * 2.0f + s.v * 9.5f);
      float redMask = smooth(0.46f, 0.50f, helix) * smooth(0.96f, 0.92f, helix);
      // Subtle spiral paper overlap seam crease
      float seam = smooth(0.03f, 0.0f, fminf(helix, 1.0f - helix));
      float paper = fbm(p * 360.0f, 3);
      V3 whitePaper = lerp(v3(0.86f, 0.83f, 0.77f), v3(0.94f, 0.92f, 0.87f), paper);
      V3 redStripe  = lerp(v3(0.70f, 0.045f, 0.038f), v3(0.84f, 0.080f, 0.062f), paper);
      s.alb = lerp(whitePaper, redStripe, redMask) * (1.0f - 0.14f * seam);
      s.rough = 0.64f + 0.12f * paper;
    } else if (id == P_UMBRELLA) {
      // Vibrant tropical cocktail umbrella paper (M_TRANSLUCENT: sets both reflective alb and backlit trans!)
      float panel = floorf(s.u * 12.0f);
      int pi = ((int)panel) % 12;
      float pf = fract(s.u * 12.0f);
      float ribCrease = smooth(0.055f, 0.0f, fminf(pf, 1.0f - pf));
      float paperFib = fbm(p * 420.0f, 3);

      // Classic alternating tropical coral-pink, sunny mango-yellow, and ocean-turquoise panels
      V3 baseCol;
      if (pi % 3 == 0)      baseCol = v3(0.92f, 0.20f, 0.30f); // vibrant tropical coral-pink
      else if (pi % 3 == 1) baseCol = v3(0.96f, 0.68f, 0.08f); // sunny mango-gold
      else                  baseCol = v3(0.08f, 0.68f, 0.72f); // bright Caribbean turquoise

      // Delicate white tropical petal/band trim near outer edge and subtle geometric ring
      float outerBand = smooth(0.84f, 0.87f, s.v) * smooth(0.95f, 0.92f, s.v);
      float dotDist = sqrtf((pf - 0.5f) * (pf - 0.5f) + (s.v - 0.58f) * (s.v - 0.58f) * 3.0f);
      float floralDot = smooth(0.16f, 0.10f, dotDist);
      V3 col = lerp(baseCol, v3(0.95f, 0.93f, 0.88f), fmaxf(outerBand * 0.85f, floralDot * 0.85f));
      col = col * (0.90f + 0.18f * paperFib) * (1.0f - 0.25f * ribCrease);

      s.alb   = col * 0.58f; // diffuse front reflection
      s.trans = col * 0.40f; // warm glowing backlit paper transmission!
    } else if (id == P_BAMBOO_STICK) {
      float grain = fbm(v3(p.x * 200.0f, p.y * 40.0f, p.z * 200.0f), 2);
      s.alb = lerp(v3(0.56f, 0.42f, 0.22f), v3(0.76f, 0.62f, 0.38f), grain);
      s.rough = 0.55f;
    } else if (id == P_TABLE_STONE) {
      // Sun-warmed travertine stone patio tabletop (rich warm mid-tone makes bright golden caustics glow dramatically!)
      float n1 = fbm(v3(p.x * 7.5f, 0.2f, p.z * 14.0f), 4);
      float n2 = fbm(v3(p.x * 32.0f, 1.3f, p.z * 55.0f), 3);
      float pore = smooth(0.76f, 0.88f, vnoise(p * 110.0f));
      float vein = smooth(0.44f, 0.52f, sinf(p.z * 22.0f + n1 * 5.0f) * 0.5f + 0.5f);
      // Subtle travertine patio tile joint
      float tx = fabsf(fract((p.x + 0.22f) / 0.34f) - 0.5f);
      float tz = fabsf(fract((p.z + 0.14f) / 0.34f) - 0.5f);
      float grout = fmaxf(smooth(0.008f, 0.003f, tx), smooth(0.008f, 0.003f, tz));
      V3 cream = v3(0.44f, 0.38f, 0.30f);
      V3 warm  = v3(0.32f, 0.27f, 0.21f);
      V3 col = lerp(warm, cream, n1 * 0.65f + n2 * 0.35f);
      col = lerp(col, v3(0.24f, 0.20f, 0.15f), vein * 0.20f + pore * 0.26f + grout * 0.45f);
      s.alb = col;
      s.rough = 0.26f + 0.20f * pore + 0.14f * grout;
      s.n = norm(s.n + v3((n2 - 0.5f) * 0.020f, 0.0f, (vnoise(p * 90.0f) - 0.5f) * 0.020f));
    } else if (id == P_WATER_TOP) {
      // Gentle micro-ripples on top of the chilled water around the floating ice cubes
      float r1 = fbm(v3(p.x * 85.0f, 0.5f, p.z * 85.0f), 2);
      float r2 = fbm(v3(p.x * 85.0f + 4.3f, 1.2f, p.z * 85.0f + 2.7f), 2);
      s.n = norm(s.n + v3((r1 - 0.5f) * 0.035f, 0.0f, (r2 - 0.5f) * 0.035f));
    }
  }
};

struct HighballScene : HighballDevice {
  static constexpr float fps = 24, duration = 1;

  void options(ember::Cli& cli) {
    // Allow plenty of bounces so refractive caustic paths (table -> glass -> water -> ice -> glass -> sun) complete cleanly
    cli.args.maxDepth = 5;
  }

  void build(Model& m) {
    // ------------------------------------------------------------------ Summer Sunlight HDRI Sky Dome
    std::filesystem::create_directories("out");
    writeSummerSky("out/highball_sky.exr");
    m.envMap("out/highball_sky.exr", 1.0f, 0.0f);

    // ------------------------------------------------------------------ Materials
    // Sun-warmed cream travertine stone tabletop (light neutral surface makes glass/water caustics glow!)
    int matTable = m.add("travertine", M_PLASTIC, v3(0.54f, 0.49f, 0.42f), 0.38f, P_TABLE_STONE);

    // Crystal clear soda-lime glass (Air <-> Glass, IOR 1.50; subtle aquamarine glass tint on thick base/edges)
    int matGlass = m.add("glass", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.968f, 0.992f, 0.985f), v3(0), 0, 1.50f);

    // Submerged Glass <-> Water dielectric interface (relative IOR = n_glass / n_water = 1.50 / 1.333 = 1.125)
    int matGlassWater = m.add("glass_water", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.988f, 0.996f, 0.995f), v3(0), 0, 1.125f);

    // Chilled clear water top meniscus & condensation droplets (Air <-> Water, IOR 1.333)
    int matWaterTop = m.add("water_top", M_GLASS, v3(1), 0.0f, P_WATER_TOP, v3(0.982f, 0.996f, 1.000f), v3(0), 0, 1.333f);
    int matDrop     = m.add("condensation", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.985f, 0.996f, 1.000f), v3(0), 0, 1.333f);

    // Crystal-clear ice cubes (IOR 1.31) & trapped micro air bubbles (hollow air pockets inside ice/water)
    int matIce    = m.add("ice", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.955f, 0.985f, 1.000f), v3(0), 0, 1.31f);
    int matBubble = m.add("bubble", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.99f, 0.995f, 1.0f), v3(0), 0, 0.76f); // air-in-water/ice!

    // Red-and-white spiral striped paper straw
    int matStraw = m.add("paper_straw", M_PLASTIC, v3(0.90f, 0.88f, 0.82f), 0.65f, P_STRAW);

    // Tropical cocktail umbrella (translucent glowing paper + bamboo stem & ribs + paper collar)
    int matUmbPaper  = m.add("umbrella_paper", M_TRANSLUCENT, v3(0.55f, 0.25f, 0.25f), 0.6f, P_UMBRELLA, v3(0.40f, 0.20f, 0.20f));
    int matUmbStick  = m.add("umbrella_stick", M_PLASTIC, v3(0.66f, 0.52f, 0.30f), 0.55f, P_BAMBOO_STICK);
    int matUmbCollar = m.add("umbrella_collar", M_DIFFUSE, v3(0.90f, 0.88f, 0.84f), 0.8f);

    // ------------------------------------------------------------------ 1. Sunlit Travertine Tabletop
    // Wide patio table slab with subtle beveled edge so there is clean sunlit ground for the long caustic projection
    roundBox(m.stat, Mid(), v3(0.06f, -0.025f, 0.0f), v3(0.85f, 0.025f, 0.65f), 0.008f, matTable, 3);

    // ------------------------------------------------------------------ 2. Heavy-Base Highball Glass & Water
    // Centered slightly left-of-center so the bright sunlight from the left casts long caustics across the right table!
    const V3 gc = v3(-0.045f, 0.0002f, -0.005f);
    const float H_glass = 0.156f;
    const float H_base  = 0.020f; // thick 2.0cm crystal sham base
    const float H_water = 0.128f; // filled high with chilled water
    const float rBotOut = 0.0335f, rTopOut = 0.0378f;
    const float wallT   = 0.0032f;

    auto rOutAt = [&](float y) { return flerp(rBotOut, rTopOut, clampf(y / H_glass, 0.0f, 1.0f)); };
    auto rInAt  = [&](float y) { return rOutAt(y) - wallT; };

    // A) Air <-> Glass boundary (bottom -> outer wall -> smooth rounded lip -> upper inner wall down to water line)
    // Profile runs bottom-to-top up the outside and down the inside -> outward normals into Air on every segment!
    {
      std::vector<float> r, y;
      // Flat resting bottom with tiny authentic central punt concavity
      r.push_back(0.0000f); y.push_back(0.0012f);
      r.push_back(0.0220f); y.push_back(0.0008f);
      r.push_back(0.0315f); y.push_back(0.0000f);
      // Rounded lower outer bevel
      r.push_back(0.0332f); y.push_back(0.0016f);
      r.push_back(rOutAt(0.005f)); y.push_back(0.005f);
      // Smooth tapered outer crystal wall
      for (int i = 1; i <= 14; i++) {
        float yy = flerp(0.005f, H_glass - 0.002f, i / 14.0f);
        r.push_back(rOutAt(yy)); y.push_back(yy);
      }
      // Smoothly fire-polished rounded drinking rim lip
      float rRimOut = rTopOut, rRimIn = rTopOut - wallT;
      float rRimMid = 0.5f * (rRimOut + rRimIn);
      float rHalf   = 0.5f * wallT;
      for (int i = 0; i <= 6; i++) {
        float a = i * PI / 6.0f;
        r.push_back(rRimMid + rHalf * cosf(a));
        y.push_back(H_glass - rHalf + rHalf * sinf(a));
      }
      // Upper inner glass wall (above water line: H_glass - rHalf down to H_water)
      r.push_back(rInAt(0.142f)); y.push_back(0.142f);
      r.push_back(rInAt(H_water)); y.push_back(H_water);
      revolve(m.stat, Mt(gc), 72, r, y, matGlass);
    }

    // B) Submerged Glass <-> Water boundary (from water line down inner wall and across top of heavy glass base)
    // Profile runs top-to-bottom -> normal points INWARD into Water, so s.ior = 1.50/1.333 = 1.125 is optically exact!
    {
      std::vector<float> r, y;
      for (int i = 0; i <= 12; i++) {
        float yy = flerp(H_water, H_base + 0.004f, i / 12.0f);
        r.push_back(rInAt(yy)); y.push_back(yy);
      }
      // Smooth interior fillet into thick crystal sham base
      r.push_back(rInAt(H_base) - 0.0025f); y.push_back(H_base + 0.0012f);
      r.push_back(rInAt(H_base) - 0.0060f); y.push_back(H_base);
      r.push_back(0.0000f);                 y.push_back(H_base + 0.0015f); // gentle inner dome on heavy base
      revolve(m.stat, Mt(gc), 72, r, y, matGlassWater);
    }

    // C) Top Water <-> Air meniscus surface at H_water (profile runs outer -> center so normal points UP into Air!)
    {
      float rW = rInAt(H_water) + 0.0001f;
      std::vector<float> rw = {rW, rW - 0.0008f, rW - 0.0025f, rW - 0.006f, 0.018f, 0.008f, 0.000f};
      std::vector<float> yw = {H_water + 0.0022f, H_water + 0.0011f, H_water + 0.0003f, H_water, H_water, H_water, H_water};
      revolve(m.stat, Mt(gc), 64, rw, yw, matWaterTop);
    }

    // ------------------------------------------------------------------ 3. Floating Partially-Melted Ice Cubes
    // 5 buoyant ice cubes floating naturally in the upper water (leaving the lower water clear so it acts as a
    // crisp cylindrical lens focusing blazing golden caustics onto the table, while the floating ice adds sparkling top caustics!)
    struct IceSpec { V3 off; V3 h; V3 rot; float seed; };
    IceSpec cubes[5] = {
      // Mid-upper buoyant cubes
      {v3(-0.010f, 0.082f,  0.009f), v3(0.0132f, 0.0120f, 0.0128f), v3( 0.28f,  0.55f, -0.22f), 1.1f},
      {v3( 0.011f, 0.092f, -0.008f), v3(0.0128f, 0.0122f, 0.0125f), v3(-0.35f,  1.20f,  0.18f), 2.4f},
      // Top floating cubes with glistening melted corners breaking above the water meniscus!
      {v3(-0.011f, 0.118f,  0.007f), v3(0.0135f, 0.0128f, 0.0130f), v3( 0.22f,  0.40f,  0.34f), 3.7f},
      {v3( 0.012f, 0.123f,  0.005f), v3(0.0128f, 0.0120f, 0.0128f), v3(-0.30f, -0.85f, -0.24f), 5.2f},
      {v3(-0.001f, 0.127f, -0.013f), v3(0.0122f, 0.0115f, 0.0120f), v3( 0.42f,  0.95f, -0.15f), 6.8f}
    };
    Rng rng(4217);
    for (int i = 0; i < 5; i++) {
      M34 Xi = Mt(gc + cubes[i].off) * Mry(cubes[i].rot.y) * Mrx(cubes[i].rot.x) * Mrz(cubes[i].rot.z);
      addIceCube(m.stat, Xi, cubes[i].h, cubes[i].seed, matIce);
      // Tiny trapped sparkling air micro-bubbles inside each ice cube
      for (int b = 0; b < 5; b++) {
        V3 bp = xfP(Xi, v3(rng.r(-0.005f, 0.005f), rng.r(-0.005f, 0.005f), rng.r(-0.005f, 0.005f)));
        m.sph.push_back(SphH{bp, rng.r(0.0005f, 0.0012f), matBubble, -1});
      }
    }

    // Tiny sparkling air bubbles clinging along the upper/front inner wall (keeping lower lens clean for crisp caustics)
    for (int i = 0; i < 24; i++) {
      float yy = rng.r(0.060f, H_water - 0.004f);
      float ang = rng.r(-0.4f, 3.5f);
      float rad = rInAt(yy) - rng.r(0.0008f, 0.0025f);
      m.sph.push_back(SphH{gc + v3(rad * cosf(ang), yy, rad * sinf(ang)), rng.r(0.00045f, 0.00105f), matBubble, -1});
    }

    // Chilled condensation water beads clinging to the camera-facing front of the cold glass
    for (int i = 0; i < 48; i++) {
      float yy = rng.r(0.025f, H_water + 0.002f);
      float ang = rng.r(-0.35f, 2.75f); // camera-facing front/sides so back lens stays clean for incoming sunlight!
      float dr = rng.r(0.00065f, 0.00155f);
      float rad = rOutAt(yy) + dr * 0.45f;
      m.sph.push_back(SphH{gc + v3(rad * cosf(ang), yy, rad * sinf(ang)), dr, matDrop, -1});
    }

    // ------------------------------------------------------------------ 4. Red-and-White Striped Paper Straw
    // Leaning diagonally from bottom-left of glass floor up past the top-right rim so Snell's law visibly bends it!
    {
      V3 pBot = gc + v3(-0.015f, H_base + 0.002f, -0.003f);
      V3 pTop = gc + v3( 0.044f, H_glass + 0.062f,  0.006f);
      V3 dir  = pTop - pBot;
      float strawLen = len(dir);
      // Build transform whose local +Y points along `dir`
      V3 yAx = norm(dir);
      V3 xAx = norm(cross(v3(0, 0, 1), yAx));
      V3 zAx = cross(xAx, yAx);
      M34 Xs{{xAx.x, yAx.x, zAx.x, pBot.x,
              xAx.y, yAx.y, zAx.y, pBot.y,
              xAx.z, yAx.z, zAx.z, pBot.z}};
      addPaperStraw(m.stat, Xs, strawLen, 0.0034f, 0.00045f, matStraw);
    }

    // ------------------------------------------------------------------ 5. Tropical Paper Cocktail Umbrella
    // Tucked jauntily on the left-back side of the rim, leaning gracefully to the left to catch the bright sunlight!
    {
      V3 uBase = gc + v3(0.006f, 0.088f, -0.012f);
      V3 uTip  = gc + v3(-0.042f, H_glass + 0.044f, -0.026f);
      V3 yAx   = norm(uTip - uBase);
      V3 xAx   = norm(cross(v3(0, 0, 1), yAx));
      V3 zAx   = cross(xAx, yAx);
      M34 Xu{{xAx.x, yAx.x, zAx.x, uBase.x,
              xAx.y, yAx.y, zAx.y, uBase.y,
              xAx.z, yAx.z, zAx.z, uBase.z}};
      addCocktailUmbrella(m.stat, Xu, matUmbStick, matUmbPaper, matUmbCollar);
    }
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) {
    // Sunlit patio framing: complete glass, entire straw & cocktail umbrella on left-center,
    // long glowing refractive caustics fanning vividly across the sunlit travertine table on the right!
    V3 pos = v3(0.115f, 0.215f, 0.495f);
    V3 tgt = v3(0.025f, 0.098f, 0.005f);
    return Camera{pos, tgt, 33.0f, 0.0028f, len(tgt - pos)};
  }

  float exposure(float) { return 0.72f; }

  void frame(float, ember::Frame& f) {
    // Clean, sunlit summer look with gentle specular sparkle bloom
    f.look.bloom = 0.035f;
    f.look.grain = 0.003f;
    f.look.grade = v3(1.01f, 1.00f, 0.98f);
  }
};

static_assert(has_pattern<HighballScene>::value, "HighballScene::pattern signature mismatch");
static_assert(ember::has_host_frame<HighballScene>::value, "HighballScene::frame signature mismatch");

int main(int c, char** v) { return ember::run<HighballScene>(c, v); }
