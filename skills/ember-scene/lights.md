# Lights, Haze, Light groups, the Environment

Source: top of `include/ember/run.h`, `model.h`, `types.h`.  All of it
is used in `tour.cu`; `examples/cornell.cu` (quad) and
`examples/materials.cu` (Environment map) show the rest.

## Declare in build(), shape in frame()

```cpp
int L_KEY = m.light({"key", "lamps"}, /*weight=*/1.0f, /*near=*/false);
...
void frame(float t, ember::Frame& f) {
  f.lights[L_KEY] = ember::sphereLight(pos, radius, radiance);
}
```

`m.light` fixes the light's index and its **Light group** names (what
`--lights` switches).  `frame()` sets what each looks like; a light
never set there has radiance zero (off).  `weight` multiplies the
power by which lights are picked (the film's fire 2.0, headlight
0.3); `near` puts a static light in the near-light grid (see
`SKILL.md` Limits).

| Light | Make it with | Notes |
| --- | --- | --- |
| sphere | `sphereLight(p, r, L)` | a ball of radiance `L` |
| spot | `spot(light, axis, outer, inner)` on a sphere light | cone half angles in radians; fades between |
| distant (sun, moon) | `dirLight(dirTowardsLight, halfAngle, L)` | a disc; a sun is half angle 0.0047 (real) to 0.026 (`materials.cu`) |
| quad (softbox, panel, window) | `quadLight(centre, e1, e2, L, twoSided=false)` | edge vectors at full length; emits to the side `cross(e1, e2)` points to; not geometry: casts no shadow, the ceiling needs no hole; seen by camera and bounce rays (`hidden(quadLight(...))`: not by the camera, so a softbox can sit in shot); at most 16 |
| Environment map | `m.envMap(path, scale, rotY)` | below |

Every light is sampled directly (resampled importance sampling) and
is also an emitter a ray can see.  The counting rule: a camera ray,
or one only mirrored, refracted or passed through, counts the
emitter it hits; a ray that scattered off a diffuse or glossy
surface does not, because light sampling already covers it.  One
exception, automatic: a ray scattered off metal or plastic that hits
a quad light, a sphere light's face or the Environment map counts it
in part, weighed against light sampling (multiple importance
sampling), which clears glossy reflections of lights (`--strategy`
in ember-diagnose).  A sphere light without a face, and a sun, stay
light sampling's alone.

**A sphere light is invisible unless the Scene places its face**:
a sphere in `m.sph` with `light = index` and an `M_EMIT` material
flagged `MF_NEE` (see `tour.cu`'s lamp).  The light's radiance
(from `frame()`) is what the face shows, the same from every angle:
seen directly it is a flat bright disc, exactly what light sampling
delivers (`tests/lights_test.py` checks both).  The face must be the
light's own ball, the same centre and radius each frame: Ember warns
(`light N's face ... is not its sphere`) when they differ by more
than 1%, as reflections of it would come out wrong.

## Units and exposure

Radiance, not watts.  A sphere light of radiance `L` and radius `r`
lights a surface straight below at distance `d` to
`albedo * L * (r / d)^2` (measured: 0.04168 against 0.04167
predicted).  After exposure 1 and the ACES curve, 1.0 is 80% grey and
about 3 is white; `exposure(t)` or `--exposure X` scale it.  Pick `L`
so what you see is about 0.2 to 1.  The sun: radiance 1500 at half
angle 1.5 degrees is about 3 W/m2, a white surface at radiance 1
(`materials.cu`); the real sun's half angle is 0.0047.  Under such a
sun a 0.75 albedo floor nearly clips: use albedo 0.5 to 0.6 for
light things and `--exposure 0.9` (`teapot.cu`).  The Cornell
quad light is 18.4 15.6 8 with exposure 1.7.

A `dirLight` of half angle `h` and radiance `L` gives a surface
facing it the irradiance `E = L 2 pi (1 - cos h)`; choose `E`, then
`L` (sunlit concrete of albedo 0.28 sits on Zone VII at `E` 5,
exposure 1: `ember-zones`).  Nothing draws its disc: a camera,
mirror or glass ray looking at the sun sees the Environment, so a
glass dome or chrome shows no glint until the `environment` hook
returns the disc when `countEmit` (below), with a faint aureole a
few degrees wide so a small glint reads.

Lights are picked in proportion to power (luminance x area x
`weight`; a `dirLight`, luminance x its disc's solid angle, on the
same scale: the irradiance it gives), mixed with the near-light grid;
use `weight` to rebalance.

## Haze (a visible beam)

`f.haze(light, sigma, reach=3)` on a **spot** light: single scattering
in a thin medium inside its cone, forward scattering, drifting dust.
`sigma` is density per metre (0.5 is faint; `mesh.cu` uses 1.2); `reach`
how far from the camera the beam is followed. At most 4 per frame; a
non-spot light is ignored with a message. Shadows inside the beam are
ignored. It glows when the camera looks into the beam.

## Light groups

`--lights key,spot` keeps only those groups (names, indices, or ranges
`12-20`) and switches every other light off.  Besides the Scene's
names there are two: `emit` (every glowing material not given another
group by `m.glow(group, mat)`, and the Environment map) and `env`
(the Environment map alone).  `--lights none` is everything off.  A
render per group, added up, equals the full render: that is how the
film's rail blowout was traced to the tree bulbs, the fire or the
moon.  A sky made by an `environment` hook is in a group only if the
Scene puts it there with `f.on("emit")` (do it).

## The Environment

What a ray sees that leaves the geometry.  Either:

- an Environment map: `m.envMap("sky.exr", scale, rotY)`, an
  equirectangular `.exr` or `.hdr` of linear radiance.  **No HDRI
  ships with Ember and there is none on this machine: do not search
  the disk** (a `find /` hangs).  Write one: `writeSky()` in
  `examples/materials.cu` or `examples/teapot.cu` fills an
  equirectangular image procedurally and saves it with
  `ember::writeEXR`; copy it.  Orientation,
  y up: the middle of the image looks along -z, u grows towards +x,
  the top row is straight up; `rotY` (radians) turns the sky
  anticlockwise seen from above.  It is also a light, sampled by
  luminance and by the BSDF, so a sun in it casts a sharp shadow with
  little noise; keep real sun radiance in the file (hundreds to
  thousands), not clipped.
- an `environment` hook (procedural sky; `mesh.cu`, `tour.cu`).
  Return the sky every time, and a bright disc that is also a light
  only when `countEmit` is true, or a bounce that reaches it gets it
  twice.

With both, the hook decides what rays see and the map still lights
the Scene; the hook may add `envRadiance(dir)` when `countEmit`.  A
Scene with neither sees black outside (`cornell.cu`).
