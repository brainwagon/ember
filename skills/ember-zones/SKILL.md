---
name: ember-zones
description: Judge and fix the lighting and exposure of an Ember render with Ansel Adams' Zone System. Use when a render looks overexposed, washed out, flat, overcast, muddy or too dark; when sunlight lacks punch or shadows are too light or crushed; to set exposure, a key-to-fill ratio or a time of day; to match shots; or when asked to analyse tones, Zones or contrast.
---

# Zone-system lighting for Ember

Ember is the CUDA path tracer at `/home/markv/ember`.  This skill is
for a render that is correct but lit wrong: the tones sit in the
wrong places.  A render that is broken (noise, fireflies, black
pixels, double counting) is `ember-diagnose`; changing the Scene's
lights is `ember-scene` (`lights.md`).

The method is Adams': **place** the subject that matters on a Zone,
then read where everything else **falls**, and change the light, not
the guess, until each falls where the look needs it.  Every claim is
a number from `zones.py`; judge the picture by eye only after the
numbers agree.

`Z=/home/markv/ember/skills/ember-zones/zones.py` below.

## 1. Render the measurement set

One still at the final size (or 960x540 and up), 64 spp and the
denoiser the final uses, from the Scene's working directory (asset
paths are relative):

```bash
S="--still N --spp 64 --denoiser oidn"
./scene $S --size 1920x1080 --out full.png --hdr full.exr
./scene $S --size 1920x1080 --debug 1 --out albedo.png
for g in GROUPS; do ./scene $S --size 960x540 --lights $g --hdr L_$g.exr --out L_$g.png; done
```

`GROUPS` are the Scene's Light group names (its `m.light` calls),
plus `env` if it has an Environment map.  `emit` holds glowing
materials *and* the Environment: list `env` or `emit`, never both.
Done when every group has a file.

## 2. Read the Zones

Choose patches, by pixel in `full.png`, on every subject a viewer
judges the light by: the hero, a lit and a shaded patch of the
**same** material (the contrast pair), the darkest material that
must keep texture, the whitest, the sky.

```bash
python3 $Z read full.png --hdr full.exr --albedo albedo.png \
    --patch hero=X,Y sun_ground=X,Y shade_ground=X,Y ... --map map.png
```

It prints the Zone histogram, the scene in stops against 0.18, and
per patch L*, Zone, stops and albedo; `map.png` is a false-colour
Zone map with a legend.  Done when every patch has a Zone and you
have looked at the map.

## 3. Name what is wrong

Compare the patches with **Targets** and the histogram with
**Looks** below.  Albedo separates a dark *material* from a dark
*light*: a lawn of albedo 0.08 sits two Zones below concrete of 0.28
in the same sun, and that is right.  Done when each patch off its
target has a reason: too much or too little key, too much fill, the
exposure, or the material.

## 4. Take the light apart

```bash
python3 $Z split full.exr sun=L_sun.exr fill=L_fill.exr ... \
    --key sun --patch (the same patches)
```

Each group's share of the frame and of each patch, and key:fill (all
light over all but the key) per patch.  The groups must add up to
the full render (1.00 +/- 0.03; it says when they do not).  Done
when you know which group puts each wrong patch where it is.

## 5. Preview the change

```bash
python3 $Z relight sun=L_sun.exr:1.4 fill=L_fill.exr:0.3 ... \
    --out preview.png --patch (the patches, halved for 960x540)
```

Sums the groups times the weights and finishes them as Ember does,
without bloom: about 2 L* darker than the real render (measured, s02
of the Brian Wagon film: -2.1 median).  It shows a rebalance or an
exposure change (all weights times k); it cannot show a light's new
direction or size.  Done when the preview's patches sit on target.

## 6. Change the Scene and measure again

Put the weights into the Scene (light radiance, `f.envScale`, the
`environment` hook, exposure), re-render step 1 and read again.
Then:

```bash
python3 $Z compare before.png after.png --out sheet.png --labels before,after
```

