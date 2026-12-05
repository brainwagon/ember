---
name: ember-scene
description: Write a 3D Scene for Ember, the CUDA path tracer at /home/markv/ember. Use to render a 3D scene, make a picture or animation of something (a teapot, a room, a product shot) with a path tracer, model geometry from code, add a material, light, HDRI or camera move, or whenever Ember is named. Covers the Scene interface, Model API, Modelling toolkit, materials, lights, instances and limits.
---

# Writing an Ember Scene

Ember is a header library (`/home/markv/ember`).  A **Scene** is one
C++ file (geometry, materials, lights, camera, motion) that
`bin/ember-build` compiles into its own renderer program.  Use the
terms of `GLOSSARY.md`: Scene, Scene parameters, Environment,
Environment map, Pattern, Light group, Haze, Modelling toolkit.

To render the Scene, read `ember-render`.  When a render looks
wrong, read `ember-diagnose`; when it is lit wrong (washed out,
flat, too dark), `ember-zones`.

## Start from an Example

1. Pick the nearest `examples/*.cu` (paths in `/home/markv/ember`)
   and copy it out of the repo:
   - `mesh.cu`: the whole interface in 100 lines; lathe and tube;
     OBJ and PLY in and out; sphere light, spot with Haze;
     an `environment` hook.
   - `cornell.cu`: a closed room lit by a quad light; sets
     `cli.args.maxDepth` for more bounces.
   - `materials.cu`: one sphere per BSDF; an HDRI Environment map.
   - `teapot.cu`: a product shot and a turntable: a procedural HDRI
     sky written by the Scene, spout and handle as `tube` along a
     smooth `curve()`, a lid and knob from `revolve`, a camera that
     orbits once in `duration`.  Written from these skills alone.
   - `robot.cu`: a character: a humanoid rig of 49 instanced parts
     placed by forward kinematics from a `Pose` of joint angles, a
     walk whose feet are planted and whose legs come from two-bone
     IK, `--pose` presets, and a `--gait` command that measures foot
     slip and ground contact.  Copy it for anything with joints.
   - `/home/markv/ember/skills/ember-scene/tour.cu` (beside this
     skill, not in `examples/`): every part of the interface once
     (all shapes, materials and Patterns; every light type; motion
     blur; Scene parameters; all four device hooks; a Scene option).
     It builds and renders; lift pieces from it.
2. `/home/markv/ember/bin/ember-build myscene.cu -o myscene` (about
   12 s).  It prints the OIDN line, nvcc remarks and `ptxas`
   register lines, and any error.  Run it from a directory where
   `out/` may be written: the Examples create `out/` for their files.
   Every path a Scene uses (`m.envMap`, `m.texture`, `saveOBJ`) is
   relative to the working directory, so run the binary from the
   same place each time.
3. `./myscene --still 0 --size 640x360 --spp 16 --denoiser oidn
   --out a.png`, then look at it (see `ember-render`).

Done when the Scene builds, a still renders with no message on
stderr beyond the summary lines (`static tris`, `BVH:`, `frame`), and
`--debug 2` (normals) shows flat faces flat and curved ones smooth.

## The Scene interface

Full comments: top of `include/ember/run.h` (host) and
`include/ember/kernel.cuh` (device hooks).  Shape of a Scene:

```cpp
#include <ember/run.h>
struct MyScene {
  static constexpr float fps = 24, duration = 1;        // required
  void   build(Model& m);                               // required
  void   instances(float t, std::vector<PlacedInst>&);  // required
  Camera camera(float t);                               // required
  // optional, found by name:
  static constexpr float shutter = 0.5f / fps;          // seconds open
  void  frame(float t, ember::Frame& f);                // per frame
  float exposure(float t);  float fade(float t);
  void  options(ember::Cli& cli);
  // device hooks (static __device__), also optional:
  static __device__ V3 environment(Ray r, float time, bool countEmit);
  static __device__ void pattern(int id, const Mat& M, int mat,
        Surf& s, bool tri, const M34& F, float time);
  static __device__ V3 shadowTint(int mat, const Mat& M,
        float u, float v, V3 tr);
  static __device__ void surface(Surf& s, Rnd& R);
};
int main(int c, char** v) { return ember::run<MyScene>(c, v); }
```

- A hook whose signature differs from the one above is silently
  ignored: a misspelt `frame` leaves every light off and the render
  black, with no message.  Copy the signatures exactly, and end the
  file with the `static_assert`s of `tour.cu` (`has_environment<S>`,
  `has_pattern<S>`, `has_shadowTint<S>`, `has_surface<S>`,
  `ember::has_host_frame<S>` ...): a wrong signature then fails the
  build (tested).
