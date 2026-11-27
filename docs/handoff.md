# Handoff: multiple importance sampling (2026-11-26)

Issue #1 (MIS) is done and closed.  Its comments hold the full
record: the measurements, the design and the decisions.  This note
is where to pick up.

## State

`main` holds all of it, pushed (commits b2987e7, 17fa103, 24d776f,
fc3d79c; the work branches are merged and deleted).

- `--strategy mis|light|bsdf` (`include/ember/run.h`).  `mis` is the
  default: at metal and plastic vertices, quad lights, sphere lights'
  faces and the Environment map are reached both by light sampling
  and by the scattered ray, weighed by the power heuristic.  `light`
  is Ember before MIS; `bsdf` is the scattered ray alone (a check).
- `--despeckle off` skips post's firefly clamp, so `--hdr` holds the
  raw samples: needed for any noise measurement.
- Kernel (`include/ember/kernel.cuh`): `misAt` decides per vertex
  and the path loop passes the decision to both sides (`sampleLights`
  and the scattered ray: `misOn`, `misPdf`, `misP`, `misO`).
  `misProbe` stands in for the scattered ray at a path's last vertex,
  where MIS runs only for rough < 0.3 (it costs a ray there).  The
  light side's pdf is `pickPdf` (RIS candidate pdf) times the point's
  pdf: shared by both sides, so unbiased; exact for one light.
- A sphere light's face shows exactly `L` (the old
  `0.55 + 0.7 cos^2` shading is gone); a spot's face fades outside
  its cone.  Ember warns once when a face is not its light's ball.

## Measured (RTX 4060)

Error at equal time against `--strategy light`
(`tests/mis_measure.py --depth 2`): metal 0.1 under a 1 m quad, 41x
less; a sphere lamp r 0.15, 3.7x; the map's sun on glossy surfaces,
1.6-2.5x; diffuse and small lights, about 1 (the measurement's own
noise is about 10%).  `tour.cu` +3% time, noise unchanged;
`cornell.cu` no change.  All strategies agree to 0.2%.

## How to check

- `python3 tests/lights_test.py`: agreement and noise for quad, face
  and map at `--depth 1` and `2`, the face and spot checks, the
  warning (a few minutes).
- `bash skills/check.sh`: the skills' smoke test.
- `python3 tests/mis_measure.py [--only quad|sphere|spot|env]
  [--depth N]`: the full table (about 15 minutes per depth).

## Open

- `examples/teapot_mis.cu` is uncommitted in this clone: the teapot
  in a studio (polished silver, softbox, strip, lamp) made to show
  MIS.  At 64 spp, 960x540: light sampling 94% error against an
  8192-spp reference and 26% too dark (despeckle clamps its rare
  bright samples); MIS 7.7%, 0.15 s against 0.17 s.  Undecided:
  keep it as an Example (then list it in `examples/README.md`)?
  The comparison sheet is `out/mis_demo/mis_teapot_sheet.png`; `out/`
  is not tracked, and the script that built it was in the session's
  scratchpad (crops, labels and relative RMSE against the reference
  are all it did).
- Not covered by MIS, by decision: a `dirLight` sun (a scattered ray
  sees it only through a Scene's `environment` hook), a sphere light
  without a face, lights through a pane.  `ember-diagnose` lists
  them.
- Plastic under a small quad: `bsdf` reads 0.18% +/- 0.06% above
  `light` (16384 spp x 12 seeds).  Small and unexplained.
- Light sampling's 6x clamp on indirect samples applies to its MIS
  share too, not to the scattered ray's; harmless so far, but a
  depth-2 comparison of strategies on a scene that lights itself
  will show it.
