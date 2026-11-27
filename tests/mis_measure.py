#!/usr/bin/env python3
"""Measure the noise of Ember's ways of lighting a diffuse or glossy vertex (issue #1, multiple importance sampling):
light sampling (--strategy light), BSDF sampling alone (--strategy bsdf: the scattered ray counts every emitter it
hits) and the two weighed by MIS (--strategy mis, the default: at metal and plastic, for quads, sphere lights with a
face and the Environment map).  Builds
tests/mis_test.cu (a floor under one light; see there) and, for each case, renders the three and prints:

  x/light the render's mean over the lit pixels / light sampling's, with its standard error: the strategies must agree
  ns      render time per sample per pixel, from the slope between two spp counts (start-up and post cancel)
  relMSE  relative mean squared error at equal time, mean over the lit pixels of var / mean^2, with var the variance of
          one sample scaled by its cost; reported relative to light sampling (light = 1; below 1 is better)
  best    the same with each pixel taking the better of light and bsdf: a rough guide to what MIS could gain.  MIS
          weighs every sample, not every pixel, so it can do better than this

Bias and variance come from 8 renders of each case with different --seed at 512 spp: each render's mean has caught
the rare hits (a small light found by the BSDF), which a variance taken over single samples underestimates; the
per-pixel variance is pooled over a 5x5 window.  The bias's error is the spread of the 8 renders.  Every render is
--depth 1 (direct light only: no clamp of indirect light; and the vertex is the path's last, where MIS costs a ray;
--depth 2, the default render's, makes it the first: the floor cannot light itself, so nothing else changes),
--denoiser none and --despeckle off (no firefly clamp: the raw noise).
Run from anywhere: python3 tests/mis_measure.py [--arch sm_89] [--quick] [--only quad|sphere|spot|env] [--depth N].
A GPU, about fifteen minutes for all.
"""
import os, re, subprocess, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
ARCH = sys.argv[sys.argv.index("--arch") + 1] if "--arch" in sys.argv else None
QUICK = "--quick" in sys.argv
os.makedirs(os.path.join(ROOT, "out/mis"), exist_ok=True); os.chdir(ROOT)
SIZE, SPP, K = "128x128", 512, 8        # the noise: K independent renders (seeds) of SPP samples per pixel
TSIZE = "384x384"                        # the timing: big enough to fill the GPU
DEPTH = sys.argv[sys.argv.index("--depth") + 1] if "--depth" in sys.argv else "1"   # 1: every vertex is a path's last
BASE = ["--depth", DEPTH, "--denoiser", "none", "--despeckle", "off", "--still", "0", "--pass", "16"]

def read_pfm(path):
    with open(path, "rb") as f:
        f.readline(); w, h = map(int, f.readline().split()); f.readline()
        return np.frombuffer(f.read(), dtype="<f4").reshape(h, w, 3)[::-1].astype(np.float64)

def run(args):
    r = subprocess.run(["out/mis_test"] + BASE + args, capture_output=True, text=True)
    if r.returncode: print(r.stderr); sys.exit("mis_test failed")
    return r.stderr

def renders(case, strat):   # K x H x W luminance
    out = []
    for k in range(K):
        run(case + ["--size", SIZE, "--strategy", strat, "--spp", str(SPP), "--seed", str(k), "--hdr", "out/mis/r.pfm", "--out", "out/mis/r.ppm"])
        out.append(read_pfm("out/mis/r.pfm") @ np.array([0.2126, 0.7152, 0.0722]))
    return np.stack(out)

def secs(case, strat, spp):
    return float(re.search(r"frame 0 t=\S+ ([\d.]+)s", run(case + ["--size", TSIZE, "--strategy", strat, "--spp", str(spp), "--out", "out/mis/t.ppm"])).group(1))

def cost(case, strat):   # seconds per sample per pixel: the slope between two spp counts (best of three each)
    lo, hi = 64, 512; npx = np.prod([int(v) for v in TSIZE.split("x")])
    return (min(secs(case, strat, hi) for _ in range(3)) - min(secs(case, strat, lo) for _ in range(3))) / (hi - lo) / npx

