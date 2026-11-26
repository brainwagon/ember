// tour.cu - a Scene that uses every part of Ember's Scene interface once, to copy from.  It is the test of
// the ember-scene skill: every snippet in SKILL.md is taken from here or from examples/, and this builds.
//
//   bin/ember-build skills/ember-scene/tour.cu -o out/tour
//   out/tour --still 12 --size 960x540 --spp 64 --denoiser oidn --out out/tour.png
//   out/tour --frames 0-23 --size 480x270 --spp 16 --out out/tour%04d.png        (a one-second turntable)
//
// What is here, in the order of the file:
//   device side   a Scene Pattern (P_RINGS), a see-through lattice (P_LATTICE) with its shadowTint, an environment
//                 hook that reads Scene parameters, a surface hook
//   Modelling     every shape of geom.h on a row of plinths
//   materials     every BSDF, every generic Pattern, an image texture
//   lights        sphere light with a visible face, spot with Haze, distant (sun), quad (softbox); light groups
//   motion        a prototype spun by instances() (motion blur), a camera that orbits, Scene parameters
#include <ember/run.h>
#include <ember/mesh_io.h>
#include <filesystem>

// ---------------------------------------------------------------------------------------- the Scene's own Patterns
enum TourPattern { P_RINGS = P_SCENE, P_LATTICE };

// Scene parameters: a plain struct of at most 64 bytes (16 floats), copied to the GPU every frame by f.params()
struct TourParams { float skyScale; float pulse; };

struct TourDevice {
  // What rays that leave the geometry see.  A dim sky is counted always; a bright thing that is ALSO a sampled light
  // (the sun, a lamp) is counted only when countEmit is true, or a bounce that reaches it gets it twice.
  static __device__ V3 environment(Ray r, float, bool countEmit) {
    const TourParams& tp = sceneParams<TourParams>();
    V3 sky = lerp(v3(0.55f, 0.70f, 0.95f), v3(0.10f, 0.25f, 0.65f), powf(clampf(r.d.y, 0.f, 1.f), 0.5f)) * 0.25f;
    if (countEmit && dot(r.d, P.lights[SUN].p) > P.lights[SUN].r) sky = sky + P.lights[SUN].L;   // the sun's disc: light SUN is a dirLight
    return sky * tp.skyScale;
  }
  static constexpr int SUN = 1;   // the sun's index in m.light order (see TourScene::build)

  // A Scene Pattern: paints Surf (alb, rough, em, n, type ...) from the object-space position s.po.  Runs before
  // Ember turns the shading normal to face the eye, so tilting s.n here is safe.
  static __device__ __forceinline__ void pattern(int id, const Mat& M, int mat, Surf& s, bool tri, const M34& F, float time) {
    if (id == P_RINGS) {   // concentric rings about the y axis, a and b alternating; p0 = ring width
      float r = sqrtf(s.po.x * s.po.x + s.po.z * s.po.z);
      s.alb = (((int)floorf(r / M.p0)) & 1) ? M.a : M.b;
    } else if (id == P_LATTICE) {   // a pane with square holes: bars block camera rays (trans = 0) and shadow rays (below)
      float fu = fract(s.u * 8.f), fv = fract(s.v * 8.f);
      s.trans = (fminf(fu, 1 - fu) > 0.12f && fminf(fv, 1 - fv) > 0.12f) ? M.b : v3(0);
    }
  }
  // A shadow ray through a see-through surface of a Scene Pattern: its tint, given the surface's uv (here the bars)
  static __device__ __forceinline__ V3 shadowTint(int mat, const Mat& M, float u, float v, V3 tr) {
    if (M.pattern == P_LATTICE) { float fu = fract(u * 8.f), fv = fract(v * 8.f); if (!(fminf(fu, 1 - fu) > 0.12f && fminf(fv, 1 - fv) > 0.12f)) tr = v3(0); }
    return tr;
  }
  // Last say on a hit, before it is lit.  It runs AFTER the eye-facing normal fix, so a normal changed here must
  // still face the eye (dot(s.n, -ray.d) > 0), or the surface goes black there.  Here: glitter, a random tilt of a few degrees.
  static __device__ __forceinline__ void surface(Surf& s, Rnd& R) {
    if (s.type == M_PLASTIC && s.ior > 2.0f) {   // ior is unused by plastic: the Scene uses it as a flag
      V3 t = norm(v3(R.f() - 0.5f, R.f() - 0.5f, R.f() - 0.5f));
      V3 n2 = norm(s.n + t * 0.15f);
      if (dot(n2, s.ng) > 0.2f) s.n = n2;
    }
  }
};

