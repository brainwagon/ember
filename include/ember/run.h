// run.h - Ember's driver and the host side of the Scene interface.
//
//   #include <ember/run.h>
//   struct MyScene { ... };
//   int main(int c, char** v) { return ember::run<MyScene>(c, v); }
//
// ember::run<S> owns everything generic: the command line (--help lists it), uploading, one BLAS per prototype
// and a TLAS built every frame, the light alias table and near-light grid, the pass loop, post, the denoisers
// (a-trous, OIDN), output and the timing line.  A Scene S is a default-constructible type, built into the
// binary with ember/bin/ember-build.  It has a device side (static __device__ hooks, see kernel.cuh) and this
// host side.  Units: metres, y up, right-handed, linear Rec.709, time in seconds.
//
//   required
//     static constexpr float fps, duration;      frames per second; length in seconds
//     void   build(Model& m);                    once, before anything is uploaded: fill the Model (model.h)
//                                                with m.stat (static triangles), m.sph (static spheres), m.protos
//                                                (the geometry of moving parts, each in its own frame), named
//                                                materials (m.add), image textures (m.texture), named lights
//                                                (m.light(groups, weight, near): the Scene fills in what they
//                                                look like in frame()), m.glow(group, mat) to put a glowing
//                                                material in a --lights group, m.grid (the near-light grid:
//                                                lights with near = true must not move), m.envMap(path, scale,
//                                                rotationY) for an HDRI Environment (below).
//                                                A sphere with light >= 0 is the visible face of that light.
//     void   instances(float t, std::vector<PlacedInst>& out);
//                                                the moving parts at time t: {prototype name, object-to-world}.
//                                                Ember calls it at shutter open (t) and close (t + shutter) and
//                                                blends the two transforms, so keep the order of out fixed.
//     Camera camera(float t);                    {pos, tgt, fov, aperture, focus}, also asked at t + shutter:
//                                                fov is vertical, in degrees; aperture is the radius of the lens in
//                                                metres (0: pinhole, no depth of field); focus is a distance in metres
//   optional (found by name, as the device hooks are)
//     static constexpr float shutter;            seconds open; default half a frame (--shutter overrides)
//     void   frame(float t, Frame& f);           per frame, once: animate f.mats (a copy of m.mats; look names up
//                                                with f.model.M(name)) and f.lights (one per m.light, all zero;
//                                                set them with sphereLight/dirLight/quadLight/spot), set the Scene
//                                                parameters with f.params(your struct), and f.haze(light, sigma) for each
//                                                spot light whose beam shows (a Haze: types.h), and f.look (grain,
//                                                bloom, colour cast).
//                                                f.on("group") is false while --lights switches that group off.
//                                                Ember applies --lights and --matmask after this returns.
//     float  exposure(float t);                  multiplies --exposure (default 1)
//     float  fade(float t);                      0 black .. 1 (default 1)
//     void   options(Cli& cli);                  register the Scene's own --options and commands
//
// Lights.  sphereLight (a ball with radiance L; spot() makes it a cone), dirLight (a distant disc, the sun) and
// quadLight (a rectangle: a centre and two edge vectors, one- or two-sided).  Each is sampled directly (resampled
// importance sampling over candidates picked by power) and is an emitter a ray can see.  Counting follows one rule,
// so nothing is counted twice or missed: a camera ray, or one that has only been mirrored, refracted or passed
// through (a delta event), counts the emitter it hits; a ray that scattered off a diffuse or glossy surface does
// not, because light sampling at that surface already covers it.  A sphere light is seen as a sphere with
// Sph.light >= 0 (the Scene places it); a quad light is not geometry: rays test it directly, it casts no shadow, and
// the back of a one-sided one is not there.  Both are in the Light groups the Scene gave them.
//
// The Environment.  Rays that leave the geometry see the Scene's `environment` hook (kernel.cuh) if it has one,
// else the map of m.envMap(path, scale, rotationY): an equirectangular .exr (tinyexr) or Radiance .hdr (stb), linear
// rgb times scale.  Orientation, y up: the middle of the image looks along -z, u grows towards +x (seen from inside, the
// picture is not mirrored), the top row is straight up, and rotationY (radians, anticlockwise from above) turns the sky.
// With a hook the hook decides what rays see, and the map still lights the Scene: the hook may add the map to
// what it returns with envRadiance(dir), only when its countEmit argument is true (as for any light that is sampled
// directly).  The map is a light: picked by its mean radiance among the others, then sampled half by luminance x
// sin(theta) (a 2D CDF built on the host) and half by the BSDF, which are weighed against each other (balance
// heuristic), so a sun in the sky casts a sharp shadow and glossy surfaces reflect the sky without noise.  A ray that
// scattered on and misses does not count it (the rule above).  --lights keeps it with the group "env" or "emit".
//
// Diagnostics on stderr: `frame N: K NaN samples zeroed` when the kernel had to clear NaN radiance (K samples), and a warning
// before a frame whose buffers do not fit in free video memory (see the allocation below).
// The command line (see Cli::usage for the list) is owned by Ember; a Scene adds to it with cli.opt (a
// value or a flag) and cli.command (runs after build(), then the program exits).
//
// Files.  --out, --hdr and --nrm pick the format from the extension (image_io.h, mesh_io.h):
//   --out  .png  8-bit display image (sRGB, after bloom, tone curve and grain)
//          .ppm  the same as binary PPM (also what any other extension gets)
//          .exr  linear half-float RGB: radiance x exposure, before bloom and tone mapping (what --hdr writes)
//          .pfm  the same as 32-bit float PFM
//   --hdr, --nrm  .exr or .pfm (anything but .exr, .png is a .pfm); .png is an 8-bit preview (--hdr: sRGB of the
//          radiance clamped to 0..1; --nrm: n / 2 + 1/2)
// Environment maps, m.envMap(file): .exr (half or float) or Radiance .hdr, float rgb, top row first.
// Image textures, m.image(name, file) (a P_IMAGE material; m.texture(file) is the index alone): .png, .jpg (stb_image) or
// binary .ppm; 8-bit sRGB texels, row 0 at the top (a P_IMAGE pattern reads uv with v = 1 at the top; quad() gives its
// corners (0,0) (1,0) (1,1) (0,1), so the image shows once, upright).  Meshes: ember/mesh_io.h loads and saves OBJ and PLY on
// the toolkit's Mesh; examples/mesh.cu shows both.
#pragma once
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <strings.h>
#include <string>
#include <vector>
#include <chrono>
#include <functional>
#include <algorithm>
#include <type_traits>
#include "model.h"
#include "bvh.h"
#include "kernel.cuh"
#include "post.cuh"
#include "image_io.h"
#ifdef HAVE_OIDN
#include <OpenImageDenoise/oidn.h>
#endif

#define EMBER_CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { fprintf(stderr, "CUDA %s at %s:%d\n", cudaGetErrorString(e), __FILE__, __LINE__); exit(1); } } while (0)

#ifdef __CUDACC__
#define EMBER_LAUNCH_RENDER(S, gs, bs) renderKernel<S><<<gs, bs>>>()
#define EMBER_LAUNCH_RESOLVE(gs, bs, Q) kResolve<<<gs, bs>>>(Q)
#define EMBER_LAUNCH_DESPECKLE(gs, bs, Q, cur, nxt, factor, floorv) kDespeckle<<<gs, bs>>>(Q, cur, nxt, factor, floorv)
#define EMBER_LAUNCH_REMOD(gs, bs, Q, cur, oIn) kRemod<<<gs, bs>>>(Q, cur, oIn)
#define EMBER_LAUNCH_ATROUS(gs, bs, Q, cur, nxt, step) kAtrous<<<gs, bs>>>(Q, cur, nxt, step)
#define EMBER_LAUNCH_COMBINE(gs, bs, Q, cur, remod) kCombine<<<gs, bs>>>(Q, cur, remod)
#define EMBER_LAUNCH_DOWN(gsS, bs, Q) kDown<<<gsS, bs>>>(Q)
#define EMBER_LAUNCH_BLUR(gsS, bs, w, h, in, out, sig, horiz) kBlur<<<gsS, bs>>>(w, h, in, out, sig, horiz)
#define EMBER_LAUNCH_TONE(gs, bs, Q) kTone<<<gs, bs>>>(Q)
#define EMBER_LAUNCH_DEBUG(gs, bs, Q, view) kDebug<<<gs, bs>>>(Q, view)
#else
#define EMBER_LAUNCH_RENDER(S, gs, bs) launchRenderKernel<S>(W, H)
#define EMBER_LAUNCH_RESOLVE(gs, bs, Q) launchResolve(Q)
#define EMBER_LAUNCH_DESPECKLE(gs, bs, Q, cur, nxt, factor, floorv) launchDespeckle(Q, cur, nxt, factor, floorv)
#define EMBER_LAUNCH_REMOD(gs, bs, Q, cur, oIn) launchRemod(Q, cur, oIn)
#define EMBER_LAUNCH_ATROUS(gs, bs, Q, cur, nxt, step) launchAtrous(Q, cur, nxt, step)
#define EMBER_LAUNCH_COMBINE(gs, bs, Q, cur, remod) launchCombine(Q, cur, remod)
#define EMBER_LAUNCH_DOWN(gsS, bs, Q) launchDown(Q)
#define EMBER_LAUNCH_BLUR(gsS, bs, w, h, in, out, sig, horiz) launchBlur(w, h, in, out, sig, horiz)
#define EMBER_LAUNCH_TONE(gs, bs, Q) launchTone(Q)
#define EMBER_LAUNCH_DEBUG(gs, bs, Q, view) launchDebug(Q, view)
#endif

