// model.h - what a Scene's build() fills in (host): geometry, named materials and lights, and the small
// value types its per-frame hooks return.  See run.h for the Scene interface.
#pragma once
#include "geom.h"
#include "types.h"
#include <map>
#include <set>
#include <string>
#include <vector>
#include <initializer_list>

struct Proto { Mesh m; std::vector<SphH> s; };          // a moving part's geometry, in its own frame
struct PlacedInst { std::string proto; M34 X; };         // one placed instance of a prototype
// camera by position, target, vertical field of view (degrees), aperture (the radius of the lens in metres,
// the circumradius of its hexagon; 0 = pinhole), focus distance (metres) and roll (degrees, a Dutch angle: positive
// rolls the camera anticlockwise as seen from behind it, so the horizon tips down to the right; 0 = level)
struct Camera { V3 pos, tgt; float fov, aperture, focus; float roll = 0; };

namespace ember {
// A light the Scene declares in build(); its index is its place in Model::lights.  The Scene sets what it
// looks like each frame (Frame::lights).  groups: names for --lights.  weight: a multiplier on the power
// by which lights are picked (1 = by luminance and size).  near: also a candidate in the near-light grid
// (such a light must not move).
struct LightDef { std::vector<std::string> groups; float weight = 1.0f; bool near = false; };
// the Environment map: path (.exr or .hdr, equirectangular, y up: see EnvMap in types.h), a multiplier on its radiance,
// turn about y in radians (positive turns the sky anticlockwise seen from above: +x towards -z), and weight (a
// multiplier on the power by which it is picked among the lights).  uniform: sample the sphere uniformly instead of by
// luminance (a test of the importance sampling; same image, noisier)
struct EnvDef { std::string path; float scale = 1, rotY = 0, weight = 1; bool uniform = false; };
// the near-light grid: cells of `cell` metres from `lo`, holding the K nearest near lights within `radius`
struct NearGrid { V3 lo = {0, 0, 0}; float cell = 1; int nx = 1, ny = 1, nz = 1, K = 1; float radius = 0.35f; };
}

struct Model {
  std::vector<Mat> mats;
  std::map<std::string, int> mid;        // material names
  Mesh stat;                             // static triangles (world space)
  std::vector<SphH> sph;                 // static spheres; light >= 0 makes one the visible face of that light
  std::map<std::string, Proto> protos;   // the prototypes instances(t) places
  std::vector<std::string> texFiles;     // image textures (.png, .jpg, binary .ppm), P_IMAGE and Scene Patterns index them
  std::vector<ember::LightDef> lights;
  ember::NearGrid grid;
  ember::EnvDef env;                     // the Environment map (env.path empty: none), see envMap()
  std::map<int, std::string> glowGroup;  // material -> the --lights group of its emission (default "emit")

  int M(const std::string& n) const { auto it = mid.find(n); if (it == mid.end()) { fprintf(stderr, "no material %s\n", n.c_str()); exit(1); } return it->second; }
  int add(const std::string& n, int type, V3 a, float rough = 0.5f, int pat = P_NONE, V3 b = v3(0), V3 e = v3(0), float p0 = 0, float ior = 1.5f, int flags = 0) {
    Mat m{}; m.type = type; m.pattern = pat; m.rough = rough; m.ior = ior; m.a = a; m.b = b; m.e = e; m.p0 = p0; m.flags = flags;
    mats.push_back(m); mid[n] = (int)mats.size() - 1; return (int)mats.size() - 1;
  }
  int texture(const std::string& f) { for (size_t i = 0; i < texFiles.size(); i++) if (texFiles[i] == f) return (int)i; texFiles.push_back(f); return (int)texFiles.size() - 1; }
  // a material painted with an image: loads the texture (once per file) and makes a P_IMAGE material of `type` whose colour is
  // the image times `scale` (a scale below 1 keeps painted whites from reading as light sources; the paintings of the film use 0.85)
  int image(const std::string& n, const std::string& file, int type = M_DIFFUSE, float rough = 0.5f, float scale = 1.0f) {
    int i = add(n, type, v3(1), rough, P_IMAGE, v3(0), v3(0), (float)texture(file)); mats[i].p4 = scale; return i;
  }
  int light(std::initializer_list<const char*> groups, float weight = 1.0f, bool near = false) {
    ember::LightDef d; for (const char* g : groups) d.groups.push_back(g); d.weight = weight; d.near = near;
    lights.push_back(d); return (int)lights.size() - 1;
  }
  // an Environment map: what rays that miss see (unless the Scene has an `environment` hook: kernel.cuh), and a light
  // sampled by luminance x sin(theta).  It is in the --lights groups "env" and "emit".  Loaded when the program runs
  void envMap(const std::string& path, float scale = 1.0f, float rotationY = 0.0f) { env.path = path; env.scale = scale; env.rotY = rotationY; }
  void glow(const std::string& group, int mat) { glowGroup[mat] = group; }
};
