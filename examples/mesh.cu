// mesh.cu - Example scene: meshes in and out of files.
//
// A vase is built with the Modelling toolkit's lathe (revolve) and written to out/vase.obj with saveOBJ; the Scene
// then loads it back with loadOBJ, as any OBJ from another program could be.  A trefoil-knot tube is written as a
// binary PLY with savePLY and loaded with loadPLY.  Both stand on a floor, lit by one sphere light and one spot
// light.  Read it top to bottom: it is the smallest Scene that has every part of the interface.
//
//   bin/ember-build examples/mesh.cu -o out/mesh
//   out/mesh --still 0 --size 1280x720 --spp 128 --denoiser oidn --out out/mesh.png
//   out/mesh --still 0 --out out/mesh.exr         (linear half-float: radiance x exposure, for compositing)
//   out/mesh --lights key --out out/key.png       (the sphere light alone; --lights spot is the spot light)
//
// A Scene is a type with a few required members (fps, duration, build, instances, camera) and optional ones found
// by name (frame, exposure, options, and device hooks such as environment); see ember/run.h and ember/kernel.cuh.
#include <ember/run.h>
#include <ember/mesh_io.h>
#include <filesystem>

struct MeshExample {
  static constexpr float fps = 24, duration = 1;   // a still: render frame 0

  // ---- device side: what a ray that misses everything sees.  A dim blue gradient, so the dark side of the
  // objects is not pitch black and metal would have something to reflect.  Runs on the GPU, in the kernel.
  static __device__ V3 environment(Ray r, float, bool) {
    return lerp(v3(0.045f, 0.05f, 0.07f), v3(0.012f, 0.02f, 0.05f), clampf(r.d.y, 0.0f, 1.0f));
  }

  // ---- the shapes.  Both are built around their own origin, so a file can be placed anywhere when it is loaded.

  // A vase: the outline (radius r at height y) turned around the y axis.  revolve() takes the profile as two lists
  // and smooths the sides, but keeps corners sharper than CREASE_DEG (the foot, the rim) hard.  The profile runs up
  // the outside, over the rim and down the inside, so the surface faces out everywhere, into the neck too.
  static Mesh vase(int mat) {
    auto R = [](float s) { return 0.034f + 0.052f * expf(-powf((s - 0.33f) / 0.24f, 2.0f)) + 0.018f * smooth(0.75f, 1.0f, s); };   // outside radius at s = y / height
    const float H = 0.27f, wall = 0.004f;
    std::vector<float> r{0.0f}, y{0.0f};
    for (int i = 0; i <= 36; i++) { float s = i / 36.0f; r.push_back(R(s)); y.push_back(s * H); }   // base, then up the outside
    for (int i = 36; i >= 4; i -= 2) { float s = i / 36.0f; r.push_back(R(s) - wall); y.push_back(s * H); }   // top rim, then down inside
    r.push_back(0.0f); y.push_back(4 / 36.0f * H);   // the floor of the hollow
    Mesh m; revolve(m, Mid(), 48, r, y, mat); return m;
  }
  // A trefoil knot: a tube (tube() sweeps a circle along a polyline) of 12 sides.
  static Mesh knot(int mat) {
    std::vector<V3> pts; std::vector<float> rad;
    for (int i = 0; i <= 240; i++) {
      float t = i / 240.0f * 6.2831853f;
      pts.push_back(v3(sinf(t) + 2 * sinf(2 * t), cosf(t) - 2 * cosf(2 * t), -sinf(3 * t)) * 0.028f); rad.push_back(0.011f);
    }
    Mesh m; tube(m, pts, rad, 12, mat); return m;
  }

  // ---- host side
  int L_KEY = 0, L_SPOT = 1;   // the lights' places in Model::lights: the order of m.light() calls in build()

  void build(Model& m) {
    // Materials get a name and an index.  add(name, type, base colour, roughness, pattern, second colour, ...).
    int glaze = m.add("glaze", M_PLASTIC, v3(0.05f, 0.32f, 0.36f), 0.22f);        // the vase: blue-green glazed ceramic
    int knotM = m.add("knot", M_PLASTIC, v3(0.85f, 0.38f, 0.10f), 0.3f);          // the knot: orange plastic
    int floorM = m.add("floor", M_DIFFUSE, v3(0.62f, 0.58f, 0.52f), 0.5f, P_CHECK, v3(0.20f, 0.18f, 0.17f), v3(0), 0.1f);   // checks of 10 cm: they show the light
    // 1. Write the two shapes out.  The OBJ has points, uvs and normals; the PLY is binary, with the same.
    //    The files are written once per run, so the Scene needs no assets to ship.
    std::filesystem::create_directories("out");
    ember::saveOBJ(vase(glaze), "out/vase.obj");
    ember::savePLY(knot(knotM), "out/knot.ply", /*binary=*/true);
    // 2. Read them back.  A loader appends to a Mesh (m.stat holds the Scene's static triangles) and gives
    //    the whole file one material.  The last argument moves the mesh into place: here, the vase left of centre.
    //    A file without normals would get smooth ones, with the toolkit's hard-edge rule (ember/mesh_io.h).
    if (!ember::loadOBJ(m.stat, "out/vase.obj", glaze, Mt(v3(-0.16f, 0, 0)))) exit(1);
    // The knot is tilted to lie on the floor: load it into a scratch Mesh first to find out how low it goes.
    Mesh tmp; if (!ember::loadPLY(tmp, "out/knot.ply", knotM, Mrx(-1.2f) * Mry(0.4f))) exit(1);
    float lo = 1e30f; for (auto& t : tmp.t) for (int k = 0; k < 3; k++) lo = fminf(lo, t.p[k].y);
    append(m.stat, tmp, Mt(v3(0.14f, -lo, 0.04f)));
    // 3. A floor: two triangles with the check Pattern on it.  Shapes of the toolkit (quad, box, rbox ...) work the same way.
    quad(m.stat, v3(-3, 0, 3), v3(3, 0, 3), v3(3, 0, -3), v3(-3, 0, -3), floorM);
    // 4. Lights are declared here, in a fixed order, with the --lights group names they can be switched by;
    //    what they look like is set per frame in frame().
    L_KEY = m.light({"key"});
    L_SPOT = m.light({"spot"});
  }

  // No moving parts: everything is in m.stat.
  void instances(float, std::vector<PlacedInst>&) {}

  // position, target, vertical field of view (degrees), lens aperture radius (m, 0 = pinhole), focus distance (m)
  Camera camera(float) { return Camera{v3(0.05f, 0.32f, 0.95f), v3(0.0f, 0.1f, 0.0f), 36, 0, 0.95f}; }

  void frame(float, ember::Frame& f) {
    // a sphere light: position, radius (m) and radiance (the brightness of its surface; power grows with the area)
    f.lights[L_KEY] = ember::sphereLight(v3(-0.7f, 0.65f, 0.8f), 0.08f, v3(60.0f, 57.0f, 52.0f));
    // a spot light is a small sphere light with a cone: axis, outer and inner half angles (radians; between them it fades)
    V3 at = v3(0.14f, 0.05f, 0.04f), from = v3(0.55f, 0.75f, 0.55f);
    ember::spot(f.lights[L_SPOT] = ember::sphereLight(from, 0.02f, v3(900.0f, 700.0f, 480.0f)), norm(at - from), 0.30f, 0.18f);
    f.haze(L_SPOT, 1.2f);   // a Haze: dust in the cone that makes the beam visible
  }
};

int main(int c, char** v) { return ember::run<MeshExample>(c, v); }
