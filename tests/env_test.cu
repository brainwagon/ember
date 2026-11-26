// env_test.cu - the Scene behind the Environment map tests (tests/lights_test.py builds and runs it; see there).
// Options: --map furnace|sun   the map this program writes itself, as an EXR, before the Scene loads it:
//                               furnace: radiance 1 everywhere; sun: a dim sky, a dark ground and a small very bright sun disc
//          --scene ball|floor   ball: a diffuse sphere (albedo 0.5) alone; floor: a floor and a sphere (albedo 0.6)
//          --glossy             a rough metal sphere on a rough plastic floor (the map is then also sampled by the BSDF: see sampleLightX)
//          --uniform            sample the sphere uniformly instead of by luminance (the importance sampling's reference)
//          --rot R              turn the sky about y by R radians
//          --depth N            diffuse vertices per path (the kernel clamps indirect light at 6, so tests that must be
//                               clean use 1: direct light only)
#include <ember/run.h>

namespace envtest {
constexpr float SUN_L = 2000.0f, SUN_R = 2.0f;                 // sun radiance and angular radius (degrees)
inline V3 sunDir() { return norm(v3(0.4f, 0.6f, -0.5f)); }      // in the map's own frame
}

struct EnvTest {
  static constexpr float fps = 24, duration = 1;
  std::string map = "furnace", scene = "ball"; bool uniform = false, glossy = false; float rot = 0;
  void options(ember::Cli& cli) {
    cli.opt("--map", "furnace|sun", "which map to write and load", [this](const char* v) { map = v; });
    cli.opt("--scene", "ball|floor", "what to render", [this](const char* v) { scene = v; });
    cli.opt("--uniform", "", "sample the map uniformly (reference)", [this](const char*) { uniform = true; });
    cli.opt("--glossy", "", "glossy materials", [this](const char*) { glossy = true; });
    cli.opt("--rot", "R", "turn the sky about y (radians)", [this](const char* v) { rot = (float)atof(v); });
    cli.opt("--depth", "N", "diffuse vertices per path", [&cli](const char* v) { cli.args.maxDepth = atoi(v); });
  }
  void build(Model& m) {
    const int W = map == "sun" ? 1024 : 64, H = W / 2;
    std::vector<float> px((size_t)W * H * 3);
    const V3 sd = envtest::sunDir(); const float cr = cosf(envtest::SUN_R * PI / 180.0f);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      float th = (y + 0.5f) / H * PI, ph = ((x + 0.5f) / W - 0.5f) * 2 * PI;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph)), c = v3(1);   // the orientation envRadiance documents
      if (map == "sun") {
        c = d.y > 0 ? lerp(v3(0.45f, 0.5f, 0.6f), v3(0.08f, 0.2f, 0.55f), d.y) : v3(0.06f, 0.05f, 0.04f);
        if (dot(d, sd) > cr) c = v3(envtest::SUN_L, envtest::SUN_L * 0.9f, envtest::SUN_L * 0.7f);
      }
      for (int k = 0; k < 3; k++) px[((size_t)y * W + x) * 3 + k] = k == 0 ? c.x : k == 1 ? c.y : c.z;
    }
    if (!ember::writeEXR("out/envtest.exr", px.data(), W, H)) exit(1);
    m.envMap("out/envtest.exr", 1.0f, rot); m.env.uniform = uniform;
    int ball = glossy ? m.add("ball", M_METAL, v3(0.9f, 0.7f, 0.5f), 0.35f) : m.add("ball", M_DIFFUSE, v3(scene == "ball" ? 0.5f : 0.6f));
    int flo = glossy ? m.add("floor", M_PLASTIC, v3(0.6f), 0.35f) : m.add("floor", M_DIFFUSE, v3(0.6f));
    m.sph.push_back(SphH{v3(0, scene == "ball" ? 0.0f : 0.5f, 0), scene == "ball" ? 1.0f : 0.5f, ball, -1});
    if (scene == "floor") quad(m.stat, v3(-50, 0, 50), v3(50, 0, 50), v3(50, 0, -50), v3(-50, 0, -50), flo);
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) { return scene == "ball" ? Camera{v3(0, 0, 4), v3(0, 0, 0), 36, 0, 4} : Camera{v3(3, 3, 4), v3(0, 0.3f, 0), 40, 0, 5}; }
};
int main(int c, char** v) { return ember::run<EnvTest>(c, v); }
