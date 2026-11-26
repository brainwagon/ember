// materials.cu - Example scene: one sphere per BSDF, under an HDRI sky the Scene writes itself.
//
// A row of eleven spheres stands on a checkered plane (the checks show reflections and shadows).  The sky is an
// Environment map: a procedural equirectangular image (a gradient sky, a darker ground and a small, very bright sun)
// that this Scene writes as an .exr when it is built, so the example has no assets to ship.  What it teaches:
// materials (m.add) for every BSDF Ember has, m.envMap (an HDRI that rays that miss see, that lights the Scene, and
// that is sampled by its brightness, so the sun makes sharp shadows with little noise), a sphere light's visible
// face (the last sphere), and how to write an image file from a Scene (ember::writeEXR).
//
//   bin/ember-build examples/materials.cu -o out/materials
//   out/materials --still 0 --size 1920x1080 --spp 256 --denoiser oidn --out out/materials.png
//   out/materials --lights env ...     the sky alone;   --lights lamp ...  the lamp alone
//
// The spheres, left to right (the order of SPHERES in build(); each is 0.45 m in radius, 1.1 m apart):
//   1  diffuse      M_DIFFUSE   matte orange: Lambertian
//   2  plastic      M_PLASTIC   smooth red (roughness 0.08): a coat over diffuse, so a sharp highlight on a colour
//   3  plastic      M_PLASTIC   rough blue (roughness 0.5): a broad, soft highlight
//   4  metal        M_METAL     smooth copper (roughness 0.15): a blurred reflection of the sky, tinted
//   5  metal        M_METAL     rough gold (roughness 0.45): a wide, dim highlight
//   6  mirror       M_METAL     a metal with roughness under 0.07 is a perfect mirror (a delta BSDF)
//   7  glass        M_GLASS     a solid dielectric: refracts, so the sky is upside down in it
//   8  thin glass   M_THIN      one surface and no thickness (a bubble): reflects a little, otherwise a ray goes straight on
//   9  translucent  M_TRANSLUCENT  a leaf-like sheet: diffuse reflection and diffuse transmission, lit from either side
//  10  velvet       M_VELVET    diffuse with a sheen towards grazing angles: the edges glow
//  11  emitter      a small sphere light (sphereLight) whose face is a glowing M_EMIT sphere: it lights the floor too
#include <ember/run.h>
#include <filesystem>

namespace {
constexpr int SKY_W = 1024, SKY_H = 512;
// the sun, in the map's own frame (y up, the middle of the map looking along -z; see EnvMap in ember/types.h): off to
// the left of the camera, 29 degrees up, so its shadows fall along the row, and it shows in the mirror and glass
inline V3 sunDir() { return norm(v3(-0.85f, 0.5f, 0.3f)); }

// The sky, written as linear float rgb, top row first: for each texel the direction it looks along is the one that
// ember's lookup uses (u from the left, v from the top; theta = v * pi from straight up, phi = (u - 1/2) * 2 pi).
void writeSky(const char* path) {
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunDir(); const float cosSun = cosf(1.5f * PI / 180.0f);   // a sun of 1.5 degrees radius
  for (int y = 0; y < SKY_H; y++) for (int x = 0; x < SKY_W; x++) {
    float th = (y + 0.5f) / SKY_H * PI, ph = ((x + 0.5f) / SKY_W - 0.5f) * 2 * PI;
    V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph)), c;
    if (d.y > 0) c = lerp(v3(0.55f, 0.72f, 0.95f), v3(0.10f, 0.26f, 0.70f), powf(d.y, 0.5f));   // pale at the horizon, deep blue overhead
    else c = lerp(v3(0.30f, 0.28f, 0.25f), v3(0.12f, 0.11f, 0.10f), -d.y);                       // the ground, seen only in reflections
    if (dot(d, sd) > cosSun) c = v3(1500.0f, 1350.0f, 1100.0f);                                  // the sun: about 3 W/m^2 on a surface facing it
    for (int k = 0; k < 3; k++) px[((size_t)y * SKY_W + x) * 3 + k] = k == 0 ? c.x : k == 1 ? c.y : c.z;
  }
  if (!ember::writeEXR(path, px.data(), SKY_W, SKY_H)) exit(1);
}
}  // namespace

