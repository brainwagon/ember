#!/usr/bin/env python3
"""Lighting tests: the quad light against the analytic form factor, the Environment map against a furnace,
the map's importance sampling (with BSDF sampling mixed in) against uniform sampling, and a sphere light's face against
what light sampling delivers.  Builds tests/quad_test.cu, tests/env_test.cu and tests/mis_test.cu
and runs them (a GPU, a few minutes).   Run from anywhere:   python3 tests/lights_test.py [--arch sm_89]
Exits non-zero if a check fails.  Numbers are printed so they can be reported.

How the tests stay clean of the kernel's firefly handling: the kernel clamps the contribution of every light
sample after the first diffuse vertex to 6 (kernel.cuh, `m > 6.0f`), and post despeckles a pixel to 1.6x its
second-brightest neighbour (post.cuh kDespeckle).  The tests set --depth 1 (env_test) or have a flat floor
that cannot light itself (quad_test), so no sample is clamped, and they run at an spp where a pixel's noise
is far below the despeckle's factor.  --denoiser none keeps the filters out; --hdr is the radiance times the
exposure (1), before bloom and tone mapping.
"""
import math, os, subprocess, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE); OUT = os.path.join(ROOT, "out")
ARCH = sys.argv[sys.argv.index("--arch") + 1] if "--arch" in sys.argv else None
os.makedirs(OUT, exist_ok=True); os.chdir(ROOT)
fails = 0

def build(name):
    cmd = [os.path.join(ROOT, "bin/ember-build"), f"tests/{name}.cu", "-o", f"out/{name}"] + (["--arch", ARCH] if ARCH else [])
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode: print(r.stdout, r.stderr); sys.exit(f"build of {name} failed")

def render(name, args, tag):
    pfm = f"out/{tag}.pfm"
    cmd = [f"out/{name}", "--still", "0", "--denoiser", "none", "--pass", "256", "--hdr", pfm, "--out", f"out/{tag}.ppm"] + args
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode: print(r.stderr); sys.exit(f"{name} failed")
    with open(pfm, "rb") as f:
        f.readline(); w, h = map(int, f.readline().split()); f.readline()
        return np.frombuffer(f.read(), dtype="<f4").reshape(h, w, 3)[::-1].astype(np.float64)   # PFM is bottom-up

def check(ok, text):
    global fails
    fails += 0 if ok else 1
    print(("  ok    " if ok else "  FAIL  ") + text)

