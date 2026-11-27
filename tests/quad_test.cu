// quad_test.cu - the Scene behind the quad light tests (tests/lights_test.py builds and runs it; see there).
// A large diffuse floor of albedo 0.5, one quad light a x b at height h facing down over the origin (nothing else, black Environment),
// and a narrow camera aimed at the floor point (x0, 0, z0), looking from the side.  Options: --quad a,b,h,x0,z0,
// --two (a two-sided light), --hidden (a light the camera does not see), --above (the camera over the light instead,
// looking down through it) and --pane T
// (a thin glass sheet of tint T between the light and the floor, above the camera: light reaches the floor only through it).
#include <ember/run.h>

struct QuadTest {
  static constexpr float fps = 24, duration = 1;
  float a = 1, b = 1, h = 1, x0 = 0, z0 = 0; bool two = false, above = false, hide = false; float pane = -1;
  void options(ember::Cli& cli) {
    cli.opt("--quad", "a,b,h,x0,z0", "light size a (x) by b (z), height h, and the floor point looked at", [this](const char* v) { sscanf(v, "%f,%f,%f,%f,%f", &a, &b, &h, &x0, &z0); });
    cli.opt("--two", "", "two-sided light", [this](const char*) { two = true; });
    cli.opt("--hidden", "", "a light the camera does not see (ember::hidden)", [this](const char*) { hide = true; });
    cli.opt("--pane", "T", "a thin glass sheet of tint T at 0.9 h, between the light and the floor", [this](const char* v) { pane = (float)atof(v); });
    cli.opt("--above", "", "camera above the light, looking down", [this](const char*) { above = true; });
  }
  void build(Model& m) {
    int floorM = m.add("floor", M_DIFFUSE, v3(0.5f));
    quad(m.stat, v3(-200, 0, 200), v3(200, 0, 200), v3(200, 0, -200), v3(-200, 0, -200), floorM);
    if (pane >= 0) { int g = m.add("pane", M_THIN, v3(1)); m.mats[g].b = v3(pane); float y = 0.9f * h; quad(m.stat, v3(-200, y, 200), v3(200, y, 200), v3(200, y, -200), v3(-200, y, -200), g); }
    m.light({"lamp"});
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) { V3 p = v3(x0, 0, z0); return Camera{above ? p + v3(0.0f, 2 * h + 3, 0.05f) : p + v3(3.0f, 0.8f, 0.0f), p, 2.0f, 0, 3.1f}; }
  void frame(float, ember::Frame& f) {
    const Light l = ember::quadLight(v3(0, h, 0), v3(a, 0, 0), v3(0, 0, b), v3(5.0f, 4.0f, 3.0f), two);
    f.lights[0] = hide ? ember::hidden(l) : l;
  }
};
int main(int c, char** v) { return ember::run<QuadTest>(c, v); }
