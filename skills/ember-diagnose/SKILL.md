---
name: ember-diagnose
description: Diagnose an Ember render that looks wrong. Use for noisy or grainy renders that will not clear, fireflies, blown-out lines or glints, black or NaN pixels, light leaks, a scene too bright (double counting), banding or blotches, slow frames, crashes or error messages, or when asked why a path-traced image is wrong. Isolates the cause with --lights, --debug, --nrm, --matmask, --seed, --strategy and --cam.
---

# Diagnosing an Ember render

Ember is the CUDA path tracer at `/home/markv/ember`.  This skill is
for a render that is wrong; to write a Scene read `ember-scene`, to
render read `ember-render`; for one that is correct but lit wrong
(overexposed, flat, overcast), `ember-zones`.  Worked stories: `stories.md` (the rail
blowout; the thin-glass double count).

The method is **bisect**: shrink the picture until one cause is left.
Each step below ends with a question that decides the next.

## 1. Reproduce small

One still: `--still N` (or `--time T`), `--size 640x360`, `--spp 64`,
`--denoiser none` (the denoiser hides what you are looking for), and
`--cam` to put the camera on the symptom.  Write `--hdr x.pfm` too.
Done when the symptom shows in under a second.

## 2. Noise or a stable fault?

Render twice with `--seed 1` and `--seed 2` and compare:

```bash
python3 /home/markv/ember/skills/ember-diagnose/imgstat.py \
        diff a.pfm b.pfm
```

Noise moves with the seed; a fault stays where it is (the rail
glints were "stable features, not noise": at 512 spp they settled
into blobs).  Two seeds that differ by under 0.5% bias, 1% spread and
4 blocks over 25% are the same image (`diff` prints the numbers; on
`tour.cu` at 256 spp with OIDN: 0.00% and 0.13%).  The film's
`src/equiv.py` is the same method grown into a check: it renders
reference frames once, then scores a changed build against them in
tiers (identical, near, noise, FAIL), and says what it cannot see.
Run it on any two directories of `fNNNN.pfm` and `fNNNN.ppm`:
`python3 /home/markv/christmas-songs/99-interlude/src/equiv.py REF
TEST`.  Its blind spot, measured: a 3% exposure change fails, but a
spot light that lit a small corner of the image passed as noise.  A
clean score is not proof; pair it with an analytic test (story 2).

## 3. Take the frame apart

- `--lights GROUP` keeps one Light group (the Scene's names, light
  indices or ranges `12-20`; `emit` glowing materials and the
  Environment, `env` the Environment map alone).  Groups add up: the
  sum of per-group renders equalled the full render to 0.8% (mean) on
  `tour.cu`.  Which group causes the symptom?
- `--debug N` shows a buffer instead of the render (listed in
  `--help`): 1 albedo, 2 normals, 3 depth, 4 emission (lights, glow,
  Environment, Haze, seen directly or in mirrors and glass), 5 diffuse
  lighting before albedo.  4 and 5 are the raw, undenoised buffers.
- `--nrm n.exr` and `--hdr h.exr` write first-hit normals and linear
  radiance (before bloom and tone curve; `.png` gives a preview).
- `--matmask NAME` renders one material as a flat emitter on black: a
  coverage mask.  `imgstat.py mask h.pfm mask.exr` gives the mean of
  a render over those pixels ("rail pixels" in the story).
- `--strategy` is how diffuse and glossy surfaces find the lights.
  `mis` (the default) weighs light sampling against the scattered ray
  at metal and plastic, for quads, sphere lights' faces and the
  Environment map; `light` is light sampling alone (Ember before
  MIS); `bsdf` only the scattered ray, which counts every emitter it
  hits.  All three must agree: they do to
  0.2% (`tests/mis_measure.py`), so a difference is a bug.  Under
  `bsdf` a sphere light without a face, or a sun the Scene's
  `environment` hook does not show, goes dark.  `headlight` is not
  a light strategy but a preview (what `--anim` uses): first hits
  shaded from the camera, no shadows or bounces, so it agrees with
  nothing.