def centre(img, n=8):
    H, W, _ = img.shape
    return img[H // 2 - n // 2:H // 2 + n // 2, W // 2 - n // 2:W // 2 + n // 2].reshape(-1, 3).mean(0)

# ---- the form factor from a point to a parallel rectangle (the spec's corner formula, signed so any rectangle is a sum of four)
def g(x, y, h):
    s = math.copysign(1, x) * math.copysign(1, y); x, y = abs(x), abs(y)
    return s * (x / math.sqrt(h * h + x * x) * math.atan(y / math.sqrt(h * h + x * x)) + y / math.sqrt(h * h + y * y) * math.atan(x / math.sqrt(h * h + y * y))) / (2 * math.pi)
def form_factor(x1, x2, y1, y2, h): return g(x2, y2, h) - g(x1, y2, h) - g(x2, y1, h) + g(x1, y1, h)

print("building"); build("quad_test"); build("env_test"); build("mis_test")
L = np.array([5.0, 4.0, 3.0]); RHO = 0.5

print("\nQuad light: floor radiance under a light (albedo 0.5, L = 5 4 3), 8x8 pixels at 16384 spp, vs rho * L * F")
for name, a, b, h, x0, z0 in [("square 1x1 at h=1, under the centre", 1, 1, 1, 0, 0), ("rectangle 1.6x0.8 at h=0.7, off-centre", 1.6, 0.8, 0.7, 0.3, -0.2)]:
    img = render("quad_test", ["--size", "32x32", "--spp", "16384", "--quad", f"{a},{b},{h},{x0},{z0}"], "quad")
    F = form_factor(-a / 2 - x0, a / 2 - x0, -b / 2 - z0, b / 2 - z0, h)
    exp = RHO * L * F; got = centre(img); err = np.abs(got / exp - 1).max()
    check(err < 0.01, f"{name}: F = {F:.5f}; expected {exp.round(5)}, got {got.round(5)}, worst error {err*100:.3f}%")

print("\nQuad light through a thin glass pane of tint 0.6: light sampling reaches it through the pane, so a")
print("bounce through the pane must not count it again (the floor reads rho * L * F * 0.6, not more)")
img = render("quad_test", ["--size", "32x32", "--spp", "16384", "--quad", "1,1,1,0,0", "--pane", "0.6"], "quad_pane")
F = form_factor(-0.5, 0.5, -0.5, 0.5, 1); exp = RHO * L * F * 0.6; got = centre(img); err = np.abs(got / exp - 1).max()
check(err < 0.01, f"through the pane: expected {exp.round(5)}, got {got.round(5)}, worst error {err*100:.3f}%")

print("\nQuad light: seen directly (radiance L, no double counting with the floor's lighting above)")
img = render("quad_test", ["--size", "32x32", "--spp", "256", "--cam", "0,0.3,0,0,1,0,20"], "quad_up")
got = centre(img); check(np.abs(got / L - 1).max() < 0.002, f"from the front: {got.round(4)} expected {L}")
img = render("quad_test", ["--size", "32x32", "--spp", "256", "--above", "--quad", "1,1,1,0,0"], "quad_back")
got = centre(img); exp = RHO * L * 4 * g(.5, .5, 1)
check(np.abs(got / exp - 1).max() < 0.01, f"from behind a one-sided light: the floor shows through, {got.round(4)} expected {exp.round(4)}")
img = render("quad_test", ["--size", "32x32", "--spp", "256", "--above", "--two"], "quad_two")
got = centre(img); check(np.abs(got / L - 1).max() < 0.002, f"from behind a two-sided light: {got.round(4)} expected {L}")

print("\nCamera roll (a Dutch angle): a 1.6 x 0.3 light seen from below lies along the frame level, and at roll 30")
print("its long axis tips down to the right by 30 degrees (the principal axis of the lit pixels, y up)")
def axis_angle(img):
    m = img.mean(2) > 0.5 * L.mean(); ys, xs = np.nonzero(m); x = xs - xs.mean(); y = -(ys - ys.mean())
    return math.degrees(0.5 * math.atan2(2 * (x * y).mean(), (x * x).mean() - (y * y).mean()))
for roll, want in [(0, 0.0), (30, -30.0)]:
    img = render("quad_test", ["--size", "96x96", "--spp", "16", "--quad", "1.6,0.3,1,0,0", "--cam", f"0,0.2,0,0,1,0.001,90,0,{roll}"], f"quad_roll{roll}")
    got = axis_angle(img); check(abs(got - want) < 1.0, f"roll {roll}: the light's long axis at {got:.2f} degrees, expected {want:.0f}")

print("\nQuad light hidden from the camera (ember::hidden): not seen, but lights the floor just the same")
img = render("quad_test", ["--size", "32x32", "--spp", "256", "--hidden", "--cam", "0,0.3,0,0,1,0,20"], "quad_hidden_up")
got = centre(img); check(np.abs(got).max() < 1e-6, f"from the front: {got.round(6)} expected black (nothing behind it)")
img = render("quad_test", ["--size", "32x32", "--spp", "16384", "--hidden", "--quad", "1,1,1,0,0"], "quad_hidden")
F = form_factor(-0.5, 0.5, -0.5, 0.5, 1); exp = RHO * L * F; got = centre(img); err = np.abs(got / exp - 1).max()
check(err < 0.01, f"the floor under it: expected {exp.round(5)}, got {got.round(5)}, worst error {err*100:.3f}%")

print("\nEnvironment furnace: diffuse sphere, albedo 0.5, under a uniform map of radiance 1 (48x48, 400000 spp, every pixel well inside the sphere)")
img = render("env_test", ["--map", "furnace", "--size", "48x48", "--spp", "400000", "--cam", "0,0,4,0,0,0,36"], "furnace")
H, W, _ = img.shape; ys, xs = np.mgrid[0:H, 0:W]; t = math.tan(math.radians(18))
ang = np.arctan(np.hypot((xs + .5) / W * 2 - 1, 1 - (ys + .5) / H * 2) * t)
m = ang < math.asin(0.25) - 3 * (2 * t / H); v = img[m]
check(np.abs(v / 0.5 - 1).max() < 0.01, f"{m.sum()} pixels: mean {v.mean():.5f}, min {v.min():.5f}, max {v.max():.5f}; worst error {np.abs(v/0.5-1).max()*100:.3f}%")
check(abs(img[0, 0].mean() - 1) < 1e-4, f"the map seen directly (a corner pixel): {img[0,0].round(5)}")

print("\nEnvironment orientation: look along the sun's direction (u grows towards +x, the middle of the map looks along -z, rotation about y)")
ROT = 0.9; sd = np.array([0.4, 0.6, -0.5]); sd /= np.linalg.norm(sd)
def ry(d, a): c, s = math.cos(a), math.sin(a); return np.array([c * d[0] + s * d[2], d[1], -s * d[0] + c * d[2]])
for label, d in [("the sun", ry(sd, ROT)), ("the sun with the rotation's sign flipped", ry(sd, -ROT)), ("the sun mirrored in x", ry(sd * [-1, 1, 1], ROT)), ("the sun mirrored in z", ry(sd * [1, 1, -1], ROT))]:
    p = np.array([0, 3.0, 0]); tgt = p + d
    img = render("env_test", ["--map", "sun", "--scene", "floor", "--rot", str(ROT), "--size", "16x16", "--spp", "64", "--cam", ",".join(f"{x:.6f}" for x in list(p) + list(tgt)) + ",1.5"], "orient")
    got = centre(img, 4).mean()
    check((got > 1000) if label == "the sun" else (got < 5), f"looking at {label}: {got:.2f}" + (" (the sun disc, radiance 2000 to 1800)" if label == "the sun" else " (sky)"))

for kind in ("diffuse", "glossy"):
    print(f"\nImportance sampling vs uniform sampling of the sun map ({kind}: floor and sphere, direct light only, 32x32, 200000 spp, rotated 0.9 rad)")
    common = ["--map", "sun", "--scene", "floor", "--depth", "1", "--rot", str(ROT), "--cam", "3,3,4,0,0.3,0,40"] + (["--glossy"] if kind == "glossy" else [])
    a = render("env_test", common + ["--size", "32x32", "--spp", "200000"], "is_a"); b = render("env_test", common + ["--size", "32x32", "--spp", "200000", "--uniform"], "is_b")
    ma, mb = a.mean((0, 1)), b.mean((0, 1)); diff = np.abs(mb / ma - 1).max()
    a2 = render("env_test", common + ["--size", "32x32", "--spp", "200000", "--seed", "7"], "is_a2")
    noise = np.abs(a2.mean((0, 1)) / ma - 1).max()
    check(diff < 0.01, f"mean radiance: importance {ma.round(5)}, uniform {mb.round(5)}, difference {diff*100:.3f}% (two importance runs differ by {noise*100:.3f}%)")
    SPP = 100000   # high enough that no pixel's noise reaches despeckle's factor (post.cuh), so it does not hide the uniform run's spikes
    def noise_var(extra):
        r = [render("env_test", common + ["--size", "32x32", "--spp", str(SPP), "--seed", str(k)] + extra, f"v{k}") for k in (1, 2)]
        return SPP * (0.5 * (r[0] - r[1]) ** 2).mean(), 0.5 * (r[0] + r[1]).mean()   # per-sample variance of a pixel, and the mean
    vi, mi = noise_var([]); vu, mu = noise_var(["--uniform"])
    print(f"        per-sample noise variance of a pixel (two seeds at {SPP} spp): importance {vi:.4g}, uniform {vu:.4g}: ratio {vu/vi:.0f}x  (image means {mi:.4f} and {mu:.4f})")
    check(vu / vi > 2, "importance sampling has less noise than uniform")
    se = math.sqrt(vu / (200000 * 32 * 32)) / mu   # the standard error of the uniform run's image mean, relative (the 200000 spp runs above)
    print(f"        the uniform run's own standard error is {se*100:.3f}% of the mean, so the {diff*100:.3f}% difference above is {diff/se:.1f} sigma")
    check(diff / se < 4, "the difference between importance and uniform sampling is within the noise of the uniform run")

print("\nA sphere light's face (tests/mis_test.cu: radius 0.15 at (0, 1.5, -2), L = 40 36 32) shows the light's radiance from every angle,")
print("so a ray that hits it gets what light sampling delivers (multiple importance sampling weighs one against the other)")
LS = np.array([40.0, 36.0, 32.0])
img = render("mis_test", ["--light", "sphere", "--size", "32x32", "--spp", "64", "--cam", "0,1.5,-1,0,1.5,-2,16"], "face")
H, W, _ = img.shape
for label, px in [("the centre", img[H // 2 - 1:H // 2 + 1, W // 2 - 1:W // 2 + 1].reshape(-1, 3).mean(0)), ("near the rim (cos 0.55)", img[H // 2, int(W * 0.95)])]:
    check(np.abs(px / LS - 1).max() < 0.002, f"seen directly, {label}: {px.round(3)} expected {LS}")
face = ["--light", "sphere", "--mat", "metal", "--rough", "0.1", "--size", "64x64", "--spp", "16384", "--depth", "1", "--despeckle", "off"]
a = render("mis_test", face + ["--strategy", "light"], "face_light"); b = render("mis_test", face + ["--strategy", "bsdf"], "face_bsdf")
lit = a.sum(2) > 0.02 * np.percentile(a.sum(2), 99.5); ratio = b[lit].sum() / a[lit].sum()
check(abs(ratio - 1) < 0.01, f"its reflection in metal of roughness 0.1, --strategy bsdf / light: {ratio:.4f} (the face's old shading gave 0.90)")

print("\nA spot light's face fades outside its cone, as light sampling's spot does: --strategy bsdf / light on its reflection")
spot = ["--light", "sphere", "--spot", "20,10", "--mat", "metal", "--rough", "0.1", "--size", "64x64", "--spp", "16384", "--depth", "1", "--despeckle", "off"]
a = render("mis_test", spot + ["--strategy", "light"], "spot_light"); b = render("mis_test", spot + ["--strategy", "bsdf"], "spot_bsdf")
lit = a.sum(2) > 0.02 * np.percentile(a.sum(2), 99.5); ratio = b[lit].sum() / a[lit].sum()
check(abs(ratio - 1) < 0.01, f"spot 20/10 degrees: {ratio:.4f}")

print("\nMultiple importance sampling (--strategy mis, the default) on metal of roughness 0.1, whose highlight light")
print("sampling finds badly: the mean over the lit pixels agrees with light sampling and with bsdf, and the noise is")
print("lower (two seeds each, 64x64 at 4096 spp).  Measured variance mis / light: quad 0.003, sphere 0.12, map 0.24-0.38")
for what, lt, vmax in [("quad 1 m", ["--light", "quad"], 0.1), ("sphere light's face r 0.15", ["--light", "sphere"], 0.3),
                       ("Environment map, sun 2 deg", ["--light", "env", "--sunr", "2"], 0.6)]:
    for depth in ("1", "2"):   # 1: the last vertex's misProbe; 2: the scattered ray traced on, weighed at its next hit
        q = lt + ["--mat", "metal", "--rough", "0.1", "--size", "64x64", "--spp", "4096", "--depth", depth, "--despeckle", "off"]
        r = {st: [render("mis_test", q + ["--strategy", st, "--seed", str(k)], f"q_{st}{k}") for k in (1, 2)] for st in ("light", "mis", "bsdf")}
        lit = r["light"][0].sum(2) > 0.02 * np.percentile(r["light"][0].sum(2), 99.5)
        tot = {st: 0.5 * (r[st][0][lit].sum() + r[st][1][lit].sum()) for st in r}
        var = {st: ((r[st][0] - r[st][1])[lit] ** 2).mean() for st in r}   # twice the per-pixel variance of one render
        check(abs(tot["mis"] / tot["light"] - 1) < 0.01 and abs(tot["mis"] / tot["bsdf"] - 1) < 0.01,
              f"{what}, --depth {depth}: mis / light {tot['mis'] / tot['light']:.4f}, mis / bsdf {tot['mis'] / tot['bsdf']:.4f}")
        check(var["mis"] < var["light"] * vmax, f"{what}, --depth {depth}: per-pixel variance mis / light {var['mis'] / var['light']:.3f} (below {vmax})")

print("\nA sphere light's face that is not its light's sphere (MIS would weigh the wrong ball): Ember warns")
r = subprocess.run(["out/mis_test", "--still", "0", "--size", "16x16", "--spp", "1", "--light", "sphere", "--facemiss", "--out", "out/facemiss.ppm"], capture_output=True, text=True)
warn = [l for l in r.stderr.splitlines() if "is not its sphere" in l]
check(len(warn) == 1, "the warning, once: " + (warn[0][:110] if warn else "(none)"))
r = subprocess.run(["out/mis_test", "--still", "0", "--size", "16x16", "--spp", "1", "--light", "sphere", "--out", "out/facemiss.ppm"], capture_output=True, text=True)
check("is not its sphere" not in r.stderr, "no warning for a face that matches")

print("\n" + ("all passed" if not fails else f"{fails} FAILED")); sys.exit(1 if fails else 0)
