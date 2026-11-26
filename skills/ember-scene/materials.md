# Materials and Patterns

Source: `include/ember/types.h` (the comments there are the
authority), `model.h` (`add`).  All of it is used in `tour.cu`.

```cpp
int id = m.add(name, type, a, rough = 0.5f, pattern = P_NONE,
               b = v3(0), e = v3(0), p0 = 0, ior = 1.5f, flags = 0);
```

`a` base colour, `b` a Pattern's second colour or a tint,
`e` emission (radiance), `rough` perceptual roughness (GGX alpha =
rough squared), `p0` the Pattern's scale.  Colours are linear
reflectances 0..1.  Scalars not in `add` (`p1`, `p4`...) are set on
`m.mats[id]` afterwards.  A Scene animates a material in `frame()` by
editing `f.mats[...]` (a per-frame copy).

## Types

| Type | What it is | Fields used |
| --- | --- | --- |
| `M_DIFFUSE` | Lambertian; a non-zero `e` makes it glow without lighting others | a, e |
| `M_PLASTIC` | GGX dielectric coat (F0 0.04) over diffuse | a, rough |
| `M_METAL` | GGX conductor; `rough < 0.07` is a perfect mirror | a = reflectance at normal incidence, rough |
| `M_GLASS` | smooth solid: reflects or refracts by Fresnel | b tints what enters, ior; closed surface, outward winding |
| `M_THIN` | a pane: no thickness, no refraction; reflects (ior 1.5), otherwise passes straight through tinted by b; shadow rays pass it | b |
| `M_EMIT` | emits `e` and ends the path | e (`MF_NEE` when it is a light's face) |
| `M_TRANSLUCENT` | two-sided sheet: diffuse reflection of a, diffuse transmission of b; lit from either side | a, b |
| `M_ADDITIVE` | not a surface: a ray adds `e` (a Pattern shapes it) and goes on; never lights or blocks anything. Fire, glow | e |
| `M_VELVET` | diffuse with a sheen towards grazing angles | a |

Flags: `MF_NEE` for an `M_EMIT` that is the visible face of a light
(so a bounce reaching it is not counted twice); `MF_SEETHRU` makes
shadow rays pass the surface tinted by `b` (a lit window, thin
porcelain with a lamp inside).

Roughness 0.07 to 0.5 covers most of life: 0.1 polished, 0.3
brushed, 0.5 satin.  Plastic and metal at `rough` near 0 are sharp.
Closed glass (a lens, a bottle) needs `M_GLASS`; a bubble or window
pane is `M_THIN`.

## Patterns

Set with the `pattern` argument; each paints from the object-space
position, so it sticks to a moving part.  `p0` and the colours:

| Pattern | Look | Parameters |
| --- | --- | --- |
| `P_PLANKS` | floorboards along x, own tone and grain, dark gaps | p0 board width, p1 length (m); a..b by grain; roughness 0.22-0.47 |
| `P_STRIPES` | stripes across the face | p0 period; a and b |
| `P_DOTS` | dots on a 3D lattice | p0 cell; b dots on a |
| `P_BRICK` | running bond, 65 x 210 mm bricks, grey mortar | a tints the bricks; roughness 0.8; wall along x or z |
| `P_BARK` | vertical streaks of noise | a |
| `P_WOOD` | bands of fbm grain, fine along y | a..b |
| `P_CHECK` | checker on the dominant face | p0 square size; a, b |
| `P_IMAGE` | texture, bilinear, sRGB | p0 = `m.texture(file)`, **p4 brightness scale: set it (1) or it is black** |

`P_NONE` is plain. A Scene's own Patterns take ids from `P_SCENE` (32)
and are shaded in its `pattern` hook (`tour.cu`: `P_RINGS`,
`P_LATTICE`); the generic ones above are not needed there. A hook paints
`Surf`: `alb`, `rough`, `em`, `trans`, `n`, `type`, with the
object-space position `po`, the surface's uv `s.u`, `s.v` (see Image
textures) and, for a flat pattern, `faceUV(po, no, fu, fv)`. Helpers on
the device: `fbm(p, octaves)`, `vnoise(p)`, `hcell(i, j, k)`, `h01`,
`smooth`. A Pattern that is see-through (a lattice on `M_THIN`) needs a
`shadowTint` hook that agrees with it, so shadows match what the camera
sees.

## Image textures

`m.texture("a.png")` returns an index (at most 16); `.png`, `.jpg`
(8-bit sRGB) and binary `.ppm`.  `P_IMAGE` reads `uv` with v = 1 at
the top row.  A `quad` gives each of its two triangles the uvs
`(0,0) (1,0) (0,1)`, so a texture on it shows twice, sheared (checked
by rendering).  For a whole-image mapping use `param` with one cell:

```cpp
param(m.stat, Mid(), 1, 1, mat,
      [](float u, float v) { return v3(-1 + 2 * u, 0, 1 - 2 * v); });
```

(a 2 m square on the floor, the image upright seen from above with
the top towards -z), or a loaded OBJ with uvs.