Done when every patch is on its target Zone (+/- 1, and the hero
exactly), the histogram has the look's signature, and the clipped
share is under 1% outside lights and glints.

## Ember's Zone scale

Zone = L*/10 of the finished image, rounded.  Ember's finish is
exposure, bloom, vignette, ACES per channel, sRGB; `--hdr` is
radiance x exposure before bloom.  So a Zone is a level of `--hdr`:

| Zone | L* | `--hdr` | stops vs 0.18 |
| --- | --- | --- | --- |
| I | 10 | 0.021 | -3.1 |
| II | 20 | 0.039 | -2.2 |
| III | 30 | 0.062 | -1.5 |
| IV | 40 | 0.092 | -1.0 |
| V | 50 | 0.133 | -0.4 |
| VI | 60 | 0.189 | +0.1 |
| VII | 70 | 0.275 | +0.6 |
| VIII | 80 | 0.431 | +1.3 |
| IX | 90 | 0.836 | +2.2 |

0.18 lands on L* 58.7, Zone VI, not V.  The curve is steep through
the middle: Zones III to VII are each only about half a stop wide
(0.5 to 0.6), so a change of one stop moves a mid-tone two Zones,
twice what it would on Adams' film.  VIII is 0.75 stop, IX 1.4, and
X begins at 1.5 (+3 stops).

## Targets

Adams' placements, as Ember renders them in daylight:

- **X**: the sun's disc, glints, light sources.
- **IX**: white without texture: the whites of cartoon eyes.
- **VIII**: white with texture: white paint, sunlit cloud.
- **VII**: sunlit pale ground: concrete, light stone, sand.
- **VI**: light skin; clear sky away from the sun.
- **V**: middle grey; dark skin; saturated reds and blues in sun.
- **IV**: sunlit dark material (brick, foliage, lawn); open shade.
- **III**: the average shadow: full texture, clearly dark; black
  rubber (albedo 0.06) in full sun.
- **II**: deep shadow with a trace of texture.
- **I, 0**: holes, crevices, the shadow under a contact.

## Looks

Measured on the Brian Wagon film's s02 (a toy wagon on a sidewalk),
before and after it was relit for sunlight:

| | overcast (before) | sunlit summer (after) |
| --- | --- | --- |
| 0-II / III-V / VI-VII / VIII-X | 3 / 17 / 35 / 45 % | 12 / 38 / 43 / 7 % |
| sunlit concrete (albedo 0.28) | IX | VII |
| same concrete in shade | VII | III |
| key:fill on the sunlit concrete | 1.5:1 | 2.3:1 |
| sun's share of the frame | 26% | 41% |

The contrast pair is the measure of sunlight: the same concrete is
2.5 stops apart in sun and shade, more than key:fill says, because
the shade loses fill to the wagon above it.  A frame with VIII-X
over about 25% and shade within 2 Zones of sun reads as overcast or
overexposed whatever its exposure; lowering exposure only darkens it
all.  The fix is the ratio: more key, much less fill.

## What the s02 relight taught

- A **sun** is a `dirLight`, set by irradiance; glass and chrome
  show its glint only if the `environment` hook draws its disc
  (`ember-scene`, `lights.md`).  Sunlit concrete of albedo 0.28 on
  Zone VII took irradiance 5 at exposure 1.
- Scale fill, sky and the Environment map together (`f.envScale`)
  to set the ratio; keep the backplate's brightness separately in
  the hook, since the camera sees it at its own level.
- Glossy surfaces (sea, glass, paint) reflect what the hook returns
  for scattered rays.  Return the sky at one level for every ray;
  dimming it when `countEmit` is false turned the sea black.
- A **low-albedo subject** (a lawn of 0.07-0.09) stays at Zone IV in
  the same sun.  To place it higher, raise exposure for the shot (as
  Adams placed a dark subject), not the sun alone, which would
  blow the whites.
- A backlit sun puts the hero in its own shadow (Zone III); a
  reflector-card fill (the fill light at 0.8 of its old level, not
  the 0.19 the other fills got) lifts it out of III without lifting
  the shadows on the ground.
