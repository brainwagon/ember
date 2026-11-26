# Two diagnoses, worked

Read these for the shape of a diagnosis, not only the answers.

## Story 1: the rail blowout (a stable fault in the surface)

Source: `/home/markv/christmas-songs/99-interlude/docs/rail-blowout.md`
(read it; it has the figures).  In the film the rails glowed like
neon in the track-level shots, a smokebox rim showed a crescent, an
iron rod a streak, the tin ceiling flecks.

What the diagnosis did, in order:

1. **Measured on a mask.**  `--matmask rail` renders the rails as a
   flat emitter; the `--hdr` radiance over those pixels was 5 to 22
   times the level that tone-maps to white, 14 to 27% clipped.  A
   number on a mask turns "looks too bright" into a quantity to
   drive down.
2. **Took the lights apart.**  `--lights` per group, added up,
   reproduced the full render (37.2 against 37.1): light sampling was
   consistent.  But the culprit light changed with the shot (tree
   bulbs 88% at 12 s, fire 95% at 28 s, moon 70% at 56 s): the light
   was always just the brightest one in the direction the broken
   reflection pointed.  A cause that follows the shot, not a light,
   is in the surface.
3. **Looked at the normals.**  `--nrm` showed shading normals tilted
   up to 16 degrees away from the camera on flat rail tops.  The same
   view today: `--debug 2` of a flat bar built with `param` shows a
   gradient across each face; with `creaseV` one colour per face.
4. **Found the chain.**  `param` took central differences, so at a
   profile corner the vertex normal was halfway between two faces and
   blending across a flat face swept it from +41.5 to -41.5 degrees.
   The kernel's repair for a normal facing away added too little at
   grazing angles (the rails were seen at 6 degrees), and the metal
   reflection divided by the cosine to the camera, clamped at
   1e-6: up to 250,000 times too much light.
5. **Proved it before fixing.**  A scratch build blacked out the
   first-hit pixels whose normal still faced away: 99.7 to 99.9% of
   the rails' light went.  Rougher rails got brighter (55.0 against
   13.8): the light was arithmetic, not optics.
6. **Fixed at the root and the source.**  The kernel now turns the
   normal toward the eye at the end of `getSurf` (after the Patterns)
   and `bsdfEval` returns no reflection if the eye is behind it;
   `param` gained `creaseV`, `revolve` and `cyl` use it, so corners
   over `CREASE_DEG` (50 degrees) stay hard; the rails were rebuilt
   with exact normals.  Rail pixels at 12 s: 13.8 to 0.021, no
   clipped pixels.  Render time unchanged.

Lessons: measure on a mask; a culprit that moves with the shot is a
surface fault; remove the suspect (blackout) before fixing it; keep
the list of explanations that measurements overturned (the document
ends with one: "chrome tubes mirroring the room" was wrong).

Reproduce the symptom's cause in miniature (it is how this skill's
numbers were measured): a 4 cm square bar along z built with `param`,
`nu = 8, nv = 4`, a profile with a corner at every grid line, with
and without `creaseV`; render `--nrm n.png` for both.

## Story 2: the thin-glass double count (a bias, found by a formula)

Source: `git show ba870c6`; the test is `tests/lights_test.py` (the
pane case) with `tests/quad_test.cu --pane T`.

Symptom: a floor lit only through a thin pane (`M_THIN`, tint 0.6)
by a quad light read 96% too bright.  In the film it was moonlight
through the window panes as rare spikes, small enough to hide.

Cause, in the counting rule (`run.h`, top): a camera ray or a delta
path counts the emitter it hits; a scattered path does not, because
light sampling at that surface already reaches the light.  A shadow
ray passes `M_THIN` (tinted), so light sampling reaches the lamp
through the pane.  A scattered path that then transmitted through
the pane was a "delta" event, so the kernel turned emitter counting
back on, and the lamp was counted a second time.  The fix keeps the
ray's old rule through the pane (`countEmit = delta && (s.type ==
M_THIN && trans ? countEmit : true)`); reflection off the pane still
counts.

How it was found and how to repeat it, with numbers measured on this
machine: one floor, one light, a closed formula.  For a unit square
light at height 1 over a floor of albedo 0.5, the floor under it is
`rho * L * F * T` with form factor `F` and pane tint `T` (the test
computes `F`).  Build the old and new kernel and compare:

```bash
cd /home/markv/ember
mkdir -p /tmp/old && cp -r include bin /tmp/old/
git show ba870c6^:include/ember/kernel.cuh \
    > /tmp/old/include/ember/kernel.cuh
/tmp/old/bin/ember-build tests/quad_test.cu -o /tmp/quad_old
bin/ember-build tests/quad_test.cu -o /tmp/quad_new
for b in old new; do /tmp/quad_$b --still 0 --size 32x32 \
  --spp 16384 --denoiser none --pass 256 --quad 1,1,1,0,0 \
  --pane 0.6 --hdr /tmp/q_$b.pfm --out /tmp/q_$b.ppm; done
```

Over the middle 8x8 pixels the old build read 1.961 times the
expected radiance; the new one 1.004 times.

Lessons: write the one-light, one-surface scene whose answer you can
compute (`tests/lights_test.py` has quad, furnace and Environment
cases); change one thing (here, one pane); a bias is not noise, so
more spp does not remove it.