- `camera(t)` returns `Camera{pos, tgt, fov, aperture, focus, roll}`:
  fov is vertical degrees, aperture the lens radius in metres (0 =
  pinhole), focus a distance in metres, roll an optional Dutch angle
  in degrees (positive tips the horizon down to the right; `--cam`
  takes it as a ninth value).  Up is +y: a view exactly along y
  renders a flat frame (measured); offset the target by a millimetre.
  A turntable: `float a = a0 + 2 * PI * t / duration;` and
  `pos = tgt + v3(R * sinf(a), h, R * cosf(a))`; with `duration` one
  full turn the video loops, and `--still 0` is the angle `a0`.
- `frame(t, f)` runs once per frame: set `f.lights[i]` (one per
  `m.light`, all zero = off), change materials through the copy
  `f.mats[f.model.M("name")]`, call `f.params(S)` for Scene
  parameters, `f.haze(light, sigma)` and `f.look` (grain, bloom, a
  colour cast).  `f.on("group")` is false while `--lights` switches
  the group off.
- `options(cli)` adds `--flags` (`cli.opt`) or commands that run after
  `build()` (`cli.command`), and may set the defaults of Ember's own
  options.  Bounces are Ember's `--depth N` (default 2 diffuse or
  glossy vertices: direct light plus one bounce); a Scene that wants
  more sets `cli.args.maxDepth` in `options` (`cornell.cu` uses 6)
  and the command line still overrides it.
- Scene parameters: a plain struct of at most 64 bytes, stored with
  `f.params(S{...})` and read on the GPU with `sceneParams<S>()`.
- Frame `f` is at `t = f / fps`; a still is `--still N`.  The default
  range is `duration * fps` frames.

## Conventions

Metres; y up; right-handed; linear Rec.709; aperture radius in
metres; time in seconds.  Radiance times exposure of 1.0 comes out as
80% (linear) after the ACES curve, and about 3 is white.  Surfaces
are two-sided (winding is free) except M_GLASS (see Limits).  Image
textures have row 0 at the top; uvs have v = 0 at the bottom (OBJ
too), so `quad(a, b, c, d)` shows an image once, upright, with `a`
at its bottom left, `b` bottom right, `c` top right, `d` top left.
Use real sizes (a 6 cm vase is 0.06): the ray epsilons below assume
them.

## The Model API (`include/ember/model.h`)

`build(Model& m)` fills in:

| Member | Use |
| --- | --- |
| `m.add(name, type, a, rough=.5, pattern=P_NONE, b=0, e=0, p0=0, ior=1.5, flags=0)` | a material; returns its index; `m.M(name)` looks it up. Extra scalars: `m.mats[i].p1`, `.p4` ... |
| `m.stat` (a `Mesh`) | static triangles in world space; every shape of the toolkit appends here |
| `m.sph` (`SphH{c, r, mat, light}`) | static spheres (exact, cheap); `light >= 0` makes one the visible face of that light |
| `m.protos[name] = Proto{mesh, spheres}` | geometry of a moving part, in its own frame |
| `m.image(name, file, type=M_DIFFUSE, rough=.5, scale=1)` | a material painted with an image (`.png`, `.jpg`, `.ppm`): loads the texture and makes the `P_IMAGE` material; returns its index |
| `m.texture(file)` | index of an image texture, the `p0` of a `P_IMAGE` material (`m.image` calls it) |
| `m.light({groups}, weight=1, near=false)` | declares a light; returns its index |
| `m.glow(group, mat)` | puts a glowing material in a Light group (default "emit") |
| `m.grid` | the near-light grid (see Limits) |
| `m.envMap(path, scale, rotY)` | an HDRI Environment map |

Details of each material, Pattern and light: `materials.md` and
`lights.md` beside this file.  Shapes with signatures: `toolkit.md`.
Read all three before writing a Scene of your own.

## Instances and motion

`m.protos["fan"] = ...` builds a part once in its own frame;
`instances(t, out)` places it: `out.push_back({"fan", Mt(p) *
Mrz(angle)})`.  Ember calls `instances` at `t` and `t + shutter` and
blends the two transforms per path sample: that is the motion blur
(the camera blurs too).  Return the same parts in the same order
every time: a different count stops the run with an error, a
different order blends the wrong parts.  `m.stat` and `m.sph`
never move.  A pose is blended linearly, matrix element by element,
so keep a part's turn within one shutter small (a part that turns 60
degrees in a shutter shrinks to 87% of its size mid-blur; spin
wheels slowly, or raise the frame rate).  `tour.cu` has a spinning
`fan`; the film's `scene/anim.h` places a train by arc length and
each axle on it.

