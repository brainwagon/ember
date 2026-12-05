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
// triangle: three 16-byte loads. Shadow rays treat a surface as opaque unless its material can pass them (see
// MatFlags and kernel.cuh traceBlas): flags bit 0 marks the triangles whose material can, so only those cost a
// material lookup in a shadow ray
enum TriFlags { TF_SHADOW_PASS = 1 };
struct alignas(16) Tri { V3 v0; int flags; V3 e1; float pad1; V3 e2; float pad2; };
struct TriS { V3 n0, n1, n2; float u0, v0, u1, v1, u2, v2; int mat; int pad; };
struct Sph { V3 c; float r; int mat; int light; };     // light: index in light list or -1
struct Blas { int node; int type; int pad0, pad1; };    // type 0 triangles, 1 spheres
// instance: forward and inverse transforms at shutter open (0) and close (1)
struct Inst { M34 f0, f1, i0, i1; int blas; int flags; float scale; int pad; };

// The BSDFs. Every one has the base colour a and the pattern's second colour b (a Pattern may overwrite what it
// paints); "e" is the emission, "rough" the perceptual roughness (GGX alpha = rough^2), "ior" the index of refraction.
//   M_DIFFUSE      Lambertian reflection of a. rough, ior unused. A non-zero e also makes it glow (without lighting others).
//   M_PLASTIC      a dielectric coat (F0 0.04, GGX with rough) over diffuse a. ior unused.
//   M_METAL        a GGX conductor; a is its reflectance at normal incidence (Schlick), b unused. rough < 0.07: a perfect mirror.
//   M_GLASS        a smooth dielectric solid (closed surface, sides matter): reflects or refracts by Fresnel with ior; b tints
//                  the light entering it; a unused.
//   M_THIN         a thin pane (one surface, no refraction, no thickness): Fresnel reflection (ior 1.5), otherwise the ray
//                  goes straight through tinted by b. Shadow rays pass it, tinted by b.
//   M_EMIT         a surface that emits e (before the pattern) and ends the path; a unused.
//                  On a sphere that is a light's visible face (Sph.light >= 0) it shows that light's radiance instead,
//                  brighter towards the middle of the disc. MF_NEE: the light is also sampled directly, so a path that
//                  scatters on to it does not count it twice. Without it the emission is counted on every hit.
//   M_TRANSLUCENT  a two-sided thin sheet (leaf, paper, porcelain shell, cloth): diffuse reflection of a and diffuse
//                  transmission of b to the other side, chosen by their luminance; lit from either side. ior unused.
//   M_ADDITIVE     an emitter that is not a surface: a ray adds e (the pattern shapes it) and carries on through it,
//                  so it shows only to camera rays and mirror/glass paths, never lights or blocks anything. Fire, glow.
//   M_VELVET       diffuse a with a sheen that brightens at grazing angles (cloth, fur, felt). rough, ior unused.
// Mat.flags (MatFlags): MF_NEE as above; MF_SEETHRU: shadow rays pass the surface tinted by b (a lit window pane,
// thin porcelain a lamp inside shines through). M_THIN always does. M_ADDITIVE passes untinted.
// The scalars p0..p2 sit in the free lane of a, b, e; p4..p6 are free. Generic Patterns use p0 for their scale
// (stripes: period; dots: cell size; checker: square size; planks: board width, p1 board length; image: texture index, p4 its brightness scale, 0 meaning 1).
// A Scene's Patterns may use any of them. add() in model.h fills a, b, e, p0, rough, ior and flags.
enum MatType { M_DIFFUSE = 0, M_PLASTIC, M_METAL, M_GLASS, M_THIN, M_EMIT, M_TRANSLUCENT, M_ADDITIVE, M_VELVET };
enum MatFlags { MF_NEE = 1, MF_SEETHRU = 2 };
// Ember's generic Patterns have the low ids; a Scene's own Patterns start at P_SCENE (see the Scene's hook pattern()).
// Each paints Surf.alb (and sometimes roughness) from the object-space position po, so it sticks to a moving part:
//   P_PLANKS   floorboards of width p0 and length p1 (m) along x, each board's own tone and grain, dark gaps; colours a..b
//              by grain; roughness 0.22-0.47 (not rough)
//   P_STRIPES  stripes of period p0 across the face (a and b); P_DOTS  dots on a 3D lattice of cell p0 (b dots on a)
//   P_BRICK    running-bond bricks 65 x 210 mm, each brick tinted from a, mortar grey; roughness 0.8; wall along x or z
//   P_BARK     vertical streaks of fbm noise on a; P_WOOD  bands of fbm grain between a and b (fine along y)
//   P_CHECK    checker of squares p0 on the dominant face (a, b); P_IMAGE  texture p0 (an index into Model::texFiles) times p4 (0: 1)
enum Pattern { P_NONE = 0, P_PLANKS, P_STRIPES, P_DOTS, P_BRICK, P_BARK, P_WOOD, P_CHECK, P_IMAGE, P_SCENE = 32 };
struct Mat {
  int type, pattern; float rough, ior;
  V3 a; float p0;   // base colour
  V3 b; float p1;   // second colour (patterns), transmission or tint colour (thin, translucent, see-through)
  V3 e; float p2;   // emission
  int flags; float p4, p5, p6;   // MatFlags; three spare scalars
};
// The light types.  A Scene makes them with sphereLight, dirLight and quadLight (run.h); L_ENV is Ember's own: the
// Environment map of Model::envMap, appended after the Scene's lights.
//   L_SPHERE  p centre, r radius, L radiance; sdir, cosOuter, cosInner make it a spot (cosOuter < -1: omni)
//   L_DIR     p direction towards the light, r cos(half angle), L radiance
//   L_QUAD    p centre, sdir and e2 the two edge vectors (full length: the quad spans p +- sdir/2 +- e2/2), L radiance.
//             Its front is the side cross(sdir, e2) points to; twoSided also lights the back
//   L_ENV     L the map's mean radiance (a stand-in for sampling it by power); the map itself is Params::env
enum LightType { L_SPHERE = 0, L_DIR = 1, L_QUAD = 2, L_ENV = 3 };
struct Light {
  V3 p; float r;        // position (or direction for L_DIR), radius (or cos of half-angle for L_DIR)
  V3 L; int type;       // radiance
  V3 sdir; float cosOuter;  // spot axis (L_QUAD: first edge); cosOuter < -1 means omni
  float cosInner; float power; int pad0, camHidden;   // pad0: the sphere primitive of the light's visible face, or -1;
                                                      // camHidden: an L_QUAD the camera does not see (it still lights)
  V3 e2; int twoSided;  // L_QUAD: second edge, and whether the back also emits
};

