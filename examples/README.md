# Example scenes

Each `examples/*.cu` is a small Scene that shows one of Ember's
abilities.  Read the comments top to bottom: they are written to be
copied from.

- `mesh.cu`: the Scene interface end to end; the Modelling
  toolkit's lathe (`revolve`) and `tube`; mesh files out and in
  (`saveOBJ`, `loadOBJ`, `savePLY`, `loadPLY`); a sphere light and a
  spot light with Haze; a device `environment` hook.
- `cornell.cu`: the Cornell box, from its published dimensions: a
  quad light (`quadLight`), colour bleeding, soft shadows, a Scene
  that sets a default of Ember's own options (more bounces).
- `materials.cu`: one sphere per BSDF (diffuse, plastic, metal,
  mirror, glass, thin glass, translucent, velvet) and a sphere light,
  under an HDRI sky the Scene writes itself as an `.exr`
  (`m.envMap`, `ember::writeEXR`); `--lights env` shows the sky's
  lighting alone.
- `teapot.cu`: a glazed teapot on a checkered table under a sunny
  HDRI sky, and a 2 s turntable: spout and handle as tubes along a
  smooth curve, lid and knob from the lathe, a camera that orbits
  once.  Written by an agent from the skills alone, as their test.
- `teapot_mis.cu`: the same teapot in a studio, polished silver on a
  glossy black table under a softbox, a strip light (quad lights) and
  a small lamp (a sphere light with its face): what multiple
  importance sampling is for.  Render it with `--strategy light` and
  with the default `--strategy mis` at 64 spp and `--denoiser none`
  to see the highlights go from grain to clean; `--rough R` sets the
  metal.
- `ramen.cu`: a bowl of shoyu ramen on a split-bamboo makisu placemat over
  a walnut plank counter, lit by a procedural izakaya HDRI environment map
  (`m.envMap`) and soft food-photography lighting: custom device `pattern()`
  shaders for the artisanal stoneware donburi bowl, clear translucent broth
  (`M_THIN`) with aroma oil droplets and micro-ripples, wavy submerged ramen
  noodles, two halves of marinated ajitama eggs with jammy radial-gradient
  yolks, rolled braised chashu pork with spiral marbling, fluted pink-swirl
  narutomaki, crisp curved nori sheets, clustered scallions, and rosewood
  chopsticks on a celadon ceramic hashioki rest.
- `taxi.cu`: a classic New York City yellow taxi cab on a damp Manhattan
  avenue at twilight, illuminated by a procedural twilight HDRI sky dome
  (`m.envMap`, `writeEXR`): sculpted automotive body with real semicircular
  wheel arches, flared fender lips, flush checkerboard waistline and panel
  shut lines via a custom `pattern()` shader, watertight tumblehome
  greenhouse, backlit `"TAXI"` roof topper, recessed chrome eggcrate grille,
  quad headlights with reflectors, heavy push bumpers with procedural
  `"7Y24"` NY license plates (`writePNG`), outward-facing chrome "dog dish"
  hubcaps and beauty trim rings on steered radial tires, interior with
  steering wheel and glowing red taximeter, and a two-sided Manhattan
  brick brownstone streetscape with striped storefront awnings, cast-iron
  street lamps, and fire hydrant.
- `highball.cu`: a sunlit heavy-base highball glass full of chilled water
  and partially melted floating ice cubes, with a hollow red-and-white
  spiral-striped paper straw, a 12-ribbed translucent tropical paper
  cocktail umbrella (`M_TRANSLUCENT`), condensation droplets, and trapped
  micro-bubbles on a travertine patio table; uses optically accurate nested
  dielectric interfaces (`M_GLASS`) under a bright summer HDRI sky dome to
  bend the submerged straw and cast physically-traced refractive caustics
  onto the sunlit tabletop.
- `robot.cu`: an articulated humanoid robot and a complete walk cycle.
  Every part (pelvis, spine, chest, neck, head, arms, hands, three
  phalanges per finger and thumb, legs, feet, toes: 49 instances) is a
  prototype placed by forward kinematics from a `Pose` of joint angles.
  The walk is driven by the feet: each is planted, rolls heel to flat to
  ball with the toes kept on the ground, then swings to the next plant,
  and two-bone inverse kinematics finds the hips and knees, so the feet
  do not slide.  The pelvis bobs, sways, turns and drops like a real
  gait; the arms swing against the legs.  `--pose stand|tpose|wave`
  shows other poses, and `--gait` measures one stride (foot slip,
  lowest sole point, swing clearance, joint ranges).  The camera
  tracks the robot over two 1 m strides, so the 48 frames loop.

## Build and render

    bin/ember-build examples/mesh.cu -o out/mesh
    out/mesh --still 0 --size 1280x720 --spp 128 --denoiser oidn \
             --out out/mesh.png
    bin/ember-build examples/cornell.cu -o out/cornell
    out/cornell --still 0 --size 800x800 --spp 256 --denoiser oidn \
                --out out/cornell.png

`--out` picks the format from the extension: `.png` for a display
image, `.exr` for linear half-float radiance (what a compositor
wants), `.ppm` and `.pfm` as before.  `--help` lists everything.

## The smoke test

    examples/check.sh

builds every `examples/*.cu`, renders frame 0 at 640x360 and 64 spp
to `out/<name>.png` and `out/<name>.exr`, and fails on a missing
file, a NaN or Inf, or an all-black image.  It needs python3 with
numpy, Pillow and OpenCV.  `ARCH=sm_80 examples/check.sh` builds for
another GPU.  Run it after any change to Ember; add a scene here
when you add an ability, so it is tested too.

The I/O parts have their own test, `tests/io_test.cu`:

    bin/ember-build tests/io_test.cu -o out/io_test && out/io_test

The lights have theirs, `tests/lights_test.py` (a few minutes on a
GPU; python3 with numpy): the quad light against the analytic form
factor, an Environment furnace, the map's orientation, its
importance sampling against uniform sampling, a sphere light's face
and a spot's against light sampling, and multiple importance
sampling against light sampling and the BSDF alone.  It builds
`tests/quad_test.cu`, `tests/env_test.cu` and `tests/mis_test.cu`,
renders with `--denoiser none` at high spp, and reads `--hdr` back:

    python3 tests/lights_test.py

## Files and meshes in a Scene

- Meshes: `#include <ember/mesh_io.h>`; `loadOBJ(m.stat, path, mat,
  X)` appends the file to a Mesh with one material, moved by the
  optional transform `X`.  A file without normals gets smooth ones,
  keeping edges sharper than `CREASE_DEG` hard.
- Image textures: `m.texture("wood.png")` (`.png`, `.jpg` or binary
  `.ppm`), then a material with the `P_IMAGE` Pattern and `p0` set to
  the returned index (see `types.h`).  Texels are sRGB, row 0 at the
  top, `v = 1` at the top of the image, as in OBJ.

## Lights and the Environment in a Scene

- Quad light: declare it with `m.light({"group"})` in `build()`, set
  it each frame with `f.lights[i] = ember::quadLight(centre, edge1,
  edge2, radiance, twoSided)`.  It faces the way `cross(edge1,
  edge2)` points.  It is an emitter, not a surface: no shadow, and
  nothing to hide behind.
- Environment map: `m.envMap("sky.exr", scale, rotationY)` in
  `build()`; see the comment on the Environment in
  `include/ember/run.h` for the orientation.  With an `environment`
  hook, add `envRadiance(r.d)` in it only when `countEmit` is true.
  `--lights env` shows the map alone.
