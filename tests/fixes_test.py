#!/usr/bin/env python3
"""Tests of the fixes to Ember's rough edges: quad() texture coordinates, m.image and P_IMAGE's default scale, --depth, the NaN
count, and the huge-frame warning.  Builds tests/fixes_test.cu and runs it (a GPU; about a minute, most of it one frame that
is too big for video memory).   python3 tests/fixes_test.py [--arch sm_89] [--no-huge]   Exits non-zero if a check fails."""
import math, os, re, subprocess, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE); OUT = os.path.join(ROOT, "out")
ARCH = sys.argv[sys.argv.index("--arch") + 1] if "--arch" in sys.argv else None
os.makedirs(OUT, exist_ok=True); os.chdir(ROOT)
fails = 0

def check(ok, text):
    global fails
    fails += 0 if ok else 1
    print(("  ok    " if ok else "  FAIL  ") + text)

cmd = [os.path.join(ROOT, "bin/ember-build"), "tests/fixes_test.cu", "-o", "out/fixes_test"] + (["--arch", ARCH] if ARCH else [])
r = subprocess.run(cmd, capture_output=True, text=True)
if r.returncode: print(r.stdout, r.stderr); sys.exit("build of fixes_test failed")

def render(args, tag="ft", hdr=True):
    """run out/fixes_test; returns (the --hdr image as float rows top first, stderr, seconds of the frame)"""
    pfm = f"out/{tag}.pfm"
    r = subprocess.run(["out/fixes_test", "--still", "0", "--denoiser", "none", "--out", f"out/{tag}.ppm"] + (["--hdr", pfm] if hdr else []) + args, capture_output=True, text=True)
    if r.returncode: print(r.stderr); sys.exit("fixes_test failed")
    img = None
    if hdr:
        with open(pfm, "rb") as f:
            f.readline(); w, h = map(int, f.readline().split()); f.readline()
            img = np.frombuffer(f.read(), dtype="<f4").reshape(h, w, 3)[::-1].astype(np.float64)   # PFM is bottom-up
    t = re.search(r"frame 0 t=\S+ ([\d.]+)s", r.stderr)
    return img, r.stderr, float(t.group(1)) if t else float("nan")

# ---- quad() texture coordinates and m.image.  The Scene: three quads, each painted with an image whose quadrants are red (top
# left), green, blue, yellow, lit head on by a distant light of radiance 30 and half angle 0.05 rad: a texel of albedo a reads
# a / pi * 30 * 2 pi (1 - cos 0.05).
print("quad(): the texture once, upright; m.image; P_IMAGE with p4 unset (640x360, direct light)")
W, H = 640, 360
img, err, _ = render(["--mode", "tex", "--size", f"{W}x{H}", "--spp", "16", "--depth", "1"])
k = 30 * 2 * (1 - math.cos(0.05))
lin = lambda b: ((b / 255 + 0.055) / 1.055) ** 2.4
hi, lo = lin(200) * k, lin(40) * k
exp = {"top left": (hi, lo, lo), "top right": (lo, hi, lo), "bottom left": (lo, lo, hi), "bottom right": (hi, hi, lo)}
sc = (H / 2) / (math.tan(math.radians(15)) * 8)   # pixels per metre at the quads' plane (the camera is 8 m away, fov 30)
def at(i, qx, qy): return img[int(H / 2 + qy * sc), int(W / 2 + ((i - 1) * 2.4 + qx) * sc)]
for name, (cx, cy) in {"top left": (-0.5, -0.5), "top right": (0.5, -0.5), "bottom left": (-0.5, 0.5), "bottom right": (0.5, 0.5)}.items():
    pts = [at(0, cx + dx, cy + dy) for dx in (-0.25, 0.25) for dy in (-0.25, 0.25)]   # four points inside this quarter of the quad
    err_ = max(np.abs(p / np.array(exp[name]) - 1).max() for p in pts)
    check(err_ < 0.03, f"m.image on a quad, {name} quarter: {pts[0].round(4)} against {np.array(exp[name]).round(4)} (worst of 4 points {err_*100:.2f}%)")
    check(np.abs(at(1, cx, cy) / at(0, cx, cy) - 1).max() < 0.01, f"P_IMAGE with p4 unset equals scale 1 ({name})")
    check(np.abs(at(2, cx, cy) / at(0, cx, cy) - 0.5).max() < 0.01, f"m.image scale 0.5 is half ({name})")
check("warning" not in err and "NaN" not in err, "no warning on stderr for a clean render")

