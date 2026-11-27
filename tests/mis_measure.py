#!/usr/bin/env python3
"""Measure the noise of Ember's two ways of lighting a diffuse or glossy vertex (issue #1, multiple importance
sampling): light sampling (--strategy light, what Ember does) and BSDF sampling alone (--strategy bsdf: the scattered
ray counts every emitter it hits).  Builds tests/mis_test.cu (a floor under one light; see there) and, for each case,
renders both strategies and prints:

  bias   the bsdf render's mean over the lit pixels / the light render's, with its standard error: the two strategies
         must agree (MIS weighs one against the other, so a mismatch would show as wrong energy)
  ns     render time per sample per pixel, from the slope between two spp counts (start-up and post cancel)
  relMSE relative mean squared error at equal time, mean over the lit pixels of var / mean^2, with var the variance of
         one sample scaled by its cost; reported relative to light sampling (light = 1; below 1 the bsdf is better)
  best   the same with each pixel taking the better of the two: a rough guide to what MIS could gain.  MIS weighs every
         sample, not every pixel, so it can do better than this where both strategies are noisy in the same pixel

Bias and variance come from 8 renders of each case with different --seed at 512 spp: each render's mean has caught
the rare hits (a small light found by the BSDF), which a variance taken over single samples underestimates; the
per-pixel variance is pooled over a 5x5 window.  The bias's error is the spread of the 8 renders.  Every render is
--depth 1 (direct light only: no clamp of indirect light), --denoiser none and --despeckle off (no firefly clamp: the
raw noise).  Run from anywhere: python3 tests/mis_measure.py [--arch sm_89] [--quick].  A GPU, about ten minutes.
"""
import os, re, subprocess, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
ARCH = sys.argv[sys.argv.index("--arch") + 1] if "--arch" in sys.argv else None
QUICK = "--quick" in sys.argv
os.makedirs(os.path.join(ROOT, "out/mis"), exist_ok=True); os.chdir(ROOT)
SIZE, SPP, K = "128x128", 512, 8        # the noise: K independent renders (seeds) of SPP samples per pixel
TSIZE = "384x384"                        # the timing: big enough to fill the GPU
BASE = ["--depth", "1", "--denoiser", "none", "--despeckle", "off", "--still", "0", "--pass", "16"]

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

def measure(name, case):
    st = {}
    for s in ("light", "bsdf"):
        f = renders(case, s)
        st[s] = dict(f=f, mean=f.mean(0), var=box(f.var(0, ddof=1)) * SPP, t=cost(case, s))   # var: of one sample
    ref = 0.5 * (st["light"]["mean"] + st["bsdf"]["mean"])
    lit = ref > 0.02 * np.percentile(ref, 99.5)
    tot = {s: st[s]["f"][:, lit].sum(1) for s in st}   # the lit pixels' sum, per render
    bias = tot["bsdf"].mean() / tot["light"].mean()
    bias_se = bias * np.hypot(tot["bsdf"].std(ddof=1) / tot["bsdf"].mean(), tot["light"].std(ddof=1) / tot["light"].mean()) / np.sqrt(K)
    r2 = box(ref)[lit] ** 2
    eff = {s: st[s]["var"][lit] * st[s]["t"] / r2 for s in st}   # relative MSE per pixel at equal (unit) time
    L = eff["light"].mean()
    best = np.minimum(eff["light"], eff["bsdf"]).mean() / L; share = (eff["bsdf"] < eff["light"]).mean()
    print(f"{name:32s} {bias:6.3f} ±{bias_se:5.3f}   {st['light']['t'] * 1e9:5.1f} {st['bsdf']['t'] * 1e9:5.1f}   {eff['bsdf'].mean() / L:9.3g} {best:6.3f}   {share * 100:4.0f}%")
    sys.stdout.flush()

r = subprocess.run([os.path.join(ROOT, "bin/ember-build"), "tests/mis_test.cu", "-o", "out/mis_test"] + (["--arch", ARCH] if ARCH else []), capture_output=True, text=True)
if r.returncode: print(r.stdout, r.stderr); sys.exit("build of mis_test failed")

FLOORS = [("metal 0.1", ["--mat", "metal", "--rough", "0.1"]), ("metal 0.2", ["--mat", "metal", "--rough", "0.2"]),
          ("metal 0.4", ["--mat", "metal", "--rough", "0.4"]), ("plastic 0.2", ["--mat", "plastic", "--rough", "0.2"]),
          ("diffuse", ["--mat", "diffuse"])]
LIGHTS = [("quad 1 m", ["--light", "quad", "--qsize", "1"]), ("quad 0.2 m", ["--light", "quad", "--qsize", "0.2"]),
          ("sphere r 0.15", ["--light", "sphere", "--srad", "0.15"]), ("sphere r 0.03", ["--light", "sphere", "--srad", "0.03"]),
          ("env, sun 2 deg", ["--light", "env", "--sunr", "2"]), ("env, sun 0.5 deg", ["--light", "env", "--sunr", "0.5"])]
if QUICK: FLOORS, LIGHTS = FLOORS[1:2] + FLOORS[4:], LIGHTS[::2]
print(f"noise: {SIZE}, {K} seeds x {SPP} spp per strategy; time: {TSIZE}, ns per sample per pixel; relMSE and best relative to light sampling")
print(f"{'case':32s} {'bsdf/light':15s} {'ns light':8s} {'bsdf':5s} {'relMSE bsdf':11s} {'best':6s} {'bsdf wins':9s}")
for ln, la in LIGHTS:
    for fn, fa in FLOORS:
        measure(f"{ln}, {fn}", la + fa)
