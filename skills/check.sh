#!/bin/bash
# Smoke test of the skills' code: builds skills/ember-scene/tour.cu (every part of the Scene interface), renders a
# still in each output format and with each Light group alone, and checks the results with ember-diagnose/imgstat.py.
# Then runs tests/fixes_test.py (the fixes to quad uvs, m.image, --depth, NaN warnings, huge frames).
# Fails on a build error, a missing file, NaN or Inf, an all-black image, or groups that do not add up to the full render.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p out
bin/ember-build skills/ember-scene/tour.cu -o out/tour > out/tour.build.log 2>&1 || { cat out/tour.build.log; exit 1; }
R="--still 12 --size 640x360 --spp 128 --denoiser none"
for f in png ppm exr pfm; do out/tour $R --out out/tour_s.$f 2> /dev/null; [ -s out/tour_s.$f ] || { echo "FAIL: no out/tour_s.$f"; exit 1; }; done
out/tour $R --out out/tour_full.png --hdr out/tour_full.pfm 2> /dev/null
python3 skills/ember-diagnose/imgstat.py stats out/tour_full.pfm | tee out/tour_stats.txt
grep -q "NaN/Inf pixels 0" out/tour_stats.txt || { echo "FAIL: NaN or Inf"; exit 1; }
sum=
for g in lamp sun softbox spot bead window emit; do out/tour $R --lights $g --out out/tour_g.png --hdr out/tour_$g.pfm 2> /dev/null; sum="$sum out/tour_$g.pfm"; done
python3 - out/tour_full.pfm $sum <<'PY'
import sys; sys.path.insert(0, "skills/ember-diagnose")
import imgstat
full = imgstat.read(sys.argv[1]); s = sum(imgstat.read(p) for p in sys.argv[2:])
ratio = s.mean() / full.mean()
print(f"light groups add up to {ratio:.4f} of the full render")
sys.exit(0 if full.mean() > 1e-3 and abs(ratio - 1) < 0.03 else "FAIL: black image, or the groups do not add up")
PY
# ember-zones: read, split, relight and compare on the tour's renders (the groups must add up, as above)
Z=skills/ember-zones/zones.py; G=""; W=""; for g in lamp sun softbox spot bead window emit; do G="$G $g=out/tour_$g.pfm"; W="$W $g=out/tour_$g.pfm:1"; done
python3 $Z read out/tour_full.png --hdr out/tour_full.pfm --patch centre=320,180 --map out/tour_zonemap.png > out/tour_zones.txt
python3 $Z split out/tour_full.pfm $G --key sun --patch centre=320,180 | tee -a out/tour_zones.txt | grep -q "add up to 1.0[0-2]\|add up to 0.9[7-9]" || { echo "FAIL: zones.py split"; exit 1; }
python3 $Z relight $W --out out/tour_relit.png > /dev/null
python3 $Z compare out/tour_full.png out/tour_relit.png --out out/tour_zonesheet.png > /dev/null
echo "ember-zones: ok"
python3 tests/fixes_test.py   # quad uvs, m.image, --depth, the NaN count, the huge-frame cliff (about a minute)
echo "skills: all passed"