namespace ember {

// ------------------------------------------------------------------ what a Scene sees
// Lights as a Scene's frame() sets them
inline Light sphereLight(V3 p, float r, V3 L) { Light l{}; l.p = p; l.r = r; l.L = L; l.type = L_SPHERE; l.cosOuter = -2; l.pad0 = -1; return l; }
inline Light dirLight(V3 dir, float halfAngle, V3 L) { Light l{}; l.p = dir; l.r = cosf(halfAngle); l.L = L; l.type = L_DIR; l.cosOuter = -2; l.pad0 = -1; return l; }
// a rectangular area light: centre, the two edge vectors (full length: it spans c +- e1/2 +- e2/2) and radiance.  It
// emits from the side cross(e1, e2) points to; twoSided also from the back.  Not geometry: camera and bounce rays see
// its radiance (a quad light facing them), shadow rays and other surfaces ignore it
inline Light quadLight(V3 c, V3 e1, V3 e2, V3 L, bool twoSided = false) { Light l{}; l.p = c; l.sdir = e1; l.e2 = e2; l.L = L; l.type = L_QUAD; l.cosOuter = -2; l.pad0 = -1; l.twoSided = twoSided; return l; }
inline Light& spot(Light& l, V3 axis, float outer, float inner) { l.sdir = axis; l.cosOuter = cosf(outer); l.cosInner = cosf(inner); return l; }
// a quad light the camera does not see (a softbox that comes into a wide or orbiting shot): it still lights the scene,
// shows in mirrors and glass and to every ray that has scattered; only rays straight from the camera pass through it.
// (Such a ray also misses any quad light behind it: quadHit keeps the nearest one.)
inline Light hidden(Light l) { l.camHidden = 1; return l; }

// is `name` in the comma list `set` (names, light indices or ranges "a-b" of them; idx < 0: no index)
inline bool inList(const std::string& set, const char* name, int idx) {
  size_t a = 0;
  while (a <= set.size()) {
    size_t b = set.find(',', a); if (b == std::string::npos) b = set.size();
    std::string tok = set.substr(a, b - a);
    if (name && tok == name) return true;
    if (idx >= 0 && !tok.empty() && isdigit((unsigned char)tok[0])) {
      int lo = 0, hi = 0; if (sscanf(tok.c_str(), "%d-%d", &lo, &hi) < 2) hi = lo;
      if (idx >= lo && idx <= hi) return true;
    }
    a = b + 1;
  }
  return false;
}

// the finish a Scene can set per frame in frame(): film grain (amplitude, display units), bloom (the share of
// the blurred image added back) and a colour cast, a multiplier per channel (1,1,1: none)
struct Look { float grain = 0.012f, bloom = 0.09f; V3 grade = {1, 1, 1}; };
struct Frame {
  float t; int index; const Model& model;
  std::vector<Mat> mats;       // the materials this frame (a copy of model.mats)
  std::vector<Light> lights;   // the lights this frame, one per model.lights
  std::vector<Haze> hazes;     // the hazed spot lights (add with haze())
  alignas(16) float scene[16] = {};
  const std::string& lightSet;
  Look look;                   // the finish (post)
  float envScale = -1;         // the Environment map's brightness this frame (negative: the Model's envMap scale)
  // light `light` (a spot: see spot()) carries a haze of density sigma per metre, followed reach metres from the camera
  void haze(int light, float sigma, float reach = 3.0f) { hazes.push_back(Haze{light, sigma, reach}); }
  bool on(const char* group) const { return lightSet.empty() || inList(lightSet, group, -1); }
  template <class S> void params(const S& s) { static_assert(sizeof(S) <= sizeof(scene), "the Scene's parameters do not fit in Params::scene"); memcpy(scene, &s, sizeof s); }
};

// ------------------------------------------------------------------ the command line
struct Args {
  int W = 1920, H = 1080, spp = 64, pass = 4, from = 0, to = -1, still = -1, step = 1, debug = 0, maxDepth = 2;
  unsigned seed = 0;                       // offsets the path-sampling seed (0: the Scene's own noise); post grain is unaffected
  std::string out, pipe, hdr, nrm, denoiser = "atrous", lights, maskMat;
  int strategy = STRAT_MIS;                // how a diffuse or glossy vertex finds the lights (--strategy)
  bool despeckle = true;                   // post's firefly clamp (--despeckle off: measure the raw noise)
  float exposure = 1.0f, time = -1.0f;
  float shutter = -1.0f;                   // seconds open (--shutter); < 0: the Scene's own
  bool camOverride = false; V3 cp, ct; float fov = 50, aperture = 0, roll = 0;
};
struct Cli {
  Args args;
  struct Opt { std::string name, arg, help; std::function<void(const char*)> fn; bool command, scene; };
  std::vector<Opt> opts; bool sceneOpts = false;
  // --name ARG (arg non-empty) or a flag (arg empty)
  void opt(const std::string& name, const std::string& arg, const std::string& help, std::function<void(const char*)> fn) { opts.push_back({name, arg, help, fn, false, sceneOpts}); }
  // like opt, but runs after build() and the program then exits
  void command(const std::string& name, const std::string& arg, const std::string& help, std::function<void(const char*)> fn) { opts.push_back({name, arg, help, fn, true, sceneOpts}); }
  // what --debug N shows (index = DebugView, types.h); all but 0 read the buffers of the last frame
  static constexpr const char* debugViews[DBG_COUNT] = {
    "the finished render (default)",
    "albedo at the first diffuse hit (black where the path meets none: mirror, sky)",
    "shading normal at the first diffuse hit, world space, as rgb = (n + 1) / 2",
    "distance from the camera to the first surface: white near, black for a miss",
    "radiance reached before the first diffuse hit: lights, glow, Environment, haze, seen directly or in mirrors and glass",
    "diffuse lighting before the albedo is applied (irradiance-like: what the denoiser filters)"};
  void usage(const char* prog) const {
    fprintf(stderr, "usage: %s [options]\n", prog);
    for (int sc = 0; sc < 2; sc++) {
      if (sc) fprintf(stderr, "\nScene options:\n"); else fprintf(stderr, "\nEmber options:\n");
      for (auto& o : opts) if (o.scene == (bool)sc) {
        std::string l = "  " + o.name + (o.arg.empty() ? "" : " " + o.arg);
        fprintf(stderr, "%-34s %s\n", l.c_str(), o.help.c_str());
      }
    }
    fprintf(stderr, "\nDebug views (--debug N; the picture shows a buffer instead, .ppm, .png and --pipe output only):\n");
    for (int k = 0; k < DBG_COUNT; k++) fprintf(stderr, "  %d  %s\n", k, debugViews[k]);
  }
  void builtins() {
    Args& A = args;
    opt("--still", "N", "render frame N only", [&](const char* v) { A.still = atoi(v); });
    opt("--frames", "A-B", "render frames A to B (default: the whole Scene)", [&](const char* v) { int a = 0, b = -1; int n = sscanf(v, "%d-%d", &a, &b); if (n < 2) b = a; A.from = a; A.to = b; });
    opt("--step", "N", "with --frames, every Nth frame", [&](const char* v) { A.step = std::max(1, atoi(v)); });
    opt("--spp", "N", "paths per pixel (64)", [&](const char* v) { A.spp = atoi(v); });
    opt("--depth", "N", "diffuse or glossy bounces per path (2: direct light plus one bounce; 1: direct light only)", [&](const char* v) { A.maxDepth = std::max(1, atoi(v)); });
    opt("--pass", "N", "paths per pixel per kernel launch (4)", [&](const char* v) { A.pass = std::max(1, atoi(v)); });
    opt("--size", "WxH", "image size (1920x1080)", [&](const char* v) { if (sscanf(v, "%dx%d", &A.W, &A.H) != 2) { fprintf(stderr, "bad --size %s (WxH)\n", v); exit(2); } });
    opt("--cam", "px,py,pz,tx,ty,tz[,fov[,aperture[,roll]]]", "camera by position, target, vertical FOV in degrees (50), aperture radius in metres (0: pinhole) and roll in degrees (0: level)", [&](const char* v) {
      float c[9] = {0}; sscanf(v, "%f,%f,%f,%f,%f,%f,%f,%f,%f", c, c + 1, c + 2, c + 3, c + 4, c + 5, c + 6, c + 7, c + 8);
      A.camOverride = true; A.cp = v3(c[0], c[1], c[2]); A.ct = v3(c[3], c[4], c[5]); A.fov = c[6] > 0 ? c[6] : 50; A.aperture = c[7]; A.roll = c[8]; });
    opt("--shutter", "S", "seconds the shutter is open, for motion blur (the Scene's, default half a frame; 0: none, a sharp still)",
        [&](const char* v) { A.shutter = fmaxf((float)atof(v), 0.0f); });
    opt("--time", "T", "show the Scene at time T seconds, whatever the frame number", [&](const char* v) { A.time = (float)atof(v); });
    opt("--out", "PATH", "output by extension: .png or .ppm display frames, .exr or .pfm linear HDR (radiance x exposure); %04d is the frame number", [&](const char* v) { A.out = v; });
    opt("--pipe", "\"CMD\"", "send raw rgb24 display frames to the stdin of CMD instead of a file (CMD must know the size)", [&](const char* v) { A.pipe = v; });
    opt("--denoiser", "oidn|atrous|none", "denoiser (atrous)", [&](const char* v) { A.denoiser = v; });
    opt("--exposure", "X", "multiply the Scene's exposure", [&](const char* v) { A.exposure = (float)atof(v); });
    opt("--debug", "N", "show debug view N instead of the render (0-5, listed below)", [&](const char* v) {
      A.debug = atoi(v); if (A.debug < 0 || A.debug >= DBG_COUNT) { fprintf(stderr, "bad --debug %s (0-%d, see --help)\n", v, DBG_COUNT - 1); exit(2); } });
    opt("--hdr", "PATH", "also write linear radiance x exposure, before bloom and tone mapping: .exr (half float), .pfm, or .png (8-bit sRGB preview)", [&](const char* v) { A.hdr = v; });
    opt("--nrm", "PATH", "also write the first-hit shading normals: .exr (half float), .pfm, or .png (n/2 + 1/2)", [&](const char* v) { A.nrm = v; });
    opt("--seed", "N", "offset the path-sampling seed (0)", [&](const char* v) { A.seed = (unsigned)strtoul(v, nullptr, 10); });
    opt("--lights", "G1,G2,...", "keep only these light groups (the Scene's names, or indices and ranges a-b); emit: every other glowing material and the Environment; env: the Environment map alone", [&](const char* v) { A.lights = v; });
    opt("--strategy", "mis|light|bsdf|headlight", "how a diffuse or glossy surface finds the lights (mis): mis: at metal and plastic, light sampling and the scattered ray weighed by multiple importance sampling (quads, sphere lights with a face, the Environment map); light: light sampling; bsdf: only the scattered ray, which counts every emitter it hits; headlight: fast primary-ray camera-headlight diffuse preview (no shadows or bounces)", [&](const char* v) {
      std::string s = v; if (s == "mis") A.strategy = STRAT_MIS; else if (s == "light") A.strategy = STRAT_LIGHT; else if (s == "bsdf") A.strategy = STRAT_BSDF; else if (s == "headlight") A.strategy = STRAT_HEADLIGHT; else { fprintf(stderr, "bad --strategy %s (mis, light, bsdf or headlight)\n", v); exit(2); } });
    opt("--anim", "", "fast motion-check preview: camera-headlight diffuse shading, no secondary rays, no denoiser (2 spp unless --spp is given)", [&](const char*) {
      A.strategy = STRAT_HEADLIGHT; A.denoiser = "none"; A.despeckle = false; if (A.spp == 64) A.spp = 2; });
    opt("--despeckle", "on|off", "post's firefly clamp, before --hdr (on); off keeps the raw samples, for measuring noise", [&](const char* v) {
      std::string s = v; if (s == "on") A.despeckle = true; else if (s == "off") A.despeckle = false; else { fprintf(stderr, "bad --despeckle %s (on or off)\n", v); exit(2); } });
    opt("--matmask", "NAME", "render material NAME as a flat emitter on black: a pixel-coverage mask", [&](const char* v) { A.maskMat = v; });
    opt("--help", "", "this list", [&](const char*) {});
  }
};

// ------------------------------------------------------------------ acceleration structures
struct BlasInfo { int idx; V3 lo, hi; };
struct Accel {
  std::vector<Node> nodes; std::vector<Node4> nodes4; int stackNeed = 0; std::vector<Tri> tris; std::vector<TriS> triS; std::vector<Sph> sph; std::vector<Blas> blas;
  // can a shadow ray pass this material? Must agree with kernel.cuh traceBlas (shadow mode); see MatFlags in types.h
  static bool mayPassShadow(const Mat& M) { return M.type == M_ADDITIVE || M.type == M_THIN || (M.flags & MF_SEETHRU); }
  // the binary BVH just built at bin root `root` (leaves already offset), as 4-wide nodes: the BLAS root
  int addBlas4(int root) { int need; int r4 = collapseBVH4(nodes, root, nodes4, need); stackNeed = std::max(stackNeed, need); return r4; }
  BlasInfo addTriBlas(const Mesh& mIn, const Model& model) {
    Mesh none; if (mIn.t.empty()) none.t.push_back(TriH{});   // a BLAS needs a primitive: a Scene with no static triangles gets one that is never hit
    const Mesh& m = mIn.t.empty() ? none : mIn;
    std::vector<BuildBox> bb(m.t.size());
    for (size_t i = 0; i < m.t.size(); i++) { auto& t = m.t[i]; bb[i].lo = vmin(t.p[0], vmin(t.p[1], t.p[2])); bb[i].hi = vmax(t.p[0], vmax(t.p[1], t.p[2])); }
    std::vector<int> order; int root = (int)nodes.size();
    buildBVH(bb, order, nodes, 4);
    int off = (int)tris.size();
    for (int i = root; i < (int)nodes.size(); i++) if (nodes[i].count > 0) nodes[i].left += off;
    for (int k : order) {
      auto& t = m.t[k];
      Tri T{}; T.v0 = t.p[0]; T.e1 = t.p[1] - t.p[0]; T.e2 = t.p[2] - t.p[0];
      T.flags = mayPassShadow(model.mats[t.mat]) ? TF_SHADOW_PASS : 0;
      tris.push_back(T);
      TriS s; s.n0 = t.n[0]; s.n1 = t.n[1]; s.n2 = t.n[2];
      s.u0 = t.uv[0]; s.v0 = t.uv[1]; s.u1 = t.uv[2]; s.v1 = t.uv[3]; s.u2 = t.uv[4]; s.v2 = t.uv[5]; s.mat = t.mat; s.pad = 0;
      triS.push_back(s);
    }
    blas.push_back(Blas{addBlas4(root), 0, 0, 0});
    return BlasInfo{(int)blas.size() - 1, nodes[root].bmin, nodes[root].bmax};
  }
  BlasInfo addSphBlas(const std::vector<SphH>& sIn, std::vector<int>& remap) {
    std::vector<SphH> one; if (sIn.empty()) one.push_back(SphH{v3(0), 0.0f, 0, -1});   // as above: a Scene with no spheres gets one of radius 0
    const std::vector<SphH>& s = sIn.empty() ? one : sIn;
    std::vector<BuildBox> bb(s.size());
    for (size_t i = 0; i < s.size(); i++) { bb[i].lo = s[i].c - v3(s[i].r); bb[i].hi = s[i].c + v3(s[i].r); }
    std::vector<int> order; int root = (int)nodes.size();
    buildBVH(bb, order, nodes, 2);
    int off = (int)sph.size();
    for (int i = root; i < (int)nodes.size(); i++) if (nodes[i].count > 0) nodes[i].left += off;
    remap.assign(s.size(), -1);
    for (size_t j = 0; j < order.size(); j++) { int k = order[j]; remap[k] = off + (int)j; sph.push_back(Sph{s[k].c, s[k].r, s[k].mat, s[k].light}); }
    blas.push_back(Blas{addBlas4(root), 1, 0, 0});
    return BlasInfo{(int)blas.size() - 1, nodes[root].bmin, nodes[root].bmax};
  }
};

template <class T> T* upload(const std::vector<T>& v) { T* d; EMBER_CK(cudaMalloc(&d, std::max<size_t>(1, v.size()) * sizeof(T))); if (v.size()) EMBER_CK(cudaMemcpy(d, v.data(), v.size() * sizeof(T), cudaMemcpyHostToDevice)); return d; }

// Vose's alias table for picking lights in proportion to w (sum `total`); a light of zero weight is never picked
inline std::vector<LightAlias> buildAlias(const std::vector<float>& w, float total) {
  const int n = (int)w.size();
  std::vector<LightAlias> t(n);
  std::vector<double> s(n); std::vector<int> small, large;
  for (int i = 0; i < n; i++) {
    t[i] = LightAlias{1.0f, i, float(w[i] / total), 0};
    s[i] = double(w[i]) * n / total;
    (s[i] < 1.0 ? small : large).push_back(i);
  }
  while (!small.empty() && !large.empty()) {
    int a = small.back(), b = large.back(); small.pop_back();
    t[a].q = (float)s[a]; t[a].alias = b;
    s[b] -= 1.0 - s[a];
    if (s[b] < 1.0) { large.pop_back(); small.push_back(b); }
  }
  // what is left is 1 up to rounding: keep it, but send a zero-weight light's column to one that shines
  int lit = 0; while (lit < n - 1 && !(w[lit] > 0)) lit++;
  for (int i : small) { if (w[i] > 0) t[i].q = 1.0f; else { t[i].q = 0.0f; t[i].alias = lit; } }
  for (int i : large) t[i].q = 1.0f;
  return t;
}

// The Environment map on the host: the image as float4, and the CDFs envSample (kernel.cuh) walks.  A texel's weight is
// its luminance blurred over 3x3 (so it stays above zero wherever the bilinear lookup can) times sin(theta) of its row.
// meanLum: the radiance averaged over the sphere (before the scale)
struct EnvHost { std::vector<float4> rgb; std::vector<float> cdfRow, cdfCol; int W = 0, H = 0; float meanLum = 0; };
inline bool buildEnv(const std::string& path, EnvHost& e) {
  std::vector<float> px; if (!loadHDRI(path, e.W, e.H, px)) return false;
  const int W = e.W, H = e.H;
  e.rgb.resize((size_t)W * H); std::vector<float> lm((size_t)W * H);
  for (size_t i = 0; i < (size_t)W * H; i++) { e.rgb[i] = make_float4(px[i * 3], px[i * 3 + 1], px[i * 3 + 2], 0); lm[i] = lum(v3(px[i * 3], px[i * 3 + 1], px[i * 3 + 2])); }
  std::vector<double> rowSum(H); double mean = 0, sinSum = 0;
  e.cdfRow.resize((size_t)W * H); e.cdfCol.resize(H);
  std::vector<double> w(W);
  for (int y = 0; y < H; y++) {
    const double sn = sin(M_PI * (y + 0.5) / H);
    for (int x = 0; x < W; x++) {
      double b = 0;
      for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) b += lm[(size_t)std::min(std::max(y + dy, 0), H - 1) * W + (x + dx + W) % W];
      w[x] = b / 9 * sn; mean += lm[(size_t)y * W + x] * sn;
    }
    sinSum += sn * W;
    double acc = 0; for (int x = 0; x < W; x++) acc += w[x];
    rowSum[y] = acc;
    // a black row still gets a CDF: it is never picked, since its column share is 0
    double run = 0;
    for (int x = 0; x < W; x++) { run += w[x]; e.cdfRow[(size_t)y * W + x] = acc > 0 ? (float)(run / acc) : (float)(x + 1) / W; }
    e.cdfRow[(size_t)y * W + W - 1] = 1.0f;
  }
  double tot = 0; for (double r : rowSum) tot += r;
  if (tot <= 0) {   // an all-black map: sample it uniformly (it contributes nothing either way)
    for (int y = 0; y < H; y++) rowSum[y] = std::sin(M_PI * (y + 0.5) / H); tot = 0; for (double r : rowSum) tot += r;
  }
  double run = 0; for (int y = 0; y < H; y++) { run += rowSum[y]; e.cdfCol[y] = (float)(run / tot); }
  e.cdfCol[H - 1] = 1.0f;
  e.meanLum = (float)(mean / sinSum);
  return true;
}

