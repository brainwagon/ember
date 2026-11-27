// teapot_mis.cu - the teapot of teapot.cu in a studio, made to show multiple importance sampling (issue #1):
// polished metal (rough 0.12) on a glossy black table, lit by a large softbox in front, a tall strip light behind
// (quad lights) and a small lamp (a sphere light with its face).  Light sampling alone rarely lands in such narrow
// reflection lobes, so the lights' reflections, on the teapot and the table, are grainy with --strategy light and
// clean with --strategy mis (the default).
// Measured at 64 spp, 960x540, --exposure 1.2, against 8192 spp: light 94% RMS error and 26% too dark (despeckle clamps
// its rare bright samples), 0.15 s; mis 7.7%, 0.17 s.
//   bin/ember-build examples/teapot_mis.cu -o out/teapot_mis && out/teapot_mis --still 0 --size 960x540 --spp 64 \
//     --denoiser none --strategy light --out light.png      (and --strategy mis; --rough R sets the metal)
#include <ember/run.h>

namespace {
// a smooth curve through control points (Catmull-Rom), n samples per segment
std::vector<V3> curve(const std::vector<V3>& p, int n) {
  std::vector<V3> o;
  for (size_t i = 0; i + 1 < p.size(); i++) {
    V3 p0 = p[i ? i - 1 : 0], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2 < p.size() ? i + 2 : i + 1];
    for (int k = 0; k < n; k++) {
      float t = (float)k / n, t2 = t * t, t3 = t2 * t;
      o.push_back((p1 * 2.0f + (p2 - p0) * t + (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * t2 + (p1 * 3.0f - p0 - p2 * 3.0f + p3) * t3) * 0.5f);
    }
  }
  o.push_back(p.back()); return o;
}
}  // namespace

struct TeapotMis {
  static constexpr float fps = 24, duration = 1;
  float rough = 0.12f;
  int L_SOFT = 0, L_STRIP = 1, L_LAMP = 2;
  const V3 lampP = v3(0.30f, 0.20f, -0.10f); const float lampR = 0.035f;
  void options(ember::Cli& cli) { cli.opt("--rough", "R", "the metal's roughness (0.12)", [this](const char* v) { rough = (float)atof(v); }); }

  void build(Model& m) {
    int glaze = m.add("silver", M_METAL, v3(0.92f, 0.92f, 0.95f), rough);
    int gold  = m.add("gold", M_METAL, v3(0.95f, 0.72f, 0.32f), rough);
    int table = m.add("table", M_PLASTIC, v3(0.02f, 0.02f, 0.025f), 0.18f);
    int backM = m.add("backdrop", M_DIFFUSE, v3(0.18f, 0.18f, 0.2f));
    int lampM = m.add("lamp", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(0), 0, 1.5f, MF_NEE);

    // body: up the outside, over the rim, down the inside
    std::vector<float> r{0.0f}, y{0.004f};
    const float H = 0.125f;
    auto R = [](float s) { return 0.040f + 0.052f * powf(sinf(3.14159f * (0.08f + 0.80f * s)), 0.8f); };
    r.push_back(0.040f); y.push_back(0.0f);
    for (int i = 1; i <= 30; i++) { float s = i / 30.0f; r.push_back(R(s)); y.push_back(0.0f + s * H); }
    r.push_back(0.054f); y.push_back(H + 0.002f);       // rim
    r.push_back(0.050f); y.push_back(H + 0.002f);
    r.push_back(0.050f); y.push_back(H - 0.012f);       // gallery for the lid
    for (int i = 26; i >= 8; i -= 6) { float s = i / 30.0f; r.push_back(R(s) - 0.004f); y.push_back(s * H); }
    r.push_back(0.0f); y.push_back(0.012f);
    revolve(m.stat, Mid(), 64, r, y, glaze);

    // lid: closed solid from axis to axis, with a knob
    std::vector<float> lr{0.0f, 0.048f, 0.050f, 0.046f, 0.038f, 0.026f, 0.013f, 0.008f, 0.012f, 0.017f, 0.017f, 0.012f, 0.0f};
    std::vector<float> ly{H - 0.014f, H - 0.014f, H - 0.008f, H + 0.004f, H + 0.014f, H + 0.021f, H + 0.025f, H + 0.028f, H + 0.032f, H + 0.040f, H + 0.046f, H + 0.052f, H + 0.053f};
    for (auto& v : ly) v += 0.0f;
    revolve(m.stat, Mid(), 64, lr, ly, glaze);
    // gold ring under the knob
    cyl(m.stat, Mid(), 0.021f, H + 0.0225f, H + 0.0265f, gold, 48);

    // spout (+x): a tapered tube from inside the body
    {
      auto pts = curve({v3(0.040f, 0.030f, 0), v3(0.075f, 0.045f, 0), v3(0.105f, 0.075f, 0), v3(0.130f, 0.112f, 0), v3(0.150f, 0.128f, 0)}, 10);
      std::vector<float> rad; for (size_t i = 0; i < pts.size(); i++) { float t = (float)i / (pts.size() - 1); rad.push_back(0.022f - 0.012f * t); }
      tube(m.stat, pts, rad, 24, glaze, false);
    }
    // handle (-x): a loop
    {
      auto pts = curve({v3(-0.050f, 0.105f, 0), v3(-0.085f, 0.120f, 0), v3(-0.120f, 0.100f, 0), v3(-0.125f, 0.065f, 0), v3(-0.100f, 0.035f, 0), v3(-0.060f, 0.028f, 0)}, 10);
      std::vector<float> rad(pts.size(), 0.0075f);
      tube(m.stat, pts, rad, 20, glaze, false);
    }
    box(m.stat, Mid(), v3(0, -0.03f, 0), v3(0.9f, 0.03f, 0.9f), table);
    quad(m.stat, v3(-3, -0.06f, -1.2f), v3(3, -0.06f, -1.2f), v3(3, 3, -1.2f), v3(-3, 3, -1.2f), backM);   // a wall behind
    L_SOFT = m.light({"softbox"});
    L_STRIP = m.light({"strip"});
    L_LAMP = m.light({"lamp"});
    m.sph.push_back(SphH{lampP, lampR, lampM, L_LAMP});
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) { const float a = 0.55f, R = 0.62f; return Camera{v3(R * sinf(a), 0.27f, R * cosf(a)), v3(0.0f, 0.075f, 0.0f), 27, 0, R}; }
  void frame(float, ember::Frame& f) {
    const V3 c = v3(-0.25f, 0.55f, 0.35f), n = norm(v3(0, 0.07f, 0) - c);   // above, left and in front: faces the teapot
    const V3 e1 = norm(cross(v3(0, 1, 0), n)) * 0.7f, e2 = norm(cross(n, e1)) * 0.45f;
    f.lights[L_SOFT] = ember::quadLight(c, e1, e2, v3(6.0f, 5.8f, 5.5f));
    const V3 sc = v3(-0.3f, 0.75f, -0.6f), sn = norm(v3(0.1f, 0, 0.2f) - sc);   // high behind, out of frame: the table reflects it in front of the teapot
    const V3 s1 = norm(cross(v3(0, 1, 0), sn)) * 0.25f, s2 = norm(cross(sn, s1)) * 0.8f;
    f.lights[L_STRIP] = ember::quadLight(sc, s1, s2, v3(7.0f, 7.2f, 7.5f));
    f.lights[L_LAMP] = ember::sphereLight(lampP, lampR, v3(60.0f, 45.0f, 28.0f));
  }
};
int main(int c, char** v) { return ember::run<TeapotMis>(c, v); }