// a light's entry in the alias table for picking lights by power (Vose): column i keeps light i with
// probability q and otherwise gives `alias`; pdf is light i's own probability
struct alignas(16) LightAlias { float q; int alias; float pdf; int pad; };

// Haze: a thin scattering medium filling the cone of a spot light, which makes its beam visible to camera rays
// (single scattering, Henyey-Greenstein forward scattering, drifting dust). light: index of the spot light;
// sigma: scattering density per metre (0.5 is a faint beam); reach: how far from the camera along a ray the beam is
// followed, in metres. Shadowing inside the beam is ignored.
struct Haze { int light; float sigma, reach; };
constexpr int MAX_HAZE = 4;
constexpr int MAX_QUAD = 16;
// image textures a scene may load (Model::texFiles).  The limit sizes Params' per-texture table (12 bytes each, in
// constant memory); the texels live in one device buffer whatever the count, so it costs no VRAM of its own.
constexpr int MAX_TEX = 32;

// The Environment map (Model::envMap): an equirectangular image of radiance, as float rgb, with a 2D CDF to
// sample it by luminance x sin(theta).  Orientation (y up): the middle of the image looks along -z, u grows
// towards +x (as seen from inside, the image is not mirrored), the top row is straight up (+y); `rot` turns the
// sky about y (see envDir in kernel.cuh).  cdfRow[y * W + x]: the share of row y up to and including texel x
// (its last is 1); cdfCol[y]: the share of rows up to and including y.  uniform: sample the sphere uniformly
// instead (for tests only: it must give the same image, noisier).
struct EnvMap { const float4* rgb; const float* cdfRow; const float* cdfCol; int W, H; float cr, sr, scale; int uniform; int light; };   // light: its index in Params::lights

// --debug N: what the picture shows instead of the finished render (post.cuh kDebug; names in run.h usage)
enum DebugView { DBG_BEAUTY = 0, DBG_ALBEDO, DBG_NORMAL, DBG_DEPTH, DBG_EMISSION, DBG_LIGHTING, DBG_COUNT };

// --strategy: how a diffuse or glossy vertex finds the lights (kernel.cuh, the path loop)
// mis: light sampling and the scattered ray, weighed by multiple importance sampling (at metal and plastic; quads,
// sphere lights with a face and the Environment map); headlight: primary-ray camera-headlight diffuse (--anim)
enum Strategy { STRAT_LIGHT = 0, STRAT_BSDF = 1, STRAT_MIS = 2, STRAT_HEADLIGHT = 3 };

struct Cam { V3 o, u, v, w; };  // w forward, u right, v up (scaled by tan(fov/2), aspect)
struct Params {
  const Node4* nodes; const Tri* tris; const TriS* tris_s; const Sph* sphs; const Blas* blas;
  const Inst* inst; const Node4* tlas; const int* tlasIdx; const Mat* mats; const Light* lights; const LightAlias* lightAlias;
  int nLights; int W, H; int spp; int sampleBase; unsigned frameSeed; int maxDepth; int strategy;
  Cam cam0, cam1; float aperture, focus; float time0, shutter;   // aperture: lens radius in metres (0: pinhole); focus: distance in metres
  float4* accA;   // denoisable radiance (rgb) + sample count
  float4* accB;   // radiance before the first diffuse vertex (emission, environment through glass)
  float4* accAlb; // first diffuse albedo + depth
  float4* accNrm; // normal + luminance^2 of A
  alignas(16) float scene[16];   // the Scene's parameters: a block the Scene defines, read with sceneParams<Scene>()
  // image textures (P_IMAGE materials: Mat.p0 = texture index): sRGB texels, row 0 at the top.
  // A Scene's Patterns may read them too (a mask atlas, say)
  const uchar4* texData; int nTex; int texOff[MAX_TEX], texW[MAX_TEX], texH[MAX_TEX];
  int nHaze; Haze haze[MAX_HAZE];   // the hazed spot lights this frame (Frame::haze in run.h)
  int nQuad; int quad[MAX_QUAD];    // the L_QUAD lights, by index in `lights`: they are not geometry, so rays test them here
  int nFace;                        // sphere lights (on) with a visible face: MIS has something a scattered ray can hit
  EnvMap env;                       // the Environment map (env.W = 0: none)
};
// store a Scene's parameter block in Params (host side)
template <class S> void setSceneParams(Params& p, const S& s) {
  static_assert(sizeof(S) <= sizeof(p.scene), "the Scene's parameters do not fit in Params::scene");
  memcpy(p.scene, &s, sizeof s);
}
