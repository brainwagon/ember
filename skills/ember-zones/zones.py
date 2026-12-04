#!/usr/bin/env python3
"""Zone-system numbers for Ember renders (see SKILL.md).

  zones.py read DISPLAY.png [--hdr H.pfm] [--albedo A.png] [--patch NAME=X,Y ...] [--map OUT.png]
      Zone histogram of the finished image (Zone = L*/10, rounded), L* spread, clipped pixels; with --hdr the scene in
      stops against 0.18; per patch (9x9 box at X,Y in DISPLAY's pixels): L*, Zone, stops, albedo.  --map writes a
      false-colour Zone map with the patches ringed.
  zones.py split FULL.pfm GROUP=G.pfm ... [--key GROUP] [--patch NAME=X,Y ...]
      Each Light group's share of the frame and of each patch, from --lights renders (any size of the same aspect;
      patches in FULL's pixels).  Checks the groups add up to FULL.  With --key: key share and key : fill per patch.
  zones.py relight GROUP=G.pfm:W ... --out PREVIEW.png [--patch NAME=X,Y ...]
      Sum the group renders times W and finish them as Ember does (vignette, ACES, sRGB; no bloom, grain or lens
      fringe: about 2 L* darker than a real render), print the Zones, write the preview.  Tries a rebalance or an
      exposure change without editing the Scene; it cannot show a light's size or a new direction.
  zones.py compare A.png B.png ... --out SHEET.png [--labels a,b,...]
      One row per image: the image and its Zone map, for before and after.

Linear images are Ember's .pfm or .exr (--hdr, --lights); display images are .png or .ppm.  Needs numpy and Pillow.
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ember-diagnose"))
import imgstat  # noqa: E402  (Ember's .pfm / .exr reader)

LUMA = np.array([0.2126, 0.7152, 0.0722])
ROMAN = "0 I II III IV V VI VII VIII IX X".split()
PALETTE = np.array([[0, 0, 0], [40, 0, 80], [0, 0, 180], [0, 110, 220], [0, 170, 120], [120, 120, 120],
                    [150, 200, 0], [240, 220, 0], [255, 140, 0], [255, 40, 0], [255, 255, 255]], np.uint8)


def srgb_decode(c):
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def srgb_encode(x):
    x = np.clip(x, 0, 1)
    return np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1 / 2.4) - 0.055)


def aces(x):   # Ember's tone curve (post.cuh), per channel, no pre-scale
    return np.clip(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)


def lstar(y):
    return np.where(y > 216 / 24389, 116 * np.cbrt(np.maximum(y, 0)) - 16, y * 24389 / 27)


def display(path):
    """a display image as float rgb 0..1"""
    return np.asarray(Image.open(path).convert("RGB"), np.float32) / 255


def linear(path):
    return np.asarray(imgstat.read(path), np.float32)[..., :3]


def L_of(rgb01):
    return lstar(srgb_decode(rgb01) @ LUMA)


def zones_of(L):
    return np.clip(np.round(L / 10), 0, 10).astype(int)


def zone_name(L):
    return ROMAN[int(np.clip(round(float(L) / 10), 0, 10))]


def box(a, x, y, r=4):
    h, w = a.shape[:2]
    return a[max(y - r, 0):min(y + r + 1, h), max(x - r, 0):min(x + r + 1, w)].reshape(-1, *a.shape[2:]).mean(0)


def parse_patches(args):
    out = []
    for a in args:
        name, xy = a.split("=")
        x, y = (int(v) for v in xy.split(","))
        out.append((name, x, y))
    return out


def take(argv, flag, many=False):
    """pop --flag VALUE (or every VALUE after --flag up to the next --option, with many) from argv"""
    if flag not in argv:
        return [] if many else None
    i = argv.index(flag)
    if not many:
        v = argv[i + 1]
        del argv[i:i + 2]
        return v
    j = i + 1
    while j < len(argv) and not argv[j].startswith("--"):
        j += 1
    vals = argv[i + 1:j]
    del argv[i:j]
    return vals


def histogram(L, label=""):
    z = zones_of(L)
    print(f"Zones{label} (% of frame):")
    for k in range(11):
        p = (z == k).mean() * 100
        print(f"  {ROMAN[k]:>4}  {p:5.1f}  {'#' * int(round(p))}")
    band = lambda a, b: ((z >= a) & (z <= b)).mean() * 100
    print(f"  0-II {band(0, 2):.0f}%   III-V {band(3, 5):.0f}%   VI-VII {band(6, 7):.0f}%   VIII-X {band(8, 10):.0f}%")
    print(f"  L*: mean {L.mean():.1f}  median {np.median(L):.1f}  p1 {np.percentile(L, 1):.1f}  p99 {np.percentile(L, 99):.1f}")


def zone_map(rgb01, patches, out=None):
    im = Image.fromarray(PALETTE[zones_of(L_of(rgb01))])
    d = ImageDraw.Draw(im)
    w, h = im.size
    s = max(h // 36, 10)
    for k in range(11):   # legend
        x0 = s // 2 + k * 2 * s
        d.rectangle([x0, h - 2 * s, x0 + 2 * s - 2, h - s // 3], fill=tuple(int(v) for v in PALETTE[k]), outline=(255, 255, 255))
        d.text((x0 + s // 3, h - 2 * s + s // 3), ROMAN[k], fill=(0, 0, 0) if k >= 5 else (255, 255, 255))
    for name, x, y in patches:
        d.ellipse([x - 7, y - 7, x + 7, y + 7], outline=(255, 0, 255), width=3)
        d.text((x + 10, y - 6), name, fill=(255, 0, 255))
    if out:
        im.save(out)
    return im


def cmd_read(argv):
    hdr, alb, mp = take(argv, "--hdr"), take(argv, "--albedo"), take(argv, "--map")
    patches = parse_patches(take(argv, "--patch", many=True))
    img = display(argv[0])
    L = L_of(img)
    histogram(L)
    print(f"  clipped (a channel at 255): {(img.max(-1) >= 254.5 / 255).mean() * 100:.2f}%")
    H = linear(hdr) @ LUMA if hdr else None
    if H is not None:
        st = np.log2(np.maximum(H, 1e-6) / 0.18)
        print("Scene, stops against 0.18 (radiance x exposure): " +
              "  ".join(f"p{q} {np.percentile(st, q):+.2f}" for q in (1, 5, 25, 50, 75, 95, 99)))
    A = srgb_decode(display(alb)) @ LUMA if alb else None
    if patches:
        print(f"{'patch':24s} {'L*':>5s} {'Zone':>5s}" + (f" {'stops':>6s}" if H is not None else "") + (f" {'albedo':>6s}" if A is not None else ""))
        for name, x, y in patches:
            l = box(L, x, y)
            row = f"{name:24s} {l:5.1f} {zone_name(l):>5s}"
            if H is not None:
                sy, sx = H.shape[0] / L.shape[0], H.shape[1] / L.shape[1]
                row += f" {np.log2(max(box(H, int(x * sx), int(y * sy), max(1, round(4 * sx))), 1e-6) / 0.18):+6.2f}"
            if A is not None:
                sy, sx = A.shape[0] / L.shape[0], A.shape[1] / L.shape[1]
                row += f" {box(A, int(x * sx), int(y * sy), max(1, round(4 * sx))):6.3f}"
            print(row)
    if mp:
        zone_map(img, patches, mp)
        print(f"Zone map: {os.path.abspath(mp)}")


def resample(a, shape):
    """nearest-neighbour resize of a (h, w[, c]) array to shape (h, w): group renders may be smaller"""
    h, w = a.shape[:2]
    yi = (np.arange(shape[0]) * h // shape[0]).clip(0, h - 1)
    xi = (np.arange(shape[1]) * w // shape[1]).clip(0, w - 1)
    return a[yi][:, xi]


def cmd_split(argv):
    key = take(argv, "--key")
    patches = parse_patches(take(argv, "--patch", many=True))
    full = linear(argv[0]) @ LUMA
    groups = {}
    for a in argv[1:]:
        name, path = a.split("=", 1)
        groups[name] = linear(path) @ LUMA
    gshape = next(iter(groups.values())).shape
    fsmall = resample(full, gshape)
    tot = sum(groups.values())
    ratio = tot.sum() / max(fsmall.sum(), 1e-12)
    flag = "" if abs(ratio - 1) < 0.03 else \
        "   <- NOT 1: a group counted twice (emit includes the Environment: never sum emit and env) or one missing"
    print(f"groups add up to {ratio:.4f} of the full render{flag}")
    print("share of the frame's light:")
    for n, g in groups.items():
        print(f"  {n:10s} {g.sum() / tot.sum() * 100:5.1f}%")
    if patches:
        sy, sx = gshape[0] / full.shape[0], gshape[1] / full.shape[1]
        names = list(groups)
        print(f"{'patch':24s} " + " ".join(f"{n[:7]:>7s}" for n in names) + ("   key:fill" if key else ""))
        for pname, x, y in patches:
            gx, gy = int(x * sx), int(y * sy)
            r = max(1, round(4 * sx))   # the 9x9 box of FULL's pixels, at the groups' size
            t = box(tot, gx, gy, r)
            shares = [box(groups[n], gx, gy, r) / max(t, 1e-12) * 100 for n in names]
            row = f"{pname:24s} " + " ".join(f"{v:6.0f}%" for v in shares)
            if key:
                k = box(groups[key], gx, gy, r)
                row += f"   {t / max(t - k, 1e-12):5.1f}:1"
            print(row)


def finish(lin):
    """Ember's display finish without bloom, grain or lens fringe: vignette, ACES per channel, sRGB"""
    h, w = lin.shape[:2]
    u = (np.arange(w) + 0.5) / w - 0.5
    v = (np.arange(h) + 0.5) / h - 0.5
    r2 = u[None, :] ** 2 + v[:, None] ** 2
    vig = np.maximum(1 - 0.55 * r2 * r2 * 4, 0)[..., None]
    return srgb_encode(aces(lin * vig))