- `--despeckle off` skips post's firefly clamp, so `--hdr` holds the
  raw samples: use it with `--denoiser none` to measure noise.
- `imgstat.py stats h.pfm --top 10` gives mean, max, NaN/Inf count,
  the brightest pixels' places and the share of light in the top 0.1%
  of pixels.  Share far above a few % without a light in view means
  fireflies or glints.
- Remove things: a minimal Scene (one floor, one light) and the
  formula below is the cleanest test of a suspected double count or a
  missing light.

Done when one group, one material or one surface is named.

## 4. By symptom

**Fireflies** (isolated bright pixels that move with `--seed`).
Ember clamps what a light sample adds after the first diffuse vertex
to 6, and post limits a pixel to 1.6 times its second-brightest
neighbour (also with `--denoiser none`; `--despeckle off` lifts
that), so lone fireflies are softened and clusters survive.  Causes: a small bright light found
only by bounces (glass casts a full shadow, so light behind glass
arrives only by chance paths); an `M_EMIT` that is not a light's
face; a sun or lamp in an `environment` hook returned on every hit
rather than when `countEmit`.  Fix: make it a real light with a
visible face (`MF_NEE`), lower the radiance or raise the radius, make
a window `M_THIN` or `MF_SEETHRU`, then more spp.

**Blown-out lines, glints, bright edges** that stay put (the rails).
Suspect shading normals that face away from the camera.  `--debug 2`
or `--nrm` on a flat face should be one colour: a gradient across it
means `param` smoothed a hard edge (measured on a flat bar: gradient
without `creaseV`, flat with it).  Ember turns a normal that faces
away toward the true surface, but a `surface` hook that changes `n`
runs after that.  Use `--matmask` to measure the surface, `--lights`
for which light it reflects.  Story 1.

**Black or NaN pixels.**  A NaN radiance is replaced by 0, so NaNs
show as black specks, not NaN files.  Ember counts them: after a
frame in which any sample was zeroed it prints `frame N: K NaN
samples zeroed` on stderr (K counts samples, spp times pixels
covered; none printed means none occurred).  Find the surface with
`--matmask` and `--lights`, or by shrinking `--cam` until K drops;
the usual sources are a Pattern or `surface` hook that divides by
zero or takes the square root or log of a negative, and a
normalised zero vector.  `imgstat.py stats` counts any NaN that
reaches the image (the kernel clears the albedo, normal and depth
of such a sample too).  Whole black surfaces: a normal flipped by a
`surface` hook; glass with inward winding (dark, mirror-like; build
it outward); a light never set in `frame()`, or set at the wrong
index (the index is the order of `m.light` calls); a `frame` or hook
with a mistyped signature, which is silently ignored (a `frame`
that never runs leaves every light off, and nothing is printed); a
camera looking exactly along y (up is +y), which renders a flat
frame: offset the target by a millimetre.

**Light leaks.**  `--lights` one light and look for light where
none should be.  Quads that only touch leak a hairline along the
shared edge (1e-6 of sun radiance: invisible lit, a line in the
dark); give walls thickness or overlap them.  A `MF_SEETHRU` or
`M_THIN` surface passes shadow rays: check the material is the one
you meant.  A quad light casts no shadow and is not geometry.

**Too bright / double counting.**  Compare with the formula: a
sphere light (radiance `L`, radius `r`) at distance `d` straight
above a diffuse surface of albedo `rho` gives `rho L (r/d)^2`
(measured 0.04168 against 0.04167); a quad light gives `rho L F`
with form factor `F` (`tests/lights_test.py`).  The counting rule: a
camera ray or a delta path (mirror, glass, thin pane) counts the
emitter it hits; a path that scattered does not, because light
sampling already covers it.  Breaks: a light's face without
`MF_NEE`; a sky hook returning a sampled light's disc always; a
Scene shading that adds a light the Scene also declares.  Story 2.