# ---- --depth
print("\n--depth: a closed room with a sphere light (64x36, 256 spp): indirect light grows with the bounce count")
r = subprocess.run(["out/fixes_test", "--help"], capture_output=True, text=True)
check("--depth" in r.stderr, "--help lists --depth")
m = {d: render(["--mode", "room", "--size", "64x36", "--spp", "256", "--depth", str(d)])[0].mean() for d in (1, 2, 3)}
print(f"        mean radiance: --depth 1: {m[1]:.5f}   2: {m[2]:.5f}   3: {m[3]:.5f}")
check(m[1] < m[2] < m[3] and m[3] / m[1] > 1.2, f"depth 3 / depth 1 = {m[3]/m[1]:.2f}, depth 2 / depth 1 = {m[2]/m[1]:.2f}")
d2 = render(["--mode", "room", "--size", "64x36", "--spp", "256"])[0].mean()
check(abs(d2 / m[2] - 1) < 1e-6, "the default is --depth 2")

# ---- the NaN count
print("\nNaN samples: a quad whose Pattern paints a NaN albedo, filling a 64x36 frame at 4 spp")
img, err, _ = render(["--mode", "nan", "--size", "64x36", "--spp", "4"])
mm = re.search(r"^frame 0: (\d+) NaN samples zeroed$", err, re.M)
check(bool(mm) and int(mm.group(1)) == 64 * 36 * 4, f"stderr says: {mm.group(0) if mm else 'nothing'} (expected {64*36*4})")
check(np.isfinite(img).all() and img.max() == 0, "the NaN samples were zeroed: the image is finite (and black)")

# ---- huge frames.  The buffers of a frame take 152 bytes a pixel.  Measured on the 8 GB RTX 4060 (7.4 GB free to a process): up to
# about 50 megapixels a frame takes 0.57 s at 9000x5000 (45 MP), every time; past that, which is where the buffers stop fitting in free
# video memory, a frame takes either the same 0.7 s or about 47 s (10000x5625), by what looks like chance (about 40% of runs).  A ballast
# allocation that leaves a small frame less free memory than it needs gives the same 60 times slowdown.  So the cause is video memory
# oversubscribed (Windows pages the buffers to system memory), not a bug in a buffer size or the launch grid; run.h warns.
has_smi = False
if "--no-huge" not in sys.argv:
    try:
        r = subprocess.run(["nvidia-smi", "--query-gpu=memory.free", "--format=csv,noheader,nounits"], capture_output=True, text=True)
        if r.returncode == 0 and r.stdout.strip():
            free = int(r.stdout.split()[0]) * 1048576
            has_smi = True
    except Exception:
        pass
if has_smi:
    print(f"\nHuge frames: the buffers take 152 bytes a pixel; {free/1e9:.2f} GB of video memory is free, so about {free/152/1e6:.0f} megapixels")
    def size(share): n = free * share / 152; h = int(math.sqrt(n * 9 / 16)) // 2 * 2; return h * 16 // 9 // 2 * 2, h
    (w0, h0), (w1, h1) = size(0.8), size(1.15)
    if w1 * h1 > 700e6: print("        (a GPU with that much memory: skipped)")
    else:
        t0 = min(render(["--mode", "tex", "--size", f"{w0}x{h0}", "--spp", "4"], "huge", False)[2] for _ in range(2))
        _, err0, _ = render(["--mode", "tex", "--size", f"{w0}x{h0}", "--spp", "4"], "huge", False)
        print(f"        fits: {w0}x{h0} = {w0*h0/1e6:.0f} MP: {t0:.2f} s, {t0/(w0*h0/1e6)*1000:.1f} ms per megapixel")
        check("warning: a" not in err0, "no warning for the frame that fits")
        ts = []; warned = True
        for _ in range(8):   # whether the oversubscribed frame is slow varies from run to run: try until one is
            _, err1, t1 = render(["--mode", "tex", "--size", f"{w1}x{h1}", "--spp", "4"], "huge", False)
            warned &= "warning: a" in err1; ts.append(t1)
            if t1 / (w1 * h1) > 3 * t0 / (w0 * h0): break
        print(f"        too big: {w1}x{h1} = {w1*h1/1e6:.0f} MP: " + ", ".join(f"{t:.2f} s" for t in ts) + f" ({ts[-1]/(w1*h1/1e6)*1000:.0f} ms per megapixel at the last)")
        check(warned, "the warning appears for the frame that is too big, every time")
        ratio = (ts[-1] / (w1 * h1)) / (t0 / (w0 * h0))
        check(ratio > 3, f"a frame that does not fit costs up to {ratio:.0f} times more per pixel in {len(ts)} tries (the cliff: video memory is oversubscribed)")
    os.path.exists("out/huge.ppm") and os.remove("out/huge.ppm")
else:
    print("\nHuge frames: skipped (nvidia-smi not found or --no-huge specified)")

print("\nfixes_test: " + ("all passed" if not fails else f"{fails} FAILED"))
sys.exit(1 if fails else 0)