## Limits (all from the code; the host refuses or says so)

- Instances: at most 2046 of your own per frame (2048 in all; the
  static triangles and static spheres take two).  Beyond that:
  `N instances (at most 2048)`.  Merge parts that never move into
  `m.stat`.
- BVH stack: 64 for a prototype's tree, 64 for the instance tree.
  The host prints `stack N` in the `BVH:` line and refuses to render
  past the limit; the film (1.2 M triangles) needs 49.
- Textures 32 (`MAX_TEX`); quad lights 16; Haze on at most 4 spot lights; Scene
  parameters 64 bytes; a BVH leaf holds 16 triangles.
- Near-light grid: only lights declared `near = true` are in it.  It
  is built once from their positions in the first frame that is
  rendered, so near lights must not move.  If one does, the image is
  still unbiased but the sampling keeps aiming at the old place: a
  light that moved across a floor gave 3.1 times the noise of a
  fresh grid (measured), the same as `near = false`.  Moving lights
  take `near = false`; many static small ones (the film's 503 bulbs)
  take `true` with a grid that covers where they matter.
- Ray epsilons are tuned for metres and for centimetre-scale parts:
  hits nearer than 0.01 mm are ignored, a bounce leaves its surface
  by 0.2 mm, shadow rays by 0.3 mm.  Features thinner than about
  0.5 mm, or faces within that of each other, are unreliable.
- Glass (`M_GLASS`) casts a full shadow: light does not reach what is
  behind it by light sampling.  `M_THIN`, `M_ADDITIVE` and any
  material with `MF_SEETHRU` pass shadow rays (tinted by `b`).
- The `surface` hook runs after Ember turns the shading normal to
  face the eye.  A normal it changes must still face the eye, or
  that hit goes black (measured: flipping it blackens the surface).
  A `pattern` hook runs before the fix, so it may tilt `s.n`.
- A sky in an `environment` hook is not in any Light group unless the
  Scene gates it (`f.on("emit")`, as in `tour.cu`).  Return the sky
  always, and a sun disc that is also a light only when `countEmit`.

## Modelling lessons the film learned

The film (`/home/markv/christmas-songs/99-interlude`, its
`README.md` and `docs/rail-blowout.md`) paid for these.

- **Hard edges need separate normals.**  `param` smooths normals
  across its grid.  A flat-faced profile (a rail, a bar, a lathe's
  cylinder rim) smoothed across its corners gets normals tilted up to
  40 degrees off the face, and the renderer then shows the face as
  curved and glinting.  Use `revolve` and `cyl` (corners turning
  more than `CREASE_DEG` = 50 degrees stay hard), or pass
  `creaseV = true` to `param`.  Measured on a square bar: the
  `--debug 2` normals shade across each face without it, and are one
  flat colour per face with it.
- **Shading normals must face the camera.**  Ember now turns a
  normal that faces away towards the true surface, so the old
  blow-out cannot happen from geometry; hard edges still look
  better.  Do not undo that in a `surface` hook.
- **Coincident faces fight.**  Two faces in the same plane (the
  film's sooty firebox ceiling sharing a face with the brick lintel)
  show whichever the BVH visits first: streaks at 3.5 m with exactly
  coplanar faces (measured).  A 0.1 mm gap was clean there; leave
  1 mm.
- **Joints and seams.**  Quads that only touch leak a hairline of
  light along the shared edge (measured: about 1e-6 of a 1500
  radiance sun).  Give walls thickness (`box`) or let them overlap.
  The seam where a lathe closes is invisible (its normals jump 0.01
  across it, against 0.004 between neighbours).
- **Glass is a closed solid with outward winding.**  `revolve`,
  `cyl` and `roundBox` face out when the profile runs bottom to top
  up the outside; a profile run backwards gives dark mirror-like
  glass (measured).  For `param`, set `flip` so `du x dv` points out
  (`facesIn` helper in `geom.h`).
- **Small bright things must be lights.**  Make a lamp or a sun
  `m.light` plus a `sphereLight`/`dirLight`; an M_EMIT sphere that is
  not a light's face (or an emitter hit only by bounces) is found
  only by chance and renders noisy.

Done when every shape was built at its real size, hard edges came
from `revolve`/`cyl`/`creaseV`, every light in `frame()` has its
index from `m.light`, and a `--lights` run per group shows each does
what you meant.
