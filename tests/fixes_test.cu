// fixes_test.cu - the Scene behind tests/fixes_test.py: texture coordinates of quad(), m.image, --depth, the NaN count, huge frames.
//   --mode tex     three 2x2 m quads side by side in front of the camera, each painted with the same 8x8 image (red top left, green top
//                  right, blue bottom left, yellow bottom right) by m.image(scale 1), a P_IMAGE material whose p4 was never set,
//                  and m.image(scale 0.5), lit head on by a distant light; the sky is black
//   --mode room    a closed room (albedo 0.7) with a sphere light in it: the indirect light grows with --depth
//   --mode nan     one quad filling the view, whose Scene Pattern paints a NaN albedo
#include <ember/run.h>
#include <filesystem>

enum TestPattern { P_NAN = P_SCENE };
struct FixesTest {
  static constexpr float fps = 24, duration = 1;
  std::string mode = "tex";
  void options(ember::Cli& cli) { cli.opt("--mode", "tex|room|nan", "which test Scene", [this](const char* v) { mode = v; }); }
  static __device__ void pattern(int id, const Mat& M, int mat, Surf& s, bool tri, const M34& F, float time) {
    if (id == P_NAN) s.alb = v3(nanf(""));
  }
  void build(Model& m) {
    if (mode == "tex") {
      std::filesystem::create_directories("out");
      const unsigned char c[4][3] = {{200, 40, 40}, {40, 200, 40}, {40, 40, 200}, {200, 200, 40}};   // top left, top right, bottom left, bottom right
      std::vector<unsigned char> img(8 * 8 * 3);
      for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) for (int k = 0; k < 3; k++) img[(y * 8 + x) * 3 + k] = c[(y / 4) * 2 + x / 4][k];
      ember::writePNG("out/fixes_tex.png", img.data(), 8, 8);
      int full = m.image("full", "out/fixes_tex.png");   // defaults: diffuse, rough 0.5, scale 1
      int unset = m.add("unset", M_DIFFUSE, v3(1), 0.5f, P_IMAGE, v3(0), v3(0), (float)m.texture("out/fixes_tex.png"));   // p4 left at 0
      int half = m.image("half", "out/fixes_tex.png", M_DIFFUSE, 0.5f, 0.5f);
      int mats[3] = {full, unset, half};
      m.light({"sun"});
      for (int i = 0; i < 3; i++) { float x = (i - 1) * 2.4f;   // a bottom left, b bottom right, c top right, d top left
        quad(m.stat, v3(x - 1, -1, 0), v3(x + 1, -1, 0), v3(x + 1, 1, 0), v3(x - 1, 1, 0), mats[i]); }
    } else if (mode == "room") {
      int w = m.add("wall", M_DIFFUSE, v3(0.7f));
      const float a = 2;   // a cube of half-width 2: six walls
      quad(m.stat, v3(-a, -a, -a), v3(a, -a, -a), v3(a, -a, a), v3(-a, -a, a), w); quad(m.stat, v3(-a, a, -a), v3(a, a, -a), v3(a, a, a), v3(-a, a, a), w);
      quad(m.stat, v3(-a, -a, -a), v3(a, -a, -a), v3(a, a, -a), v3(-a, a, -a), w); quad(m.stat, v3(-a, -a, a), v3(a, -a, a), v3(a, a, a), v3(-a, a, a), w);
      quad(m.stat, v3(-a, -a, -a), v3(-a, -a, a), v3(-a, a, a), v3(-a, a, -a), w); quad(m.stat, v3(a, -a, -a), v3(a, -a, a), v3(a, a, a), v3(a, a, -a), w);
      m.light({"lamp"});
    } else {
      int n = m.add("nan", M_DIFFUSE, v3(0.5f), 0.5f, P_NAN);
      quad(m.stat, v3(-50, -50, 0), v3(50, -50, 0), v3(50, 50, 0), v3(-50, 50, 0), n);
      m.light({"lamp"});
    }
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) {
    if (mode == "room") return Camera{v3(0, 0, 1.9f), v3(0, 0, -2), 80, 0, 4};
    return Camera{v3(0, 0, 8), v3(0, 0, 0), mode == "tex" ? 30.0f : 40.0f, 0, 8};
  }
  void frame(float, ember::Frame& f) {
    if (mode == "tex" || mode == "nan") f.lights[0] = ember::dirLight(v3(0, 0, 1), 0.05f, v3(30.0f));
    if (mode == "room") f.lights[0] = ember::sphereLight(v3(0, 1.0f, -0.5f), 0.1f, v3(40.0f));
  }
};
static_assert(has_pattern<FixesTest>::value && ember::has_host_frame<FixesTest>::value && ember::has_host_options<FixesTest>::value, "a hook has the wrong signature");
int main(int c, char** v) { return ember::run<FixesTest>(c, v); }