**Noise that will not converge.**  Quadrupling spp should halve the
noise.  If not: fireflies (above); a near-light grid whose lights
moved (it is built once, so the image stays right but the noise
stays high: 3.1 times the noise measured; set `near = false` on
moving lights); light reached only through glass or a mirror;
hundreds of lights of very different power (adjust `weight`); a
denoiser run too early (OIDN at 8 spp blotches flat floors: use 16
or more, or `--denoiser none` to see the raw noise).

**Grainy highlights on polished metal.**  Light sampling rarely
lands in a narrow reflection lobe, so metal at `rough` 0.07 to about
0.2 reflecting a large light is noisy; MIS (the default) fixes most
of it.  Measured, error at equal time against `--strategy light`
(`tests/mis_measure.py`, default `--depth 2`): metal 0.1 under a 1 m
quad, 41 times less; under a sphere lamp of radius 0.15 (with its
face), 3.7; the Environment map's sun on metal or plastic, 1.6 to
2.5; diffuse, no change.  Left grainy: a sphere light without a face
(MIS needs a ray to hit something: give it one), a sun from
`dirLight`, a light seen through a pane, and, on a path's last
bounce, glossy surfaces of `rough` 0.3 and up (MIS there costs a ray
and gained nothing measurable).  Otherwise add spp, or go below
`rough` 0.07 (a mirror, which follows the reflected ray).

**Slow frames.**  Time two frames before an hour-long range.  Isolate:
`--cam` and `--time` to find what costs (the film runs 1.3 s with the
camera in the dark, 7.9 s at the tree); `--lights none` against full
shows light-sampling cost; `--size` and `--spp` scale linearly.  A
frame over about 50 megapixels is off the cliff, and the cause is
measured: video memory.  The buffers take 152 bytes a pixel (179
with OIDN); when they pass the free video memory (7.4 GB, so 50
megapixels, on the RTX 4060) Windows pages them to system memory and
the render kernel can run 40 to 80 times slower: 9000x5000 took
0.57 s six times in six, 10000x5625 took 1.07 s or 47 s about
equally often at 4 spp.  A ballast allocation that left a 9
megapixel frame too little memory did the same (8.5 s against 0.13
s), so it is not a buffer size or the launch grid.  Ember prints
`warning: a WxH frame needs about X GB of video memory ...` before
it renders; render smaller (`tests/fixes_test.py` checks all of
this).  The `ptxas` lines in the build output give registers and
spills of the render kernel: 64 registers is the cap; they print
only when non-zero, which every Scene is (stores/loads in bytes:
1278/1660 for `tour.cu`, 1242/1584 for the Examples, 978/1040 for
the film).  The film tried caps of 72, 80 and 96: slower than 64
although they spill less.  Its other trials (block shape, one
process with overlapped frames, a distance-culled stack) were within
1%; the alias table gave 1.5% against an estimate of 5 to 15%, the
4-wide BVH 16%.  Measure before building.

**Crashes and messages.**  Most print a line and exit 1:
`CUDA <error> at file:line`; `N instances (at most 256)` (merge
static parts into `m.stat`); `BVH: traversal needs a stack of N`;
`instance of unknown prototype "x"`; `instances(t) and instances(t +
shutter) placed N and M parts`; `no material x`; `too many textures`
(32); `cannot read texture x`; `more than 16 quad lights`; `more than
4 hazed lights`; `this build has no OIDN support`; `unknown option`;
`--out needs %04d to write more than one frame`.  Two warnings let
the run go on: `haze on light N: not a spot light, ignored`, and the
two above (`frame N: K NaN samples zeroed`, `warning: a WxH frame
needs ... video memory`).

Done when the cause is named, a change removes the symptom in the
small reproduction from step 1, and the same change leaves two seeds
of the full frame within noise of the old render everywhere else
(`imgstat.py diff`).
