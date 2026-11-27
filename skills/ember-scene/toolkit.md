# The Modelling toolkit

Source: `include/ember/geom.h` (shapes, transforms) and `mesh_io.h`
(files).  Every shape appends triangles to a `Mesh m` (`m.stat`
for the world, `proto.m` for a moving part) with material index
`mat`, under a transform `X`.  Each is used in `tour.cu`.

## Transforms (`M34`, a 3x4 affine matrix)

| Call | Meaning |
| --- | --- |
| `Mid()` | identity |
| `Mt(v3 t)` | translate |
| `Ms(float s)`, `Ms3(v3 s)` | scale, uniform or per axis |
| `Mrx(a)`, `Mry(a)`, `Mrz(a)` | rotate about an axis, radians |
| `A * B` | compose: applies B first, then A |
| `minv(M)` | inverse |
| `Mframe(o, fwd, up)` | local x to `fwd`, y to `up`, origin `o` |
| `xfP(M, p)`, `xfV(M, v)` | transform a point, a direction |

Vectors: `v3(x, y, z)`, `v3(s)`, `+ - *`, `dot`, `cross`, `len`,
`norm`, `lerp`, `clampf`, `smooth(a, b, x)`, `fract`, `h01(uint)`
(hash to 0..1).  `Rng g(seed); g.u(), g.r(a, b), g.i(n)`.  Angles are
radians.  `PI` is defined by the kernel header.

## Flat things

```cpp
tri(m, a, b, c, mat);              // one triangle, flat normal
quad(m, a, b, c, d, mat);          // two triangles a-b-c, a-c-d; uvs a (0,0) b (1,0) c (1,1) d (0,1)
box(m, X, centre, halfExtents, mat);          // flat normals
```

## Smooth and rounded things

```cpp
rbox(m, X, c, h, e, mat, nu=32, nv=16);   // superquadric: e 0.1..0.3
                                          // boxy, 1 an ellipsoid
roundBox(m, X, c, h, r, mat, na=4);       // box, every edge rounded
                                          // to radius r (na steps)
ringSweep(m, X, c, a, b, rc, w, hh, r, mat, na=4);
    // a ring of rounded-rectangle section (w across, hh up, corner r)
    // round a rounded rectangle of core half extents a, b; path
    // radius rc > w
```

## Turned and swept things

```cpp
revolve(m, X, nu, rs, ys, mat);   // lathe about local y: profile
                                  // points (rs[i], ys[i]), piecewise
                                  // linear; corners over CREASE_DEG
                                  // (50) stay hard
cyl(m, X, r, y0, y1, mat, nu=24, caps=true);
tube(m, pts, rad, sides, mat, caps=false);   // along a polyline,
                                  // radius per point; no transform
extrude(m, X, xy, d, mat, frontScale=1, frontZ=0);
    // xy = {x0, y0, x1, y1, ...}: a 2D polygon prism, z from -d to d
```

A lathe profile runs along the outside from bottom to top; for a
hollow vessel carry on over the rim and down the inside
(`examples/mesh.cu`'s vase).  A profile that starts and ends on the
axis (`r = 0`) closes the solid; that is how a lid and its knob are
made (`examples/teapot.cu`).  For a spout or handle, sample a smooth
curve through a few control points (`curve()` in `teapot.cu`, a
Catmull-Rom spline) and pass it to `tube`; push its ends a little
into the body so no gap shows.

## Any surface

```cpp
param(m, X, nu, nv, mat, P, flip=false, uscale=1, vscale=1,
      creaseV=false);
    // P(u, v) -> V3 for u, v in [0, 1] (a std::function).  Normals
    // come from finite differences and are smooth across the grid;
    // creaseV keeps a separate normal on each side of a grid line
    // along v where the surface turns by more than CREASE_DEG.
    // flip reverses facing; uscale and vscale scale the uv.
```

Put grid lines exactly on the corners of a flat-faced profile (one
segment per side), or the corners are rounded by the grid.

## Copying, files, helpers

```cpp
append(dst, src, X);               // copy a Mesh under a transform
ember::loadOBJ(m, path, mat, X=Mid());   // also loadPLY; add
ember::saveOBJ(m, path);                 // ember/mesh_io.h; savePLY
ember::fillNormals(m, first=0);    // smooth normals where n is zero
ember::writePNG / writeEXR(path, data, w, h);   // image_io.h
facesIn(P, u, v, outward);         // does P's du x dv point against
                                   // `outward`? (then flip it)
```

Loaders give the whole file one material; a corner without a normal
gets a smooth one that keeps hard edges.  A mesh is built about its
own origin and placed when appended or loaded.

## Choosing

| Want | Use |
| --- | --- |
| floor, wall, panel | `quad`; `box` if it needs thickness |
| furniture, blocks | `box`, `roundBox` |
| pots, bottles, columns, wheels | `revolve`, `cyl` |
| wire, pipe, rope, branches | `tube` |
| signs, gears, stars | `extrude` |
| organic, a wave, a torus | `param` (with `creaseV` if it has edges) |
| balls | `m.sph` (exact), not a mesh |
| something from another program | `loadOBJ` / `loadPLY` |
