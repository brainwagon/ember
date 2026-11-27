# Ember

A general path tracer for NVIDIA GPUs: a Scene is written in C++
against Ember and built into its own program that renders stills
and animated frame ranges.

## Language

**Ember**:
This framework: the path tracer, its Modelling toolkit, its command
line and the skills that teach an agent to use it.
_Avoid_: the renderer, the engine

**Scene**:
One piece of work described against Ember: its geometry, materials,
lights, camera and motion over time.
_Avoid_: world, level

**Scene parameters**:
The handful of per-frame values a Scene defines for itself and its
own shading code reads, such as how hard it is snowing.

**Environment**:
What a ray that leaves the Scene's geometry sees.
_Avoid_: sky, background

**Environment map**:
An image of radiance all around (an equirectangular HDRI) that a Scene
can use as its Environment; it is also a light.

**Pattern**:
A procedural texture that varies a material across a surface.
Generic Patterns belong to Ember; a Scene may add its own.

**Light group**:
A named set of a Scene's lights (or glowing materials) that can be
switched on alone to see what they contribute.

**Haze**:
A thin scattering medium inside a spot light's cone that makes its
beam visible.
_Avoid_: fog, volumetrics

**Light sampling**:
Lighting a surface by aiming a shadow ray at a chosen light, rather
than waiting for a scattered ray to hit one.  Ember combines the two
for glossy surfaces by multiple importance sampling (MIS).
_Avoid_: NEE (in prose), direct lighting

**Modelling toolkit**:
Ember's shapes for building geometry from code: parametric surfaces,
rounded boxes and rings, lathes, tubes along curves and extrusions.

**Example scene**:
A small Scene that ships with Ember to show and test one of its
abilities.
