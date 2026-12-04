# Ember

A path tracer for NVIDIA GPUs (CUDA, no OptiX) and multi-core CPUs, written as a header
library.  A Scene is C++: geometry from the Modelling toolkit,
materials, named lights, a camera and motion over time.  Each Scene
builds into its own program, which renders stills and frame ranges
from a standard command line.

Extracted from the renderer of a 60-second film (*Christmas Eve*,
a toy train round a lit tree); see `docs/adr/0001`.

- Unidirectional path tracing; two-level BVH (binned SAH, collapsed
  to 4-wide) with per-instance motion blur.
- Many-light sampling: resampled importance sampling over candidates
  drawn by power and from a grid of nearby lights.  Sphere, spot,
  distant and rectangular (quad) lights.
- HDRI Environment: an equirectangular `.exr` or `.hdr`, sampled by
  luminance and by the BSDF; rays that miss see it.
- Thin lens with hexagonal bokeh; Haze in spot light cones.
- GGX plastic and metal, glass, thin glass, translucent sheets,
  velvet, emitters; procedural and image Patterns.
- Files: OBJ and PLY meshes in and out, .png and .jpg textures
  (`m.image`),
  .png, .exr (half float) and .pfm output; .exr and .hdr
  Environment maps (`examples/`).
- Denoising (edge-aware a-trous, or Intel Open Image Denoise), bloom,
  ACES tone curve.

## Build and run

    bin/ember-build myscene.cu -o myscene     # CUDA (--arch sm_89) or CPU (auto-detected or --cpu)
    ./myscene --help
    ./myscene --still 0 --spp 64 --out still.ppm

OIDN is linked when found at `$OIDN_DIR` (default
`~/oidn-2.3.3.x86_64.linux`).

The examples have a Makefile:

    make -j render            # build examples/*.cu, render out/NAME.png
    make teapot               # one example
    make check                # the smoke test, examples/check.sh
    make CPU=1 SPP=16 render  # CPU build, into out/cpu/

`make help` lists the options (`ARCH`, `SIZE`, `SPP`,
`RENDER_FLAGS`).

The Scene interface: `include/ember/run.h` (host side) and
`include/ember/kernel.cuh` (device hooks).  Terms: `GLOSSARY.md`.

## Skills for Claude Code

`skills/` teaches an agent to use Ember: `ember-scene` (write a
Scene), `ember-render` (build, render, view, disk), `ember-diagnose`
(a render that looks wrong) and `ember-zones` (lighting and exposure
judged with the Zone System).  Install them with

    skills/install.sh

which symlinks each `skills/ember-*` into `~/.claude/skills/` and is
safe to run again.  `skills/check.sh` builds the skills' test Scene
(`skills/ember-scene/tour.cu`, which uses every part of the Scene
interface) and renders it.
