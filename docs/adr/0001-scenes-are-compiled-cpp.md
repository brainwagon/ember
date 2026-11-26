# Scenes are C++ compiled into the kernel

A Scene is C++ written against Ember and built into its own binary;
Ember's kernel is a template over the Scene's device hooks (its
Environment and Patterns) and a block of Scene parameters.  There is
no scene file format.  We chose this because the scenes Ember was
extracted from are procedural and animated (a million needle
triangles, a train placed on its track by arc length, a sky that is a
function), which a data format cannot express, and because a Scene's
own shading code then runs as fast as Ember's.  The cost is one nvcc
compile per Scene, under a minute.

## Considered options

- **A Python front end** over a compiled core: no recompiles, but the
  Modelling toolkit would have to be ported and a Scene's own device
  code would need NVRTC.
- **A data format** (JSON plus imported meshes): easiest to write,
  but it cannot describe procedural geometry or motion.