// ------------------------------------------------------------------ files
inline std::string numbered(const std::string& pat, int f) { char b[1024]; snprintf(b, sizeof b, pat.c_str(), f); return b; }
inline bool endsWith(const std::string& s, const char* e) { size_t n = strlen(e); return s.size() >= n && !strcasecmp(s.c_str() + s.size() - n, e); }
// a printf pattern with at most one integer conversion (the frame number)
inline bool okPattern(const std::string& p) {
  size_t i = p.find('%'); if (i == std::string::npos) return true;
  i++; while (i < p.size() && isdigit((unsigned char)p[i])) i++;
  return i < p.size() && p[i] == 'd' && p.find('%', i) == std::string::npos;
}
inline void writePFM(const std::string& path, const std::vector<float4>& px, int W, int H, float scale) {
  FILE* fh = fopen(path.c_str(), "wb"); if (!fh) { fprintf(stderr, "cannot write %s\n", path.c_str()); exit(1); }
  fprintf(fh, "PF\n%d %d\n-1.0\n", W, H);
  for (int y = H - 1; y >= 0; y--) for (int x = 0; x < W; x++) { float4 c = px[y * W + x]; float v[3] = {c.x * scale, c.y * scale, c.z * scale}; fwrite(v, 4, 3, fh); }
  fclose(fh);
}
// the file kinds: --out is a display image (.ppm unless .png) or linear (.pfm, .exr); --hdr and --nrm are always
// linear (.pfm unless .exr) with .png as an 8-bit preview
enum class Fmt { PPM, PNG, PFM, EXR };
inline Fmt outFmt(const std::string& p) { return hasExt(p, ".png") ? Fmt::PNG : hasExt(p, ".exr") ? Fmt::EXR : hasExt(p, ".pfm") ? Fmt::PFM : Fmt::PPM; }
inline Fmt auxFmt(const std::string& p) { Fmt f = outFmt(p); return f == Fmt::PPM ? Fmt::PFM : f; }
inline bool linearFmt(Fmt f) { return f == Fmt::PFM || f == Fmt::EXR; }
// a linear float image (x scale) by extension.  PNG: signed ? (v + 1) / 2 for normals : sRGB of v clamped to 0..1
inline void writeLinear(const std::string& path, Fmt fmt, const std::vector<float4>& px, int W, int H, float scale, bool signedPng = false) {
  if (fmt == Fmt::PFM) { writePFM(path, px, W, H, scale); return; }
  bool ok;
  if (fmt == Fmt::EXR) {
    std::vector<float> v((size_t)W * H * 3);
    for (size_t i = 0; i < (size_t)W * H; i++) { v[i * 3] = px[i].x * scale; v[i * 3 + 1] = px[i].y * scale; v[i * 3 + 2] = px[i].z * scale; }
    ok = writeEXR(path, v.data(), W, H);
  } else {
    std::vector<unsigned char> v((size_t)W * H * 3);
    auto enc = [&](float x) { x *= scale; if (signedPng) x = x * 0.5f + 0.5f; x = fminf(fmaxf(x, 0.f), 1.f); if (!signedPng) x = x <= 0.0031308f ? 12.92f * x : 1.055f * powf(x, 1 / 2.4f) - 0.055f; return (unsigned char)(x * 255.0f + 0.5f); };
    for (size_t i = 0; i < (size_t)W * H; i++) { v[i * 3] = enc(px[i].x); v[i * 3 + 1] = enc(px[i].y); v[i * 3 + 2] = enc(px[i].z); }
    ok = writePNG(path, v.data(), W, H);
  }
  if (!ok) exit(1);
}

