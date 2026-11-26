# Example scenes

Each `examples/*.cu` is a small Scene that shows one of Ember's
abilities.  Read the comments top to bottom: they are written to be
copied from.

- `mesh.cu`: the Scene interface end to end; the Modelling
  toolkit's lathe (`revolve`) and `tube`; mesh files out and in
  (`saveOBJ`, `loadOBJ`, `savePLY`, `loadPLY`); a sphere light and a
  spot light with Haze; a device `environment` hook.

## Build and render

    bin/ember-build examples/mesh.cu -o out/mesh
    out/mesh --still 0 --size 1280x720 --spp 128 --denoiser oidn \
             --out out/mesh.png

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

## Files and meshes in a Scene

- Meshes: `#include <ember/mesh_io.h>`; `loadOBJ(m.stat, path, mat,
  X)` appends the file to a Mesh with one material, moved by the
  optional transform `X`.  A file without normals gets smooth ones,
  keeping edges sharper than `CREASE_DEG` hard.
- Image textures: `m.texture("wood.png")` (`.png`, `.jpg` or binary
  `.ppm`), then a material with the `P_IMAGE` Pattern and `p0` set to
  the returned index (see `types.h`).  Texels are sRGB, row 0 at the
  top, `v = 1` at the top of the image, as in OBJ.
