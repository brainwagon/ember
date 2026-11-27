// teapot.cu - a lathe-turned teapot on a checkered table under an HDRI sky, and a 2 s turntable.
// Written cold, from the ember-scene and ember-render skills alone, as their test (it is kept as an Example
// because it shows what the others do not): a procedural sky written as an EXR and loaded with m.envMap (no
// HDRI ships with Ember), a smooth curve() feeding tube() for the spout and handle, a closed lid and knob
// from revolve(), a finite table so the checker does not alias at the horizon, and a camera that orbits once
// in exactly `duration` so the turntable loops.
//   bin/ember-build examples/teapot.cu -o out/teapot && cd out && ./teapot --still 0 --size 1280x720 \
//     --spp 256 --denoiser oidn --depth 3 --exposure 0.9 --out teapot.png
#include <ember/run.h>
#include <filesystem>

namespace {
constexpr int SKY_W = 1024, SKY_H = 512;
inline V3 sunDir() { return norm(v3(-0.55f, 0.55f, 0.65f)); }
void writeSky(const char* path) {
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunDir(); const float cosSun = cosf(1.5f * PI / 180.0f);
  for (int y = 0; y < SKY_H; y++) for (int x = 0; x < SKY_W; x++) {
    float th = (y + 0.5f) / SKY_H * PI, ph = ((x + 0.5f) / SKY_W - 0.5f) * 2 * PI;
    V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph)), c;
    if (d.y > 0) {
      c = lerp(v3(0.85f, 0.90f, 1.0f), v3(0.18f, 0.38f, 0.85f), powf(d.y, 0.5f));
      // a few soft clouds so the glaze has something to reflect
      float cl = smooth(0.55f, 0.9f, sinf(ph * 3.0f + 1.0f) * sinf(d.y * 9.0f + ph) * 0.5f + 0.5f) * smooth(0.05f, 0.4f, d.y);
      c = lerp(c, v3(1.1f, 1.1f, 1.1f), cl * 0.8f);
    } else c = lerp(v3(0.35f, 0.32f, 0.28f), v3(0.15f, 0.13f, 0.12f), -d.y);
    if (dot(d, sd) > cosSun) c = v3(1500.0f, 1350.0f, 1100.0f);
    for (int k = 0; k < 3; k++) px[((size_t)y * SKY_W + x) * 3 + k] = k == 0 ? c.x : k == 1 ? c.y : c.z;
  }
  if (!ember::writeEXR(path, px.data(), SKY_W, SKY_H)) exit(1);
}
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

struct Teapot {
  static constexpr float fps = 24, duration = 2;
  static constexpr float START = 0.55f;   // orbit angle of frame 0 (radians)

  void build(Model& m) {
    std::filesystem::create_directories("out");
    writeSky("out/teapot_sky.exr");
    m.envMap("out/teapot_sky.exr", 1.0f, 0.0f);

    int glaze = m.add("glaze", M_PLASTIC, v3(0.60f, 0.06f, 0.05f), 0.08f);
    int gold  = m.add("gold", M_METAL, v3(0.9f, 0.7f, 0.3f), 0.2f);
    int table = m.add("table", M_DIFFUSE, v3(0.55f, 0.53f, 0.48f), 0.5f, P_CHECK, v3(0.12f, 0.10f, 0.09f), v3(0), 0.1f);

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
    // table
    box(m.stat, Mid(), v3(0, -0.03f, 0), v3(0.9f, 0.03f, 0.9f), table);
    int ground = m.add("ground", M_DIFFUSE, v3(0.30f, 0.26f, 0.22f), 0.8f);
    quad(m.stat, v3(-30, -0.7f, 30), v3(30, -0.7f, 30), v3(30, -0.7f, -30), v3(-30, -0.7f, -30), ground);
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float t) {
    float a = START + 2 * PI * t / duration, R = 0.62f;
    return Camera{v3(R * sinf(a), 0.27f, R * cosf(a)), v3(0.0f, 0.075f, 0.0f), 27, 0, R};
  }
  void frame(float, ember::Frame&) {}
};

int main(int c, char** v) { return ember::run<Teapot>(c, v); }