// ------------------------------------------------------------------ which optional host hooks a Scene has
#define EMBER_HOST_HOOK(name, ...) \
  template <class S, class = void> struct has_host_##name : std::false_type {}; \
  template <class S> struct has_host_##name<S, std::void_t<decltype(std::declval<S&>().name(__VA_ARGS__))>> : std::true_type {};
EMBER_HOST_HOOK(frame, 0.f, std::declval<Frame&>())
EMBER_HOST_HOOK(exposure, 0.f)
EMBER_HOST_HOOK(fade, 0.f)
EMBER_HOST_HOOK(options, std::declval<Cli&>())
#undef EMBER_HOST_HOOK
template <class S, class = void> struct has_shutter : std::false_type {};
template <class S> struct has_shutter<S, std::void_t<decltype(S::shutter)>> : std::true_type {};

// ------------------------------------------------------------------ the driver
template <class S>
int run(int argc, char** argv) {
  Cli cli; cli.builtins();
  S scene;
  cli.sceneOpts = true;
  if constexpr (has_host_options<S>::value) scene.options(cli);
  Args& A = cli.args;
  std::vector<std::pair<const Cli::Opt*, std::string>> commands;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i]; const Cli::Opt* o = nullptr;
    for (auto& c : cli.opts) if (c.name == a) { o = &c; break; }
    if (!o) { fprintf(stderr, "unknown option %s (try --help)\n", a.c_str()); return 2; }
    if (o->name == "--help") { cli.usage(argv[0]); return 0; }
    const char* v = "";
    if (!o->arg.empty()) { if (i + 1 >= argc) { fprintf(stderr, "%s needs a value (%s)\n", a.c_str(), o->arg.c_str()); return 2; } v = argv[++i]; }
    if (o->command) commands.push_back({o, v}); else o->fn(v);
  }
  if (!A.maskMat.empty()) A.lights = "none";   // a material mask: no lights, only the emitter
  if (A.denoiser != "oidn" && A.denoiser != "atrous" && A.denoiser != "none") { fprintf(stderr, "unknown --denoiser %s (atrous, oidn, none)\n", A.denoiser.c_str()); return 2; }
  if (!okPattern(A.out) || !okPattern(A.hdr) || !okPattern(A.nrm)) { fprintf(stderr, "--out, --hdr and --nrm take at most one %%04d\n"); return 2; }
  const float FPS = S::fps, shutter = A.shutter >= 0 ? A.shutter : [] { if constexpr (has_shutter<S>::value) return (float)S::shutter; else return 0.5f / S::fps; }();
  const bool denoise = A.denoiser != "none";

  auto T0 = std::chrono::steady_clock::now();
  Model model; scene.build(model);
  for (auto& c : commands) { c.first->fn(c.second.c_str()); return 0; }
  fprintf(stderr, "static tris %zu, spheres %zu, materials %zu\n", model.stat.t.size(), model.sph.size(), model.mats.size());
  Accel acc;
  BlasInfo bStat = acc.addTriBlas(model.stat, model);
  std::vector<int> sphRemap;
  BlasInfo bSph = acc.addSphBlas(model.sph, sphRemap);
  std::map<std::string, BlasInfo> pb;
  for (auto& kv : model.protos) pb[kv.first] = acc.addTriBlas(kv.second.m, model);
  auto T1 = std::chrono::steady_clock::now();
  fprintf(stderr, "BVH: %zu binary nodes, %zu 4-wide nodes, %zu tris, stack %d, build %.1fs\n", acc.nodes.size(), acc.nodes4.size(), acc.tris.size(),
          acc.stackNeed, std::chrono::duration<double>(T1 - T0).count());
  if (acc.stackNeed > BLAS_STACK) { fprintf(stderr, "BVH: traversal needs a stack of %d (BLAS_STACK %d)\n", acc.stackNeed, BLAS_STACK); return 1; }

  // ---- lights: the near-light grid of the lights flagged near (built from their positions at the first frame)
  const int nL = (int)model.lights.size();
  Params P0{};
  // ---- the Environment map, if the Scene loads one: one more light, after the Scene's own
  EnvHost envH; const bool hasEnv = !model.env.path.empty();
  if (hasEnv) {
    if (!buildEnv(model.env.path, envH)) return 1;
    P0.env.W = envH.W; P0.env.H = envH.H; P0.env.rgb = upload(envH.rgb); P0.env.cdfRow = upload(envH.cdfRow); P0.env.cdfCol = upload(envH.cdfCol);
    P0.env.cr = cosf(model.env.rotY); P0.env.sr = sinf(model.env.rotY); P0.env.uniform = model.env.uniform;
    fprintf(stderr, "environment map: %s %dx%d (%.1f MB), mean radiance %.4g\n", model.env.path.c_str(), envH.W, envH.H, envH.rgb.size() * 16 / 1e6, envH.meanLum * model.env.scale);
  }
  const int nLt = nL + (hasEnv ? 1 : 0);
  // ---- image textures (.png, .jpg, binary .ppm), packed into one device buffer
  {
    std::vector<uchar4> tex;
    if (model.texFiles.size() > (size_t)MAX_TEX) { fprintf(stderr, "too many textures: %d (at most %d)\n", (int)model.texFiles.size(), MAX_TEX); return 1; }
    for (size_t k = 0; k < model.texFiles.size(); k++) {
      int tw, th; std::vector<unsigned char> px;
      if (!loadTexture(model.texFiles[k], tw, th, px)) { fprintf(stderr, "cannot read texture %s (.png, .jpg or a binary .ppm)\n", model.texFiles[k].c_str()); return 1; }
      P0.texOff[k] = (int)tex.size(); P0.texW[k] = tw; P0.texH[k] = th;
      for (size_t i = 0; i < (size_t)tw * th; i++) tex.push_back(make_uchar4(px[i * 3], px[i * 3 + 1], px[i * 3 + 2], 255));
    }
    P0.nTex = (int)model.texFiles.size(); P0.texData = upload(tex);
    if (P0.nTex) fprintf(stderr, "textures: %d (%.1f MB)\n", P0.nTex, tex.size() * 4 / 1e6);
  }
  P0.nodes = upload(acc.nodes4); P0.tris = upload(acc.tris); P0.tris_s = upload(acc.triS); P0.sphs = upload(acc.sph); P0.blas = upload(acc.blas);
  Mat* dMats; EMBER_CK(cudaMalloc(&dMats, std::max<size_t>(1, model.mats.size()) * sizeof(Mat)));
  Light* dLights; EMBER_CK(cudaMalloc(&dLights, std::max(1, nLt) * sizeof(Light)));
  LightAlias* dAlias; EMBER_CK(cudaMalloc(&dAlias, std::max(1, nLt) * sizeof(LightAlias)));
  const int MAX_INST = 2048;   // instance buffers (208 B each); the brianwagon crowd scenes need ~500
  Inst* dInst; EMBER_CK(cudaMalloc(&dInst, MAX_INST * sizeof(Inst)));
  Node4* dTlas; EMBER_CK(cudaMalloc(&dTlas, 2 * MAX_INST * sizeof(Node4)));
  int* dTlasIdx; EMBER_CK(cudaMalloc(&dTlasIdx, MAX_INST * sizeof(int)));
  const int W = A.W, H = A.H; const size_t NP = (size_t)W * H;
  // Video memory.  The frame's buffers are ~152 bytes a pixel (nine float4 images and the rgb8 output, a small
  // set for bloom; 184 with OIDN).  When they do not fit in the free video memory, Windows (WDDM) does not fail the
  // allocation: it pages buffers out to system memory over PCIe, and the render kernel can run 40 to 80 times slower (measured on
  // the 8 GB RTX 4060: 0.58 s at 8960x5040, then 51 s at 9500x5300, the size where the buffers pass the free memory).
  {
    const size_t need = NP * (9 * 16 + 3) + (size_t)(W / 4) * (H / 4) * 5 * 16 + (A.denoiser == "oidn" ? NP * 32 : 0);
    size_t freeB = 0, totB = 0;
    if (cudaMemGetInfo(&freeB, &totB) == cudaSuccess && need > freeB)
      fprintf(stderr, "warning: a %dx%d frame needs about %.1f GB of video memory for its buffers and %.1f GB is free (of %.1f GB): "
              "the GPU would spill them to system memory, and the frame may render 40 to 80 times slower.  Use a smaller --size.\n", W, H, need / 1e9, freeB / 1e9, totB / 1e9);
  }
  float4 *accA, *accB, *accAlb, *accNrm;
  EMBER_CK(cudaMalloc(&accA, NP * 16)); EMBER_CK(cudaMalloc(&accB, NP * 16)); EMBER_CK(cudaMalloc(&accAlb, NP * 16)); EMBER_CK(cudaMalloc(&accNrm, NP * 16));
  PostP Q{}; Q.W = W; Q.H = H; Q.accA = accA; Q.accB = accB; Q.accAlb = accAlb; Q.accNrm = accNrm;
  EMBER_CK(cudaMalloc(&Q.col, NP * 16)); EMBER_CK(cudaMalloc(&Q.col2, NP * 16)); EMBER_CK(cudaMalloc(&Q.guide, NP * 16)); EMBER_CK(cudaMalloc(&Q.alb, NP * 16)); EMBER_CK(cudaMalloc(&Q.hdr, NP * 16));
  const int SW = W / 4, SH = H / 4;
  EMBER_CK(cudaMalloc(&Q.small, SW * SH * 16)); EMBER_CK(cudaMalloc(&Q.small2, SW * SH * 16));
  for (int k = 0; k < 3; k++) EMBER_CK(cudaMalloc(&Q.bl[k], SW * SH * 16));
  EMBER_CK(cudaMalloc(&Q.out, NP * 3));
  std::vector<unsigned char> img(NP * 3);

  // ---- frames and output
  int f0 = A.from, f1 = A.to;
  if (A.still >= 0) f0 = f1 = A.still;
  else if (A.to < 0) { f0 = 0; f1 = (int)(S::duration * FPS) - 1; }
  FILE* pipe = nullptr;
  std::string outPat = A.out.empty() ? (f0 == f1 ? "still.ppm" : "frame%04d.ppm") : A.out;
  if (!A.pipe.empty()) {
    pipe = popen(A.pipe.c_str(), "w");
    if (!pipe) { fprintf(stderr, "cannot start %s\n", A.pipe.c_str()); return 1; }
  } else if (f0 != f1 && outPat.find('%') == std::string::npos) { fprintf(stderr, "--out needs %%04d to write more than one frame\n"); return 2; }
  dim3 bs(16, 8), gs((W + 15) / 16, (H + 7) / 8), gsS((SW + 15) / 16, (SH + 7) / 8);
  // ---- optional Intel Open Image Denoise (CUDA device on GPU, CPU device on host)
  const bool useOidn = A.denoiser == "oidn";
