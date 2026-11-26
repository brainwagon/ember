// types.h - data layout shared by the host scene builder and the CUDA path tracer
#pragma once
#include <cstring>
#include "vec.h"

struct Node { V3 bmin; int left; V3 bmax; int count; };  // binary build node. count>0: leaf, left = first prim
// 4-wide BVH node, as traversed on the GPU: the four child boxes by axis (seven 16-byte loads).
// child[i] >= 0: an inner node; N4_EMPTY: an unused slot; otherwise a leaf, leafRef(first, count).
struct alignas(16) Node4 { float lox[4], hix[4], loy[4], hiy[4], loz[4], hiz[4]; int child[4]; };
constexpr int N4_EMPTY = -2147483647 - 1;
constexpr int N4_LEAFMAX = 16;   // primitives per leaf (4 bits of the leaf reference)
HD int leafRef(int first, int count) { return ~((first << 4) | (count - 1)); }
// triangle: three 16-byte loads. flags bit 0: its material may let light through (glass, lit panes,
// thin translucent sheets, flames, Scene Patterns that tint it), so a shadow ray must look it up; otherwise the triangle is opaque
enum TriFlags { TF_SHADOWMAT = 1 };
struct alignas(16) Tri { V3 v0; int flags; V3 e1; float pad1; V3 e2; float pad2; };
struct TriS { V3 n0, n1, n2; float u0, v0, u1, v1, u2, v2; int mat; int pad; };
struct Sph { V3 c; float r; int mat; int light; };     // light: index in light list or -1
struct Blas { int node; int type; int pad0, pad1; };    // type 0 triangles, 1 spheres
// instance: forward and inverse transforms at shutter open (0) and close (1)
struct Inst { M34 f0, f1, i0, i1; int blas; int flags; float scale; int pad; };

enum MatType { M_DIFFUSE = 0, M_PLASTIC, M_METAL, M_GLASS, M_THIN, M_EMIT, M_NEEDLE, M_FLAME, M_WINDOWLIT, M_VELVET };
// Ember's generic Patterns have the low ids; a Scene's own Patterns start at P_SCENE (see the Scene's hook pattern())
enum Pattern { P_NONE = 0, P_FLOOR, P_STRIPES, P_DOTS, P_BRICK, P_BARK, P_WOOD, P_CHECK, P_IMAGE, P_SCENE = 32 };
struct Mat {
  int type, pattern; float rough, ior;
  V3 a; float p0;   // base colour
  V3 b; float p1;   // secondary colour (patterns), transmission colour (needles)
  V3 e; float p2;   // emission
  float p3, p4, p5, p6;
};
enum LightType { L_SPHERE = 0, L_DIR = 1 };
struct Light {
  V3 p; float r;        // position (or direction for L_DIR), radius (or cos of half-angle for L_DIR)
  V3 L; int type;       // radiance
  V3 sdir; float cosOuter;  // spot axis; cosOuter < -1 means omni
  float cosInner; float power; int pad0, pad1;
};

// a light's entry in the alias table for picking lights by power (Vose): column i keeps light i with
// probability q and otherwise gives `alias`; pdf is light i's own probability
struct alignas(16) LightAlias { float q; int alias; float pdf; int pad; };

struct Cam { V3 o, u, v, w; };  // w forward, u right, v up (scaled by tan(fov/2), aspect)
struct Params {
  const Node4* nodes; const Tri* tris; const TriS* tris_s; const Sph* sphs; const Blas* blas;
  const Inst* inst; const Node4* tlas; const int* tlasIdx; const Mat* mats; const Light* lights; const LightAlias* lightAlias;
  int nLights; int W, H; int spp; int sampleBase; unsigned frameSeed; int maxDepth; int debug;
  Cam cam0, cam1; float aperture, focus; float time0, shutter;
  float4* accA;   // denoisable radiance (rgb) + sample count
  float4* accB;   // radiance before the first diffuse vertex (emission, environment through glass)
  float4* accAlb; // first diffuse albedo + depth
  float4* accNrm; // normal + luminance^2 of A
  alignas(16) float scene[16];   // the Scene's parameters: a block the Scene defines, read with sceneParams<Scene>()
  // image textures (P_IMAGE materials: Mat.p0 = texture index): sRGB texels, row 0 at the top.
  // A Scene's Patterns may read them too (a mask atlas, say)
  const uchar4* texData; int nTex; int texOff[16], texW[16], texH[16];
  // visible headlight beam: single scattering in a thin haze inside the spot cone of lights[beamLight]
  int beamLight; float beamSigma;
};
// store a Scene's parameter block in Params (host side)
template <class S> void setSceneParams(Params& p, const S& s) {
  static_assert(sizeof(S) <= sizeof(p.scene), "the Scene's parameters do not fit in Params::scene");
  memcpy(p.scene, &s, sizeof s);
}