def cmd_relight(argv):
    out = take(argv, "--out")
    patches = parse_patches(take(argv, "--patch", many=True))
    acc = None
    for a in argv:
        name, rest = a.split("=", 1)
        path, wgt = rest.rsplit(":", 1)
        g = linear(path) * float(wgt)
        acc = g if acc is None else acc + g
    img = finish(acc)
    L = L_of(img)
    histogram(L, " of the preview")
    for name, x, y in patches:
        l = box(L, x, y)
        print(f"  {name:24s} L* {l:5.1f}  Zone {zone_name(l)}")
    Image.fromarray((img * 255 + 0.5).astype(np.uint8)).save(out)
    print(f"preview: {os.path.abspath(out)}  (no bloom: about 2 L* darker than Ember's render)")


def cmd_compare(argv):
    out = take(argv, "--out")
    labels = (take(argv, "--labels") or "").split(",")
    rows = [display(p) for p in argv]
    W = 640
    tiles = []
    for i, img in enumerate(rows):
        h = int(img.shape[0] * W / img.shape[1])
        a = Image.fromarray((img * 255).astype(np.uint8)).resize((W, h), Image.LANCZOS)
        z = zone_map(img, []).resize((W, h), Image.NEAREST)
        tile = Image.new("RGB", (2 * W + 8, h), (255, 255, 255))
        tile.paste(a, (0, 0)); tile.paste(z, (W + 8, 0))
        lab = labels[i] if i < len(labels) and labels[i] else os.path.basename(argv[i])
        ImageDraw.Draw(tile).text((8, 6), lab, fill=(255, 255, 0))
        tiles.append(tile)
        zz = zones_of(L_of(img))
        band = lambda a, b: ((zz >= a) & (zz <= b)).mean() * 100
        print(f"{lab:30s} 0-II {band(0, 2):3.0f}%  III-V {band(3, 5):3.0f}%  VI-VII {band(6, 7):3.0f}%  VIII-X {band(8, 10):3.0f}%")
    sheet = Image.new("RGB", (tiles[0].width, sum(t.height + 8 for t in tiles)), (255, 255, 255))
    y = 0
    for t in tiles:
        sheet.paste(t, (0, y)); y += t.height + 8
    sheet.save(out)
    print(f"sheet: {os.path.abspath(out)}")


if __name__ == "__main__":
    cmds = {"read": cmd_read, "split": cmd_split, "relight": cmd_relight, "compare": cmd_compare}
    if len(sys.argv) < 3 or sys.argv[1] not in cmds:
        sys.exit(__doc__)
    cmds[sys.argv[1]](sys.argv[2:])