struct MaterialsExample {
  static constexpr float fps = 24, duration = 1;   // a still: render frame 0

  // ---- host side
  static constexpr int N = 11; static constexpr float R = 0.45f, STEP = 1.1f;
  V3 lampAt() const { return v3(5 * STEP, 0.2f, 0.9f); }   // the emitter's place: in front of the last sphere's row position

  void build(Model& m) {
    // The sky first: written to out/, then handed to the Model.  m.envMap(file, scale, rotation about y in radians).
    std::filesystem::create_directories("out");
    writeSky("out/materials_sky.exr");
    m.envMap("out/materials_sky.exr", 1.0f, 0.0f);

    // Materials: add(name, type, base colour a, roughness, pattern, second colour b, emission e, p0, ior, flags)
    int diffuse = m.add("diffuse", M_DIFFUSE, v3(0.85f, 0.45f, 0.12f));
    int plasticS = m.add("plastic smooth", M_PLASTIC, v3(0.75f, 0.06f, 0.05f), 0.08f);
    int plasticR = m.add("plastic rough", M_PLASTIC, v3(0.08f, 0.25f, 0.75f), 0.5f);
    int metalS = m.add("metal smooth", M_METAL, v3(0.95f, 0.55f, 0.40f), 0.15f);
    int metalR = m.add("metal rough", M_METAL, v3(1.00f, 0.78f, 0.34f), 0.45f);
    int mirror = m.add("mirror", M_METAL, v3(0.95f), 0.02f);                              // roughness < 0.07: a perfect mirror
    int glass = m.add("glass", M_GLASS, v3(1), 0.0f, P_NONE, v3(1), v3(0), 0, 1.5f);       // b tints what enters it; ior 1.5
    int thin = m.add("thin glass", M_THIN, v3(1), 0.0f, P_NONE, v3(0.97f, 1.0f, 0.97f));   // b tints what passes
    int leaf = m.add("translucent", M_TRANSLUCENT, v3(0.12f, 0.45f, 0.12f), 0.5f, P_NONE, v3(0.10f, 0.40f, 0.08f));   // a reflects, b transmits
    int velvet = m.add("velvet", M_VELVET, v3(0.45f, 0.04f, 0.22f));
    // The last sphere is the visible face of a sphere light: M_EMIT with MF_NEE (the light is also sampled directly,
    // so a bounce that reaches it is not counted twice) and Sph.light = the light's index.  The radiance is the light's
    // (set in frame()), so the material's own e is unused.
    int lampM = m.add("lamp", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(0), 0, 1.5f, MF_NEE);
    const int mats[N - 1] = {diffuse, plasticS, plasticR, metalS, metalR, mirror, glass, thin, leaf, velvet};
    for (int i = 0; i < N - 1; i++) m.sph.push_back(SphH{v3((i - 5) * STEP, R, 0), R, mats[i], -1});
    // The ground: a big checkered quad (two triangles); the checks are 0.5 m (P_CHECK, p0 = the square size).
    int ground = m.add("ground", M_DIFFUSE, v3(0.62f, 0.60f, 0.56f), 0.5f, P_CHECK, v3(0.30f, 0.29f, 0.27f), v3(0), 0.5f);
    quad(m.stat, v3(-3000, 0, 3000), v3(3000, 0, 3000), v3(3000, 0, -3000), v3(-3000, 0, -3000), ground);
    m.light({"lamp"});
    m.sph.push_back(SphH{lampAt(), 0.2f, lampM, 0});   // the 11th: a small warm lamp, light 0
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) { return Camera{v3(0, 1.7f, 12.5f), v3(0, 0.9f, 0), 32, 0, 12.5f}; }
  float exposure(float) { return 0.75f; }   // the sun is about 3 W/m^2 on a surface facing it: a little under 1 keeps the sky from washing out

  void frame(float, ember::Frame& f) {
    // a sphere light the size of its face, warm; it is in the "lamp" group, and the sky is in "env" (try --lights)
    f.lights[0] = ember::sphereLight(lampAt(), 0.2f, v3(15.0f, 10.0f, 4.0f));
  }
};

int main(int c, char** v) { return ember::run<MaterialsExample>(c, v); }
