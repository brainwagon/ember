---
name: ember-render
description: Build and render an Ember Scene (the CUDA path tracer at /home/markv/ember) into stills, frame ranges, EXR sequences or an mp4. Use to render, path trace or preview a scene, pick samples per pixel (spp) or a denoiser, estimate render time, look around with --cam, make a contact sheet, pipe frames to ffmpeg, view a result on this WSL2 machine, or check disk space for frames. Covers the command line and measured speeds.
---

# Rendering with Ember

A Scene builds into its own program; that program is the renderer.
To write the Scene, read `ember-scene`.  If a render looks wrong
(noise that will not clear, bright lines, black pixels, slow
frames), read `ember-diagnose`.

## Build

```bash
/home/markv/ember/bin/ember-build myscene.cu -o myscene   # ~12 s
```

It prints `building with OIDN from ...` when Intel Open Image Denoise
is linked (`$OIDN_DIR`, default `~/oidn-2.3.3.x86_64.linux`); without
it `--denoiser oidn` stops with an error.  `--arch sm_89` is the
default (the RTX 4060).  `ptxas` lines show registers and spills of
the render kernel (64 registers) and its spills: every Scene spills
a little (stores/loads in bytes: 1278/1660 for `tour.cu`, 1242/1584
for the Examples, 978/1040 for the film).

## Command line

`./myscene --help` is the list (Ember's options, then the Scene's
own, then the debug views); read it.  What it does not say:

- Defaults: 1920x1080, 64 spp, `--denoiser atrous`, frames `0` to
  `duration * fps - 1`.  `--still N` is one frame; `--frames A-B`
  with `--step K` takes every Kth; `--time T` shows time T whatever
  the frame number.
- `--out` picks the format by extension: `.png` (8-bit display
  image: bloom, ACES, grain), `.ppm` (the same, and what any other
  extension gets), `.exr` (linear half float, radiance x exposure,
  before bloom and tone curve), `.pfm` (the same in 32-bit).  With
  several frames the name needs one `%04d` (the frame number).
  Without `--out`: `still.ppm` or `frame%04d.ppm`.
- `--hdr PATH` also writes the linear image (`.png` gives a 0..1
  sRGB preview to look at); `--nrm PATH` the first-hit normals.
- `--cam px,py,pz,tx,ty,tz[,fov[,aperture]]` replaces the Scene's
  camera for every frame (fov in degrees, default 50; aperture the
  lens radius in metres, default 0; focus is the distance to the
  target).
- `--anim` is a motion check, not a render: camera-headlight
  shading of first hits (no shadows, bounces, depth of field, motion
  blur, haze, bloom or grain), no denoiser, 2 spp unless `--spp` is
  given.  A 640x360 frame of the tour takes about 0.01 s, so a whole
  animation previews in seconds; check timing and the camera path
  with it before a path-traced contact sheet.
- `--depth N` is how many diffuse or glossy vertices a path may have
  (default 2: direct light plus one bounce; 1 is direct light only; a
  closed room wants 4 to 6).  A Scene may set another default
  (`cornell.cu` sets 6).
- `--seed N` changes the noise; a frame is otherwise identical bit for
  bit on every run (its seed is the frame number).
- A bad option, a missing `%04d` for several frames or too many
  instances stops the run with a message and a non-zero exit.
  Run one GPU render at a time.
- Warnings on stderr, the run goes on: `frame N: K NaN samples
  zeroed` (the Scene produced NaN radiance, see `ember-diagnose`),
  and `warning: a WxH frame needs about X GB of video memory ...`.
- Frame size is limited by video memory: the buffers take 152 bytes
  a pixel (184 with OIDN), so the RTX 4060's 7.4 GB free holds about
  50 megapixels (9000x5000 renders in 0.57 s at 4 spp).  Past that
  Ember warns first, and the frame may take 47 s instead of 1 s
  (measured at 10000x5625; whether it does varies from run to run).
  Render at most about 45 megapixels, or smaller, and scale up.

## Samples and denoiser: what they cost

Measured on this RTX 4060, seconds per frame at 1920x1080 including
post (`--denoiser none`):

| Scene | 16 spp | 64 spp | 256 spp |
| --- | --- | --- | --- |
| `cornell` (closed box, 6 bounces) | 0.17 | 0.59 | 2.37 |
| `mesh` | 0.06 | 0.24 | 0.98 |
| `materials` | 0.05 | 0.18 | 0.71 |

- Time is linear in spp and in pixels (`tour.cu`, 64 spp: 0.04 s at
  640x360, 0.16 at 1280x720, 0.36 at 1080p, 1.41 at 4K).
  `--pass` (spp per kernel launch) changes nothing (2.34 to 2.45 s).