def box(a, r=2):   # mean over a (2r+1)^2 window: pools the noise estimate of neighbouring pixels
    p = np.pad(a, r, mode="edge"); c = p.cumsum(0).cumsum(1); c = np.pad(c, ((1, 0), (1, 0)))
    n = 2 * r + 1
    return (c[n:, n:] - c[:-n, n:] - c[n:, :-n] + c[:-n, :-n]) / (n * n)

STRATS = ("light", "mis", "bsdf")
def measure(name, case):
    st = {}
    for s in STRATS:
        f = renders(case, s)
        st[s] = dict(f=f, mean=f.mean(0), var=box(f.var(0, ddof=1)) * SPP, t=cost(case, s))   # var: of one sample
    ref = st["light"]["mean"]
    lit = ref > 0.02 * np.percentile(ref, 99.5)
    tot = {s: st[s]["f"][:, lit].sum(1) for s in st}   # the lit pixels' sum, per render
    def bias(s):
        b = tot[s].mean() / tot["light"].mean()
        return b, b * np.hypot(tot[s].std(ddof=1) / tot[s].mean(), tot["light"].std(ddof=1) / tot["light"].mean()) / np.sqrt(K)
    r2 = box(ref)[lit] ** 2
    eff = {s: st[s]["var"][lit] * st[s]["t"] / r2 for s in st}   # relative MSE per pixel at equal (unit) time
    L = eff["light"].mean()
    best = np.minimum(eff["light"], eff["bsdf"]).mean() / L
    (bm, bms), (bb, bbs) = bias("mis"), bias("bsdf")
    print(f"{name:32s} {bm:6.3f} ±{bms:5.3f} {bb:6.3f} ±{bbs:5.3f}  {st['light']['t'] * 1e9:4.1f} {st['mis']['t'] * 1e9:4.1f} {st['bsdf']['t'] * 1e9:4.1f}"
          f"   {eff['mis'].mean() / L:7.3g} {eff['bsdf'].mean() / L:9.3g} {best:6.3f}")
    sys.stdout.flush()

r = subprocess.run([os.path.join(ROOT, "bin/ember-build"), "tests/mis_test.cu", "-o", "out/mis_test"] + (["--arch", ARCH] if ARCH else []), capture_output=True, text=True)
if r.returncode: print(r.stdout, r.stderr); sys.exit("build of mis_test failed")

FLOORS = [("metal 0.1", ["--mat", "metal", "--rough", "0.1"]), ("metal 0.2", ["--mat", "metal", "--rough", "0.2"]),
          ("metal 0.4", ["--mat", "metal", "--rough", "0.4"]), ("plastic 0.2", ["--mat", "plastic", "--rough", "0.2"]),
          ("diffuse", ["--mat", "diffuse"])]
LIGHTS = [("quad 1 m", ["--light", "quad", "--qsize", "1"]), ("quad 0.2 m", ["--light", "quad", "--qsize", "0.2"]),
          ("sphere r 0.15", ["--light", "sphere", "--srad", "0.15"]), ("sphere r 0.03", ["--light", "sphere", "--srad", "0.03"]),
          ("spot r 0.15, 20/10 deg", ["--light", "sphere", "--srad", "0.15", "--spot", "20,10"]),
          ("env, sun 2 deg", ["--light", "env", "--sunr", "2"]), ("env, sun 0.5 deg", ["--light", "env", "--sunr", "0.5"])]
if QUICK: FLOORS, LIGHTS = FLOORS[1:2] + FLOORS[4:], LIGHTS[::2]
if "--only" in sys.argv: LIGHTS = [l for l in LIGHTS if l[0].startswith(sys.argv[sys.argv.index("--only") + 1])]
print(f"noise: {SIZE}, {K} seeds x {SPP} spp per strategy; time: {TSIZE}, ns per sample per pixel; relMSE and best relative to light sampling")
print(f"{'case':32s} {'mis/light':14s} {'bsdf/light':14s} {'ns light mis bsdf':18s} {'relMSE mis':10s} {'bsdf':9s} {'best':6s}")
for ln, la in LIGHTS:
    for fn, fa in FLOORS:
        measure(f"{ln}, {fn}", la + fa)