// ---------------------------------------------------------------------------------------- the Scene
struct TourScene : TourDevice {
  static constexpr float fps = 24, duration = 1;      // 24 frames: a one-second turntable
  static constexpr float shutter = 0.5f / fps;        // optional: seconds the shutter is open (default: half a frame)

  int L_LAMP = 0, L_SUN = 1, L_SOFT = 2, L_SPOT = 3, L_BEAD = 4;   // places in Model::lights: the order of m.light() below
  float orbit = 0.0f;   // a Scene option (--orbit DEGREES: where the camera starts)

  static void polygonStar(std::vector<float>& xy, int n, float r0, float r1) {
    for (int i = 0; i < 2 * n; i++) { float a = i * PI / n, r = (i & 1) ? r0 : r1; xy.push_back(r * cosf(a)); xy.push_back(r * sinf(a)); }
  }

  void build(Model& m) {
    // ---- materials: add(name, type, a, rough, pattern, b, e, p0, ior, flags)
    int floorM = m.add("floor", M_DIFFUSE, v3(0.55f, 0.40f, 0.26f), 0.5f, P_PLANKS, v3(0.30f, 0.20f, 0.12f), v3(0), 0.20f);   // p0 board width
    m.mats[floorM].p1 = 1.2f;                                                                                              // p1 board length
    int wallM = m.add("wall", M_DIFFUSE, v3(0.62f, 0.30f, 0.24f), 0.5f, P_BRICK);
    int checkM = m.add("check", M_DIFFUSE, v3(0.8f), 0.5f, P_CHECK, v3(0.15f), v3(0), 0.05f);
    int stripM = m.add("stripes", M_DIFFUSE, v3(0.8f, 0.1f, 0.1f), 0.5f, P_STRIPES, v3(0.95f), v3(0), 0.04f);
    int dotsM = m.add("dots", M_DIFFUSE, v3(0.1f, 0.3f, 0.7f), 0.5f, P_DOTS, v3(0.95f, 0.9f, 0.2f), v3(0), 0.04f);
    int woodM = m.add("wood", M_PLASTIC, v3(0.55f, 0.35f, 0.18f), 0.35f, P_WOOD, v3(0.25f, 0.13f, 0.06f));
    int barkM = m.add("bark", M_DIFFUSE, v3(0.30f, 0.22f, 0.15f), 0.9f, P_BARK);
    int ringM = m.add("rings", M_DIFFUSE, v3(0.9f, 0.9f, 0.85f), 0.5f, P_RINGS, v3(0.1f, 0.3f, 0.5f), v3(0), 0.02f);
    int metalM = m.add("steel", M_METAL, v3(0.9f, 0.9f, 0.92f), 0.25f);
    int brassM = m.add("brass", M_METAL, v3(1.0f, 0.78f, 0.34f), 0.15f);
    int mirrorM = m.add("mirror", M_METAL, v3(0.95f), 0.0f);
    int glassM = m.add("glass", M_GLASS, v3(1), 0.0f, P_NONE, v3(0.9f, 1.0f, 0.95f), v3(0), 0, 1.5f);
    int paneM = m.add("lattice", M_THIN, v3(1), 0.0f, P_LATTICE, v3(0.9f, 0.95f, 1.0f));
    int leafM = m.add("leaf", M_TRANSLUCENT, v3(0.12f, 0.45f, 0.12f), 0.5f, P_NONE, v3(0.10f, 0.40f, 0.08f));
    int velvM = m.add("velvet", M_VELVET, v3(0.45f, 0.04f, 0.22f));
    int glitM = m.add("glitter", M_PLASTIC, v3(0.1f, 0.1f, 0.45f), 0.3f, P_NONE, v3(0), v3(0), 0, 2.5f);   // ior > 2: the surface hook's flag
    int glowM = m.add("glow", M_DIFFUSE, v3(0.1f), 0.5f, P_NONE, v3(0), v3(0.0f, 2.0f, 0.5f));              // a glowing surface that lights nothing else
    int fireM = m.add("fire", M_ADDITIVE, v3(0), 0.5f, P_NONE, v3(0), v3(6.0f, 2.0f, 0.3f));                // passes rays on, adds light
    int lampM = m.add("lamp", M_EMIT, v3(0), 0.5f, P_NONE, v3(0), v3(0), 0, 1.5f, MF_NEE);                  // the visible face of the sphere light
    int seeM = m.add("window", M_DIFFUSE, v3(0.05f), 0.5f, P_NONE, v3(1.0f, 0.8f, 0.4f), v3(3.0f, 2.2f, 1.2f), 0, 1.5f, MF_SEETHRU);   // see MatFlags
    m.glow("window", seeM);   // --lights window: this emission alone

    // an image texture: written here so the Scene has no assets; m.texture() returns its index, P_IMAGE's p0
    std::filesystem::create_directories("out");
    { const int N = 64; std::vector<unsigned char> img(N * N * 3);
      for (int y = 0; y < N; y++) for (int x = 0; x < N; x++) { bool on = ((x / 8) + (y / 8)) & 1; img[(y * N + x) * 3] = on ? 230 : 30; img[(y * N + x) * 3 + 1] = (unsigned char)(x * 4); img[(y * N + x) * 3 + 2] = (unsigned char)(y * 4); }
      ember::writePNG("out/tour_tex.png", img.data(), N, N); }
    int imgM = m.add("image", M_DIFFUSE, v3(1), 0.5f, P_IMAGE, v3(0), v3(0), (float)m.texture("out/tour_tex.png"));
    m.mats[imgM].p4 = 0.8f;   // P_IMAGE brightness scale

    // ---- the room: a floor and a back wall (a quad is two triangles; two-sided, so the winding does not matter)
    quad(m.stat, v3(-4, 0, 3), v3(4, 0, 3), v3(4, 0, -2.4f), v3(-4, 0, -2.4f), floorM);
    quad(m.stat, v3(-4, 0, -2.4f), v3(4, 0, -2.4f), v3(4, 2.5f, -2.4f), v3(-4, 2.5f, -2.4f), wallM);

    quad(m.stat, v3(1.8f, 0.9f, -2.39f), v3(2.6f, 0.9f, -2.39f), v3(2.6f, 1.8f, -2.39f), v3(1.8f, 1.8f, -2.39f), seeM);   // a lit window: emits (e), and shadow rays pass it tinted by b

    // ---- the Modelling toolkit: one shape per plinth, plinths 0.6 m apart along x.  Each shape is built about its own origin
    // and placed with a transform: Mt (translate), Mry (turn about y), Ms (scale) ... multiplied; A * B applies B first.
    auto px = [](int i) { return (i - 5) * 0.6f; };   // the plinth's x
    auto at = [&](int i) { return Mt(v3(px(i), 0.15f, 0)); };
    for (int i = 0; i < 11; i++) box(m.stat, at(i), v3(0, -0.075f, 0), v3(0.22f, 0.075f, 0.22f), i & 1 ? checkM : woodM);   // box: flat normals
    int k = 0;
    roundBox(m.stat, at(k++), v3(0, 0.12f, 0), v3(0.15f, 0.12f, 0.15f), 0.03f, stripM);                                       // every edge rounded to r
    rbox(m.stat, at(k++), v3(0, 0.13f, 0), v3(0.13f), 0.35f, metalM);                                                         // superquadric: e 0.1..0.3 boxy, 1 ellipsoid
    ringSweep(m.stat, at(k++), v3(0, 0.03f, 0), 0.06f, 0.03f, 0.08f, 0.03f, 0.03f, 0.01f, brassM);                           // a ring round a rounded rectangle
    cyl(m.stat, at(k++), 0.09f, 0.0f, 0.3f, dotsM);                                                                           // cylinder with caps
    { std::vector<float> r{0.0f, 0.10f, 0.10f, 0.06f, 0.05f, 0.07f, 0.0f}, y{0.0f, 0.0f, 0.04f, 0.15f, 0.22f, 0.30f, 0.30f};   // a lathe: profile (r, y), bottom to top
      revolve(m.stat, at(k++), 40, r, y, glassM); }                                                                           // outward-facing: a closed glass solid
    { std::vector<V3> pts; std::vector<float> rad;                                                                            // a tube along a curve, radius per point
      for (int i = 0; i <= 60; i++) { float t = i / 60.0f; pts.push_back(v3(px(k) + 0.12f * cosf(t * 12.f), 0.18f + t * 0.3f, 0.12f * sinf(t * 12.f))); rad.push_back(0.012f * (1.2f - t)); }
      tube(m.stat, pts, rad, 8, mirrorM, /*caps=*/true); k++; }
    { std::vector<float> xy; polygonStar(xy, 5, 0.06f, 0.14f);                                                                // extrude a 2D polygon along z
      extrude(m.stat, at(k++) * Mt(v3(0, 0.16f, 0)), xy, 0.03f, glitM); }
    param(m.stat, at(k++), 32, 32, barkM, [](float u, float v) {                                                              // any surface P(u, v), u v in [0, 1]
      float th = u * 6.2831853f, ph = v * 6.2831853f; float R = 0.09f + 0.035f * cosf(ph);
      return v3(R * cosf(th), 0.13f + 0.035f * sinf(ph), R * sinf(th)); });                                                   // a torus (a bad one: see the skill about facing)
    { Mesh a; box(a, Mid(), v3(0), v3(0.06f), leafM); Mesh b; box(b, Mid(), v3(0), v3(0.06f), velvM);
      append(m.stat, a, at(k) * Mt(v3(-0.06f, 0.07f, 0))); append(m.stat, b, at(k) * Mt(v3(0.06f, 0.07f, 0)) * Mry(0.5f)); k++; }   // append: copy a Mesh under a transform
    quad(m.stat, v3(px(k) - 0.15f, 0.15f, 0.2f), v3(px(k) + 0.15f, 0.15f, 0.2f), v3(px(k) + 0.15f, 0.45f, 0.2f), v3(px(k) - 0.15f, 0.45f, 0.2f), paneM); k++;   // a see-through lattice
    { Rng g(7); for (int i = 0; i < 5; i++) m.sph.push_back(SphH{v3(px(k) + g.r(-0.12f, 0.12f), 0.35f + 0.08f * i, g.r(-0.1f, 0.1f)), 0.05f, i == 0 ? glowM : imgM, -1}); }   // static spheres

    // ---- a moving part: a prototype is built in its own frame; instances() places it each frame
    Proto fan;
    for (int b = 0; b < 4; b++) { Mesh blade; box(blade, Mid(), v3(0.14f, 0, 0), v3(0.12f, 0.004f, 0.03f), metalM); append(fan.m, blade, Mry(b * 1.5707963f)); }
    fan.s.push_back(SphH{v3(0), 0.02f, brassM, -1});   // a prototype may hold spheres too
    m.protos["fan"] = fan;
    Proto flame; { Mesh c; quad(c, v3(0, 0, 0), v3(0.05f, 0, 0), v3(0.05f, 0.1f, 0), v3(0, 0.1f, 0), fireM); flame.m = c; }
    m.protos["flame"] = flame;

    // ---- lights are declared here (groups for --lights, a weight, near); frame() says what each looks like.  Their order is their index
    L_LAMP = m.light({"lamp"});                       // a sphere light with a visible face: m.sph below
    L_SUN = m.light({"sun"});                         // a distant light
    L_SOFT = m.light({"softbox"}, 1.0f);              // a quad
    L_SPOT = m.light({"spot"});                       // a spot with Haze
    L_BEAD = m.light({"bead"}, 1.0f, /*near=*/true);  // a small light in the near-light grid: it must not move
    m.sph.push_back(SphH{v3(-1.9f, 1.3f, 0.4f), 0.08f, lampM, L_LAMP});   // Sph.light = the light's index: the lamp's visible face
    m.grid.lo = v3(0.5f, 0, -0.5f); m.grid.cell = 0.1f; m.grid.nx = 20; m.grid.ny = 10; m.grid.nz = 10; m.grid.K = 4; m.grid.radius = 0.5f;
  }

