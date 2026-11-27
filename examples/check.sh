#!/bin/bash
# Smoke test: build every examples/*.cu, render a still (640x360, 64 spp) to out/<name>.png and out/<name>.exr, and
# fail on a missing or empty file, a NaN or Inf, or an all-black image.  Run from anywhere; needs python3 with numpy,
# Pillow and OpenCV (cv2) to read the files back.  ARCH=sm_XX picks the GPU architecture (default: ember-build's).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p out
fail=0
for src in examples/*.cu; do
  name=$(basename "$src" .cu)
  echo "== $name"
  rm -f "out/$name.png" "out/$name.exr"
  bin/ember-build "$src" -o "out/$name" ${ARCH:+--arch "$ARCH"} > "out/$name.build.log" 2>&1 || { cat "out/$name.build.log"; echo "FAIL $name: build"; fail=1; continue; }
  "./out/$name" --still 0 --size 640x360 --spp 64 --out "out/$name.png" --hdr "out/$name.exr" 2> "out/$name.log" || { tail -5 "out/$name.log"; echo "FAIL $name: render"; fail=1; continue; }
  OPENCV_IO_ENABLE_OPENEXR=1 python3 - "$name" <<'PY' || { echo "FAIL $name: check"; fail=1; continue; }
import sys, os
sys.path.insert(0, "skills/ember-diagnose")
import imgstat
import numpy as np
from PIL import Image
n = sys.argv[1]
for ext in ("png", "exr"):
    p = f"out/{n}.{ext}"
    if not os.path.exists(p) or os.path.getsize(p) == 0:
        sys.exit(f"missing or empty {p}")
png = np.asarray(Image.open(f"out/{n}.png").convert("RGB"), dtype=np.float32)
exr = imgstat.read(f"out/{n}.exr")
if exr is None:
    sys.exit(f"cannot read out/{n}.exr")
if png.shape[:2] != (360, 640) or exr.shape[:2] != (360, 640):
    sys.exit(f"size {png.shape} {exr.shape}, expected 360x640")
if not np.isfinite(exr).all():
    sys.exit(f"NaN or Inf in out/{n}.exr: {np.sum(~np.isfinite(exr))} values")
if png.max() == 0 or exr.max() <= 0:
    sys.exit("image is all black")
if png.mean() < 2 or exr.mean() < 1e-4:
    sys.exit(f"image is nearly black (png mean {png.mean():.2f}, exr mean {exr.mean():.5f})")
print(f"ok: png mean {png.mean():.1f}/255, exr mean {exr.mean():.4f} max {exr.max():.2f}, finite")
PY
done
[ $fail = 0 ] && echo "examples: all passed" || { echo "examples: FAILED"; exit 1; }