#ifdef HAVE_OIDN
  OIDNDevice odev = nullptr; OIDNFilter ofilt = nullptr; float4 *oIn = nullptr, *oOut = nullptr;
  if (useOidn) {
#ifdef __CUDACC__
    int devId = 0; cudaStream_t strm = 0;
    odev = oidnNewCUDADevice(&devId, &strm, 1);
    const char* odevName = "CUDA";
#else
    odev = oidnNewDevice(OIDN_DEVICE_TYPE_CPU);
    const char* odevName = "CPU";
#endif
    oidnCommitDevice(odev);
    EMBER_CK(cudaMalloc(&oIn, NP * 16)); EMBER_CK(cudaMalloc(&oOut, NP * 16));
    ofilt = oidnNewFilter(odev, "RT");
    oidnSetSharedFilterImage(ofilt, "color", oIn, OIDN_FORMAT_FLOAT3, W, H, 0, 16, 16 * (size_t)W);
    oidnSetSharedFilterImage(ofilt, "albedo", Q.alb, OIDN_FORMAT_FLOAT3, W, H, 0, 16, 16 * (size_t)W);
    oidnSetSharedFilterImage(ofilt, "normal", Q.guide, OIDN_FORMAT_FLOAT3, W, H, 0, 16, 16 * (size_t)W);
    oidnSetSharedFilterImage(ofilt, "output", oOut, OIDN_FORMAT_FLOAT3, W, H, 0, 16, 16 * (size_t)W);
    oidnSetFilterBool(ofilt, "hdr", true);
    oidnSetFilterInt(ofilt, "quality", OIDN_QUALITY_HIGH);
    oidnCommitFilter(ofilt);
    const char* msg;
    if (oidnGetDeviceError(odev, &msg) != OIDN_ERROR_NONE) { fprintf(stderr, "OIDN: %s\n", msg); return 1; }
    fprintf(stderr, "denoiser: OIDN %d.%d.%d on %s\n", oidnGetDeviceInt(odev, "versionMajor"), oidnGetDeviceInt(odev, "versionMinor"), oidnGetDeviceInt(odev, "versionPatch"), odevName);
  }