  // the moving parts at time t: {prototype, object-to-world}; the same list, in the same order, every time.  Ember calls this at
  // t and t + shutter and blends the transforms per pixel sample: that is the motion blur.
  void instances(float t, std::vector<PlacedInst>& out) {
    out.push_back({"fan", Mt(v3(0, 1.0f, -1.0f)) * Mrz(t * 6.2831853f * 0.5f)});   // a quarter turn per second
    out.push_back({"flame", Mt(v3(0.9f, 0.3f, 0.1f))});
  }

  Camera camera(float t) {   // position, target, vertical field of view (degrees), aperture radius (m; 0 = pinhole), focus distance (m)
    float a = (orbit + 30.0f * t) * 3.14159265f / 180.0f;
    V3 pos = v3(2.5f * sinf(a), 1.5f, 5.0f * cosf(a)), tgt = v3(0, 0.3f, 0);
    return Camera{pos, tgt, 50, 0.0f, len(tgt - pos)};
  }
  float exposure(float) { return 0.8f; }

  void frame(float t, ember::Frame& f) {
    f.lights[L_LAMP] = ember::sphereLight(v3(-1.9f, 1.3f, 0.4f), 0.08f, v3(14.0f, 11.0f, 7.0f));
    f.lights[L_SUN] = ember::dirLight(norm(v3(-0.4f, 0.8f, 0.5f)), 0.0093f, v3(1500.0f, 1350.0f, 1100.0f));   // direction TOWARDS the light, half angle, radiance
    f.lights[L_SOFT] = ember::quadLight(v3(0, 2.2f, 0.4f), v3(1.2f, 0, 0), v3(0, 0, 0.8f), v3(3.0f, 3.0f, 3.2f));   // centre, two edge vectors (full length), radiance; faces cross(e1, e2): down
    V3 from = v3(1.8f, 1.6f, 1.0f), to = v3(0.9f, 0.3f, 0.1f);
    ember::spot(f.lights[L_SPOT] = ember::sphereLight(from, 0.02f, v3(900.0f, 700.0f, 480.0f)), norm(to - from), 0.30f, 0.18f);   // axis, outer, inner half angles
    f.haze(L_SPOT, 0.8f);   // dust in the spot's cone
    f.lights[L_BEAD] = ember::sphereLight(v3(1.0f, 0.5f, 0.2f), 0.01f, v3(20.0f, 4.0f, 4.0f));
    f.mats[f.model.M("glow")].e = v3(0.0f, 2.0f, 0.5f) * (0.6f + 0.4f * sinf(t * 6.2831853f));   // animate a material through its copy in f.mats
    f.params(TourParams{f.on("emit") ? 1.0f : 0.0f, sinf(t * 6.2831853f)});   // the Scene's parameters, read on the GPU by sceneParams<TourParams>().
    // The sky is the Scene's own hook, so it joins --lights only if the Scene says so: here it is in the group "emit"
    f.look.bloom = 0.06f;                              // grain, bloom and a colour cast
  }

  void options(ember::Cli& cli) {
    cli.opt("--orbit", "DEG", "where the camera starts, in degrees about the y axis", [this](const char* v) { orbit = (float)atof(v); });
  }
};

// A hook with a wrong signature is silently ignored, so say you expect each one to be found: these fail to compile if not
static_assert(has_environment<TourScene>::value && has_pattern<TourScene>::value && has_shadowTint<TourScene>::value &&
              has_surface<TourScene>::value, "a device hook of TourScene has the wrong signature (see ember/kernel.cuh)");
static_assert(ember::has_host_frame<TourScene>::value && ember::has_host_exposure<TourScene>::value && ember::has_host_options<TourScene>::value,
              "a host hook of TourScene has the wrong signature (see ember/run.h)");

int main(int c, char** v) { return ember::run<TourScene>(c, v); }
