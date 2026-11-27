// mis_test.cu - the Scene behind tests/mis_measure.py: how noisy is each sampling strategy on a glossy floor?
// A large floor (metal, plastic or diffuse) under one light, black elsewhere, seen from a camera placed so the
// light's mirror reflection falls in the middle of the frame (the floor point (0, 0, 1)); the light itself is out of view.
// Options: --light quad|sphere|env   a quad of side --qsize facing the reflection point; a sphere light of radius
//                                    --srad with its visible face; or an Environment map (this program writes it) of a
//                                    dim sky and a sun disc of angular radius --sunr degrees, in the mirror direction
//          --mat metal|plastic|diffuse  the floor; --rough R  its roughness (0.07 and up: below, metal is a mirror)
//          --facemiss                   place the sphere light's face 5% bigger than the light (Ember warns)
//          --spot O,I                   make the sphere light a spot of outer and inner half angles O and I degrees, aimed
//                                       at (0, 0, -0.2): the reflection point is 13 degrees off its axis, in the fade
// Render with --strategy mis|light|bsdf --despeckle off --denoiser none --depth 1 --hdr X.pfm (see mis_measure.py).
#include <ember/run.h>

namespace mistest {
const V3 LP = v3(0, 1.5f, -2);                               // where the quad or sphere light sits
inline V3 mirrorDir() { return norm(v3(0, 1, -2)); }         // the floor point (0, 0, 1) reflects the camera's ray to here
}

struct MisTest {
  static constexpr float fps = 24, duration = 1;
  std::string light = "quad", mat = "metal"; float rough = 0.2f, qsize = 1.0f, srad = 0.15f, sunr = 2.0f, spotO = -1, spotI = -1; bool facemiss = false;
  void options(ember::Cli& cli) {
    cli.opt("--light", "quad|sphere|env", "the one light", [this](const char* v) { light = v; });
    cli.opt("--mat", "metal|plastic|diffuse", "the floor", [this](const char* v) { mat = v; });
    cli.opt("--rough", "R", "the floor's roughness (0.2)", [this](const char* v) { rough = (float)atof(v); });
    cli.opt("--qsize", "S", "the quad light's side in metres (1)", [this](const char* v) { qsize = (float)atof(v); });
    cli.opt("--srad", "R", "the sphere light's radius in metres (0.15)", [this](const char* v) { srad = (float)atof(v); });
    cli.opt("--facemiss", "", "a face 5% bigger than its light", [this](const char*) { facemiss = true; });
    cli.opt("--spot", "O,I", "the sphere light as a spot of half angles O, I degrees", [this](const char* v) { sscanf(v, "%f,%f", &spotO, &spotI); });
    cli.opt("--sunr", "D", "the sun disc's angular radius in degrees (2)", [this](const char* v) { sunr = (float)atof(v); });
  }
  void build(Model& m) {
    int type = mat == "metal" ? M_METAL : mat == "plastic" ? M_PLASTIC : M_DIFFUSE;
    int flo = m.add("floor", type, mat == "metal" ? v3(0.9f) : v3(0.5f), rough);
    quad(m.stat, v3(-100, 0, 100), v3(100, 0, 100), v3(100, 0, -100), v3(-100, 0, -100), flo);
    if (light == "env") {
      const int W = 1024, H = W / 2;
      std::vector<float> px((size_t)W * H * 3);
      const V3 sd = mistest::mirrorDir(); const float cr = cosf(sunr * PI / 180.0f);
      for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        float th = (y + 0.5f) / H * PI, ph = ((x + 0.5f) / W - 0.5f) * 2 * PI;
        V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));   // the orientation envRadiance documents
        V3 c = d.y > 0 ? lerp(v3(0.45f, 0.5f, 0.6f), v3(0.08f, 0.2f, 0.55f), d.y) : v3(0.06f, 0.05f, 0.04f);
        if (dot(d, sd) > cr) c = v3(200.0f, 180.0f, 140.0f);
        for (int k = 0; k < 3; k++) px[((size_t)y * W + x) * 3 + k] = k == 0 ? c.x : k == 1 ? c.y : c.z;
      }
      if (!ember::writeEXR("out/mistest.exr", px.data(), W, H)) exit(1);
      m.envMap("out/mistest.exr", 1.0f, 0);
      return;
    }
    int L = m.light({"lamp"});
    if (light == "sphere") {
      int face = m.add("lamp", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(0), 0, 1.5f, MF_NEE);
      m.sph.push_back(SphH{mistest::LP, srad * (facemiss ? 1.05f : 1.0f), face, L});
    }
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) { return Camera{v3(0, 1, 3), v3(0, 0, 1), 30, 0, 2.24f}; }
  void frame(float, ember::Frame& f) {
    if (light == "quad") {   // faces cross(e1, e2), towards the reflection point (0, 0, 1)
      V3 n = norm(v3(0, 0, 1) - mistest::LP), e1 = v3(qsize, 0, 0), e2 = norm(cross(n, e1)) * qsize;
      f.lights[0] = ember::quadLight(mistest::LP, e1, e2, v3(5.0f, 4.5f, 4.0f));
    } else if (light == "sphere") {
      f.lights[0] = ember::sphereLight(mistest::LP, srad, v3(40.0f, 36.0f, 32.0f));
      if (spotO > 0) ember::spot(f.lights[0], norm(v3(0, 0, -0.2f) - mistest::LP), spotO * PI / 180, spotI * PI / 180);
    }
  }
};
int main(int c, char** v) { return ember::run<MisTest>(c, v); }
