---
name: ember-diagnose
description: Diagnose an Ember render that looks wrong. Use for noisy or grainy renders that will not clear, fireflies, blown-out lines or glints, black or NaN pixels, light leaks, a scene too bright (double counting), banding or blotches, slow frames, crashes or error messages, or when asked why a path-traced image is wrong. Isolates the cause with --lights, --debug, --nrm, --matmask, --seed and --cam.
---

# Diagnosing an Ember render

Ember is the CUDA path tracer at `/home/markv/ember`.  This skill is
for a render that is wrong; to write a Scene read `ember-scene`, to
render read `ember-render`.  Worked stories: `stories.md` (the rail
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
neighbour (also with `--denoiser none`), so lone fireflies are
softened and clusters survive.  Causes: a small bright light found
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
show as black specks, not NaN files; `imgstat.py stats` counts any
that reach the image.  Whole black surfaces: a normal flipped by a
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

**Slow frames.**  Time two frames before an hour-long range.  Isolate:
`--cam` and `--time` to find what costs (the film runs 1.3 s with the
camera in the dark, 7.9 s at the tree); `--lights none` against full
shows light-sampling cost; `--size` and `--spp` scale linearly.  A
frame over about 50 megapixels is off the cliff: 8960x5040 took
0.56 s and 10000x5625 took 50 s at 4 spp (video memory is probably
oversubscribed; render large images in tiles or smaller).  The
`ptxas` lines in the build output give registers and spills of the
render kernel: 64 registers is the cap, spills print only when
non-zero (1266 bytes for `tour.cu`, with its hooks; none for the
Examples).  The film tried caps of 72, 80 and 96: slower than 64
although they spill less.  Its other trials (block shape, one
process with overlapped frames, a distance-culled stack) were within
1%; the alias table gave 1.5% against an estimate of 5 to 15%, the
4-wide BVH 16%.  Measure before building.

**Crashes and messages.**  Every one prints a line and exits 1:
`CUDA <error> at file:line`; `N instances (at most 256)` (merge
static parts into `m.stat`); `BVH: traversal needs a stack of N`;
`instance of unknown prototype "x"`; `instances(t) and instances(t +
shutter) placed N and M parts`; `no material x`; `too many textures`
(16); `cannot read texture x`; `more than 16 quad lights`; `more than
4 hazed lights`; `haze on light N: not a spot light, ignored`;
`this build has no OIDN support`; `unknown option`; `--out needs
%04d to write more than one frame`.

Done when the cause is named, a change removes the symptom in the
small reproduction from step 1, and the same change leaves two seeds
of the full frame within noise of the old render everywhere else
(`imgstat.py diff`).