#else
  if (useOidn) { fprintf(stderr, "this build has no OIDN support (rebuild with OIDN_DIR set)\n"); return 1; }
#endif
  bool gridDone = false;
  std::vector<bool> faceWarned(nL, false);
  for (int f = f0; f <= f1; f += A.step) {
    auto tf0 = std::chrono::steady_clock::now();
    const float t = A.time >= 0 ? A.time : f / FPS;
    // ---- the Scene's frame: materials and lights
    Frame fr{t, f, model, model.mats, std::vector<Light>(nL), {}, {}, A.lights};
    if constexpr (has_host_frame<S>::value) scene.frame(t, fr);
    std::vector<Mat>& mats = fr.mats;
    for (int i = 0; i < (int)model.sph.size(); i++) if (model.sph[i].light >= 0) {   // a light's visible face
      const SphH& fs = model.sph[i]; Light& l = fr.lights[fs.light]; l.pad0 = sphRemap[i];
      // multiple importance sampling weighs a ray that hits the face against light sampling, which samples the light's
      // own sphere: the two must be the same ball
      if (l.type == L_SPHERE && (len(fs.c - l.p) > 0.01f * fs.r || fabsf(fs.r - l.r) > 0.01f * fs.r) && !faceWarned[fs.light]) {
        faceWarned[fs.light] = true;
        fprintf(stderr, "frame %d: light %d's face (m.sph %d, centre %g %g %g, radius %g) is not its sphere (%g %g %g, %g): reflections of it will be wrong\n",
                f, fs.light, i, fs.c.x, fs.c.y, fs.c.z, fs.r, l.p.x, l.p.y, l.p.z, l.r);
      }
    }
    if (!A.lights.empty()) {   // --lights: switch groups off
      for (size_t k = 0; k < mats.size(); k++) { auto g = model.glowGroup.find((int)k); if (!fr.on(g == model.glowGroup.end() ? "emit" : g->second.c_str())) mats[k].e = v3(0); }
      for (int i = 0; i < nL; i++) {
        bool keep = inList(A.lights, nullptr, i);
        for (auto& g : model.lights[i].groups) keep = keep || inList(A.lights, g.c_str(), i);
        if (!keep) fr.lights[i].L = v3(0);
      }
    }
    if (!A.maskMat.empty()) { Mat& r = mats[model.M(A.maskMat)]; r.type = M_EMIT; r.e = v3(0, 1000.0f, 0); r.flags = 0; r.pattern = P_NONE; }   // one material as a flat emitter: a pixel-coverage mask
    EMBER_CK(cudaMemcpy(dMats, mats.data(), mats.size() * sizeof(Mat), cudaMemcpyHostToDevice));
    // ---- instances (static + moving, transforms at shutter open and close)
    std::vector<PlacedInst> pi0, pi1;
    scene.instances(t, pi0); scene.instances(t + shutter, pi1);
    if (pi0.size() != pi1.size()) { fprintf(stderr, "instances(t) and instances(t + shutter) placed %zu and %zu parts\n", pi0.size(), pi1.size()); return 1; }
    std::vector<Inst> inst;
    std::vector<BuildBox> ibox;
    auto addInst = [&](int blas, V3 lo, V3 hi, const M34& X0, const M34& X1) {
      Inst I{}; I.f0 = X0; I.f1 = X1; I.i0 = minv(X0); I.i1 = minv(X1); I.blas = blas;
      I.flags = memcmp(&X0, &X1, sizeof(M34)) ? 1 : 0; I.scale = 1;
      BuildBox b{v3(1e30f), v3(-1e30f)};
      for (int c = 0; c < 8; c++) {
        V3 p = v3((c & 1) ? hi.x : lo.x, (c & 2) ? hi.y : lo.y, (c & 4) ? hi.z : lo.z);
        V3 a = xfP(X0, p), bb = xfP(X1, p); b.lo = vmin(b.lo, vmin(a, bb)); b.hi = vmax(b.hi, vmax(a, bb));
      }
      b.lo = b.lo - v3(1e-4f); b.hi = b.hi + v3(1e-4f);
      inst.push_back(I); ibox.push_back(b);
    };
    addInst(bStat.idx, bStat.lo, bStat.hi, Mid(), Mid());
    addInst(bSph.idx, bSph.lo, bSph.hi, Mid(), Mid());
    for (size_t k = 0; k < pi0.size(); k++) {
      auto it = pb.find(pi0[k].proto);
      if (it == pb.end() || pi1[k].proto != pi0[k].proto) { fprintf(stderr, "instance of unknown prototype \"%s\"\n", pi0[k].proto.c_str()); return 1; }
      addInst(it->second.idx, it->second.lo, it->second.hi, pi0[k].X, pi1[k].X);
    }
    if ((int)inst.size() > MAX_INST) { fprintf(stderr, "%zu instances (at most %d)\n", inst.size(), MAX_INST); return 1; }
    std::vector<int> torder; std::vector<Node> tl; std::vector<Node4> tl4;
    buildBVH(ibox, torder, tl, 1);
    int tneed; collapseBVH4(tl, 0, tl4, tneed);
    if (tneed > TLAS_STACK || (int)tl4.size() > 2 * MAX_INST) { fprintf(stderr, "TLAS: stack %d (TLAS_STACK %d), %zu nodes\n", tneed, TLAS_STACK, tl4.size()); return 1; }
    EMBER_CK(cudaMemcpy(dInst, inst.data(), inst.size() * sizeof(Inst), cudaMemcpyHostToDevice));
    EMBER_CK(cudaMemcpy(dTlas, tl4.data(), tl4.size() * sizeof(Node4), cudaMemcpyHostToDevice));
    EMBER_CK(cudaMemcpy(dTlasIdx, torder.data(), torder.size() * sizeof(int), cudaMemcpyHostToDevice));
    // ---- near-light grid, once: the K nearest near lights to each cell's centre, within the grid's radius
    if (!gridDone) {
      gridDone = true;
      const NearGrid& ng = model.grid;
      LightGrid lg; lg.lo = ng.lo; lg.cell = ng.cell; lg.nx = ng.nx; lg.ny = ng.ny; lg.nz = ng.nz; lg.K = ng.K;
      std::vector<int> nearIdx; for (int i = 0; i < nL; i++) if (model.lights[i].near) nearIdx.push_back(i);
      const int ncell = lg.nx * lg.ny * lg.nz, Kc = std::min(lg.K, (int)nearIdx.size());
      std::vector<int> gIdx(ncell * lg.K, 0), gCnt(ncell, 0);
      for (int z = 0; z < lg.nz; z++) for (int y = 0; y < lg.ny; y++) for (int x = 0; x < lg.nx; x++) {
        V3 c = lg.lo + v3((x + 0.5f) * lg.cell, (y + 0.5f) * lg.cell, (z + 0.5f) * lg.cell);
        std::vector<std::pair<float, int>> sc;
        for (int i : nearIdx) { V3 d = fr.lights[i].p - c; sc.push_back({dot(d, d) + 0.0004f, i}); }
        std::partial_sort(sc.begin(), sc.begin() + Kc, sc.end());
        int cell = (z * lg.ny + y) * lg.nx + x;
        int n = 0; for (int k = 0; k < Kc; k++) if (sc[k].first < ng.radius * ng.radius) gIdx[cell * lg.K + n++] = sc[k].second;
        gCnt[cell] = n;
      }
      lg.maskWords = (nLt + 31) / 32;
      std::vector<unsigned> gMask(ncell * lg.maskWords, 0u);
      for (int c = 0; c < ncell; c++) for (int k = 0; k < gCnt[c]; k++) { int li = gIdx[c * lg.K + k]; gMask[c * lg.maskWords + (li >> 5)] |= 1u << (li & 31); }
      lg.idx = upload(gIdx); lg.cnt = upload(gCnt); lg.mask = upload(gMask);
      EMBER_CK(cudaMemcpyToSymbol(G, &lg, sizeof(lg)));
    }
    // ---- lights: picked by power, times the light's weight.  The scale is 4000 / pi times the irradiance a light gives
    // a point facing it at 1 m: a sphere light's lum(L) x pi r^2, a dirLight's lum(L) x its disc's solid angle
    // 2 pi (1 - cos half angle) (whatever the distance), the map's pi x its mean radiance.  A quad light's power is
    // its radiance x area x pi (x 2 if two-sided), on the same scale as a sphere light's.  (A dirLight once had a fixed
    // 6: a bright sun beside a few fill lights was picked 0.2% of the time and sunlit surfaces sparkled at low spp.)
    std::vector<Light> all = fr.lights;
    if (hasEnv) {
      Light e{}; e.type = L_ENV; e.cosOuter = -2; e.pad0 = -1;
      const bool on = fr.on("env") || fr.on("emit");   // --lights keeps the map with "env" or "emit"
      const float es = fr.envScale >= 0 ? fr.envScale : model.env.scale;
      e.L = v3(on ? envH.meanLum * es : 0.0f); P0.env.scale = on ? es : 0.0f;
      all.push_back(e);
      P0.env.light = (int)all.size() - 1;
    } else P0.env.light = -1;
    for (Light& l : all) if (l.type == L_QUAD && !(len(cross(l.sdir, l.e2)) > 0)) l.L = v3(0);   // a degenerate quad shines nowhere
    std::vector<float> pw(nLt); float tot = 0;
    for (int i = 0; i < nLt; i++) {
      Light& l = all[i];
      float w = l.type == L_DIR ? lum(l.L) * 2 * PI * (1 - l.r) * (4000.0f / PI)
              : l.type == L_QUAD ? lum(l.L) * len(cross(l.sdir, l.e2)) * (l.twoSided ? 2.0f : 1.0f) * (4000.0f / (4 * PI))
              : l.type == L_ENV ? lum(l.L) * 4000.0f * model.env.weight
              : lum(l.L) * l.r * l.r * 4000.0f;
      if (i < nL) w *= model.lights[i].weight;
      l.power = w; pw[i] = w; tot += w;
    }
    if (tot <= 0) { for (auto& w : pw) w = 1; tot = (float)nLt; }   // all lights off (diagnostics)
    std::vector<LightAlias> alias = buildAlias(pw, tot);
    if (nLt) { EMBER_CK(cudaMemcpy(dLights, all.data(), nLt * sizeof(Light), cudaMemcpyHostToDevice)); EMBER_CK(cudaMemcpy(dAlias, alias.data(), nLt * sizeof(LightAlias), cudaMemcpyHostToDevice)); }
    // ---- camera
    Camera c0 = scene.camera(t), c1 = scene.camera(t + shutter);
    // A cut inside the shutter (the Scene switching camera set-ups between t and t + shutter) blurs the
    // frame between two unrelated views: a huge streak.  Spot it by comparing the camera's change across
    // this frame's shutter with the change across the neighbouring frames' shutters: a cut is a big jump
    // here that neither neighbour has.  Scenes should choose a set-up from the frame start, as for any
    // discrete change (see camera() above).
    if (!A.camOverride) {
      auto change = [](const Camera& a, const Camera& b) {   // position (in units of the subject distance) + turn (radians) + zoom
        const float d = fmaxf(len(a.tgt - a.pos), 1e-6f);
        const V3 fa = norm(a.tgt - a.pos), fb = norm(b.tgt - b.pos);
        return len(b.pos - a.pos) / d + acosf(fminf(fmaxf(dot(fa, fb), -1.0f), 1.0f)) + fabsf(b.fov - a.fov) / fmaxf(a.fov, 1e-3f);
      };
      const float here = change(c0, c1);
      const float before = change(scene.camera(t - 1 / FPS), scene.camera(t - 1 / FPS + shutter));
      const float after = change(scene.camera(t + 1 / FPS), scene.camera(t + 1 / FPS + shutter));
      if (here > 0.02f && here > 4.0f * fmaxf(before, after))
        fprintf(stderr, "frame %d: the camera jumps within the shutter (%.3f, against %.3f and %.3f in the frames either side): a cut mid-frame?  Choose the camera set-up from the frame start.\n",
                f, here, before, after);
    }
    if (A.camOverride) { c0 = c1 = Camera{A.cp, A.ct, A.fov, 0, len(A.ct - A.cp), A.roll}; if (A.aperture > 0) c0.aperture = c1.aperture = A.aperture; }
    auto mk = [&](const Camera& c) {
      Cam C; V3 fw = norm(c.tgt - c.pos), rt = norm(cross(fw, v3(0, 1, 0))), upv = cross(rt, fw);
      if (c.roll != 0) {   // a Dutch angle: turn the frame about the view direction
        const float r = c.roll * PI / 180.0f, cr = cosf(r), sr = sinf(r);
        const V3 rt2 = rt * cr + upv * sr; upv = upv * cr - rt * sr; rt = rt2;
      }
      float th = tanf(c.fov * 0.5f * PI / 180.0f);
      C.o = c.pos; C.w = fw; C.u = rt * (th * W / H); C.v = upv * th; return C; };
    Params p = P0;
    p.mats = dMats; p.lights = dLights; p.lightAlias = dAlias; p.nLights = nLt; p.inst = dInst; p.tlas = dTlas; p.tlasIdx = dTlasIdx;
    p.W = W; p.H = H; p.cam0 = mk(c0); p.cam1 = mk(c1);
    p.aperture = A.strategy == STRAT_HEADLIGHT ? 0.0f : c0.aperture;
    p.focus = c0.focus; p.time0 = t;
    p.shutter = A.strategy == STRAT_HEADLIGHT ? 0.0f : shutter;
    p.nHaze = 0; p.nQuad = 0; p.env = P0.env; p.nFace = 0;
    for (int i = 0; i < nL; i++) if (all[i].type == L_SPHERE && all[i].pad0 >= 0 && maxc(all[i].L) > 0) p.nFace++;
    for (int i = 0; i < nL; i++) if (all[i].type == L_QUAD && maxc(all[i].L) > 0) {
      if (p.nQuad == MAX_QUAD) { fprintf(stderr, "more than %d quad lights\n", MAX_QUAD); return 1; }
      p.quad[p.nQuad++] = i;
    }
    if (A.strategy != STRAT_HEADLIGHT) for (const Haze& h : fr.hazes) {
      if (h.sigma <= 0) continue;
      if (h.light < 0 || h.light >= nL || fr.lights[h.light].type != L_SPHERE || fr.lights[h.light].cosOuter < -1) { fprintf(stderr, "haze on light %d: not a spot light, ignored\n", h.light); continue; }
      if (p.nHaze == MAX_HAZE) { fprintf(stderr, "more than %d hazed lights\n", MAX_HAZE); return 1; }
      p.haze[p.nHaze++] = h;
    }
    p.maxDepth = A.maxDepth; p.strategy = A.strategy; p.frameSeed = f * 7919u + 13u + A.seed * 0x9E3779B9u;
    p.accA = accA; p.accB = accB; p.accAlb = accAlb; p.accNrm = accNrm;
    memcpy(p.scene, fr.scene, sizeof p.scene);
    EMBER_CK(cudaMemset(accA, 0, NP * 16)); EMBER_CK(cudaMemset(accB, 0, NP * 16)); EMBER_CK(cudaMemset(accAlb, 0, NP * 16)); EMBER_CK(cudaMemset(accNrm, 0, NP * 16));
    { unsigned zero = 0; EMBER_CK(cudaMemcpyToSymbol(emberNaNSamples, &zero, sizeof zero)); }
    for (int s = 0; s < A.spp; s += A.pass) {
      p.spp = std::min(A.pass, A.spp - s); p.sampleBase = s;
      EMBER_CK(cudaMemcpyToSymbol(P, &p, sizeof(p)));
      EMBER_LAUNCH_RENDER(S, gs, bs);
      EMBER_CK(cudaGetLastError());
      EMBER_CK(cudaDeviceSynchronize());
    }
    { unsigned nan = 0; EMBER_CK(cudaMemcpyFromSymbol(&nan, emberNaNSamples, sizeof nan));
      if (nan) fprintf(stderr, "frame %d: %u NaN samples zeroed\n", f, nan); }   // the kernel zeroes NaN radiance: a Scene or Pattern bug
    // ---- post
    float expo = 1.0f, fade = 1.0f;
    if constexpr (has_host_exposure<S>::value) expo = scene.exposure(t);
    if constexpr (has_host_fade<S>::value) fade = scene.fade(t);
    Q.exposure = A.exposure * expo;
    Q.fade = fade;
    Q.grain = A.strategy == STRAT_HEADLIGHT ? 0.0f : fr.look.grain; Q.seed = f * 2654435761u;
    Q.bloom = A.strategy == STRAT_HEADLIGHT ? 0.0f : fr.look.bloom; Q.sigmaL = 4.0f; Q.grade = fr.look.grade;
    EMBER_LAUNCH_RESOLVE(gs, bs, Q);
    float4* cur = Q.col; float4* nxt = Q.col2;
    if (A.despeckle) { EMBER_LAUNCH_DESPECKLE(gs, bs, Q, cur, nxt, 1.6f, 0.02f); std::swap(cur, nxt); }
    int remod = 0;
#ifdef HAVE_OIDN
    if (useOidn) {
      EMBER_LAUNCH_REMOD(gs, bs, Q, cur, oIn);
      EMBER_CK(cudaDeviceSynchronize());
      oidnExecuteFilter(ofilt);
      const char* msg;
      if (oidnGetDeviceError(odev, &msg) != OIDN_ERROR_NONE) { fprintf(stderr, "OIDN: %s\n", msg); return 1; }
      cur = oOut; remod = 1;
    } else
#endif
    if (denoise) for (int it = 0; it < 4; it++) { EMBER_LAUNCH_ATROUS(gs, bs, Q, cur, nxt, 1 << it); std::swap(cur, nxt); }
    EMBER_LAUNCH_COMBINE(gs, bs, Q, cur, remod);
    if (!A.nrm.empty()) {   // first-hit shading normals (the denoiser's guide), world space, averaged over the pixel
      std::vector<float4> nb(NP); EMBER_CK(cudaMemcpy(nb.data(), Q.guide, NP * 16, cudaMemcpyDeviceToHost));
      writeLinear(numbered(A.nrm, f), auxFmt(A.nrm), nb, W, H, 1.0f, true);
    }
    const Fmt outFmtK = outFmt(outPat);
    const bool outHdr = linearFmt(outFmtK) && !pipe;
    if (!A.hdr.empty() || outHdr) {   // linear radiance x exposure, before bloom/tone: 1.0 is about 80% grey after ACES
      std::vector<float4> hb(NP); EMBER_CK(cudaMemcpy(hb.data(), Q.hdr, NP * 16, cudaMemcpyDeviceToHost));
      fprintf(stderr, "hdr exposure %.6f\n", Q.exposure);   // bloom clamps the unexposed radiance at 200
      if (!A.hdr.empty()) writeLinear(numbered(A.hdr, f), auxFmt(A.hdr), hb, W, H, Q.exposure);
      if (outHdr) writeLinear(numbered(outPat, f), outFmtK, hb, W, H, Q.exposure);
    }
    EMBER_LAUNCH_DOWN(gsS, bs, Q);
    float sig[3] = {1.5f, 5.0f, 14.0f};
    for (int k = 0; k < 3; k++) { EMBER_LAUNCH_BLUR(gsS, bs, SW, SH, Q.small, Q.small2, sig[k], 1); EMBER_LAUNCH_BLUR(gsS, bs, SW, SH, Q.small2, Q.bl[k], sig[k], 0); }
    EMBER_LAUNCH_TONE(gs, bs, Q);
    if (A.debug != DBG_BEAUTY) EMBER_LAUNCH_DEBUG(gs, bs, Q, A.debug);
    EMBER_CK(cudaDeviceSynchronize());
    EMBER_CK(cudaMemcpy(img.data(), Q.out, NP * 3, cudaMemcpyDeviceToHost));
    auto tf1 = std::chrono::steady_clock::now();
    fprintf(stderr, "frame %d t=%.2f %.2fs\n", f, t, std::chrono::duration<double>(tf1 - tf0).count());
    if (pipe) fwrite(img.data(), 1, img.size(), pipe);
    else if (outFmtK == Fmt::PNG) { if (!writePNG(numbered(outPat, f), img.data(), W, H)) return 1; }
    else if (!outHdr) {
      FILE* fp = fopen(numbered(outPat, f).c_str(), "wb");
      if (!fp) { fprintf(stderr, "cannot write %s\n", numbered(outPat, f).c_str()); return 1; }
      fprintf(fp, "P6\n%d %d\n255\n", W, H); fwrite(img.data(), 1, img.size(), fp); fclose(fp);
    }
  }
  if (pipe) { int rc = pclose(pipe); if (rc) { fprintf(stderr, "%s failed %d\n", A.pipe.c_str(), rc); return 1; } }
#ifdef HAVE_OIDN
  if (ofilt) oidnReleaseFilter(ofilt);
  if (odev) oidnReleaseDevice(odev);
#endif
  return 0;
}

}  // namespace ember