- OIDN adds 0.03 to 0.04 s a frame at 1080p; a-trous adds nothing
  measurable.  A new process costs a BVH build (1.5 s for the
  film); a film segment spends about 2.4 s starting and finishing.
- The film (1.2 M triangles, 515 lights, motion blur, OIDN, 48 spp):
  1.3 s (dark opening) to 7.9 s (tree close-ups) a frame; measured
  today at 48 spp: frame 0 1.29 s, frame 600 3.63 s, frame 1249
  3.33 s.  All 1800 frames: 2 h 26 min.
- At 16 spp OIDN gives a clean picture where a-trous leaves specks
  in shadows; from 64 spp the two are close.  At 8 spp OIDN still
  blotches flat floors: judge from 16 spp up.  Use `--denoiser none`
  to compare renders or hunt fireflies.
- Choose by purpose: preview `--size 640x360 --spp 16 --denoiser
  oidn`; a look at detail `1280x720 --spp 64`; a final still
  `1920x1080 --spp 256 --denoiser oidn`; film frames 48 spp with
  OIDN.  A frame range costs frames x seconds: 1800 frames at 3.6 s
  is 1 h 48 min; time two or three frames first (`--frames 600-602`)
  before launching hours.

## Look before you commit

Render the same still from several `--cam` views, tiled into one
image (tested):

```bash
i=0; for cam in "0,1.5,5,0,0.3,0,50" "4,1.2,3,0,0.3,0,50" \
                "-4,1.2,3,0,0.3,0,50" "0,3,2,0,0,0,60"; do
  i=$((i+1)); ./myscene --still 0 --size 640x360 --spp 16 \
    --denoiser oidn --cam $cam --out look/v$i.png
done
ffmpeg -y -pattern_type glob -framerate 1 -i 'look/v*.png' \
  -vf "tile=2x2" -frames:v 1 look/sheet.png
```

A contact sheet of an animation is the same with
`--frames 0-23 --step 3 --out look/c%04d.png` and
`-vf "scale=480:-1,tile=4x2:padding=4"` (the frame numbers are not
consecutive, so keep the glob).  Check the camera path, then the
frames that matter at full quality.

## Frames and video

```bash
./myscene --size 1280x720 --spp 32 --denoiser oidn \
  --pipe "ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgb24 \
          -s 1280x720 -r 24 -i - -c:v libx264 -preset medium \
          -crf 18 -pix_fmt yuv420p out.mp4"
```

`--pipe` sends raw 8-bit display frames to the command (it must be
told the size and rate; `yuv420p` needs even sizes).  `--hdr
out%04d.exr` still works beside it.  The film renders 30 segments of
60 frames, each its own process piping to its own mp4 (`crf 12`,
`yuv444p`, finished segments skipped), and concatenates them:
`/home/markv/christmas-songs/99-interlude/src/render_all.sh`.  A
sequence of PNGs becomes video with `ffmpeg -framerate 24 -i
f%04d.png -c:v libx264 -crf 18 -pix_fmt yuv420p out.mp4`.

## Disk

The limit is the Windows drive: `df -h /mnt/c` (31 GB free, 97% full,
on 2026-11-26), not `df -h /`; the `disk-space` skill says why.
Sizes at 1080p: PNG 3.5 MB (film frame 3.7), PPM 6.2, EXR 5.9 (film
frame 7.9), PFM 24.9.  1800 EXR frames are about 14 GB; 1800 PFMs
would not fit.  Segment mp4s of the film total 386 MB.  Writing an
EXR adds about 0.3 s a frame.  Render EXR sequences to a directory
you will clear, delete them as soon as they are composited or
archived, and check `df` before a long run.

To archive frames in the disk farm, use the `dfc` skill: name them
canonically first (`--out out/x1_12a.beauty.%04d.exr` gives
`x1_12a.beauty.0042.exr`).

## Looking at a result

- Read the `.png` with the Read tool: it shows the picture (1280
  wide or less is plenty).  For an `.exr` or `.pfm`, render the same
  frame again with `--hdr x.png`.
- To open it in Windows: `explorer.exe "$(wslpath -w FILE)"`
  (explorer exits 1 even when it opens the file).
- Numbers about an image (brightest pixels, NaNs, noise between
  seeds): `/home/markv/ember/skills/ember-diagnose/imgstat.py`.

Done when the frames you meant to render exist at the size and format
you meant, a spot check of the first, middle and last looks right, and
disk space is as expected afterwards.
