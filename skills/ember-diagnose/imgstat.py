#!/usr/bin/env python3
"""Numbers from Ember's linear images (--hdr or --out with .pfm or .exr), for diagnosing a render.

  imgstat.py stats IMG [--top N]     size, mean, median, max, NaN/Inf, the brightest pixels, and how much of
                                     the image's light sits in its brightest 0.1% of pixels (fireflies, glints)
  imgstat.py diff A B                64x64 block statistics of B against A, as in the film's src/equiv.py:
                                     bias, spread, blocks that differ by more than 25%, and where the worst are
  imgstat.py mask IMG MASK           mean of IMG over the pixels a --matmask render (MASK) covers
                                     (MASK is that render's --hdr: the material is a flat emitter, so its green
                                     channel is coverage)

Needs numpy; .exr needs OpenCV (cv2) built with OpenEXR, which this script switches on.
"""
import os, sys, struct, zlib
os.environ.setdefault("OPENCV_IO_ENABLE_OPENEXR", "1")
import numpy as np

LUMA = np.array([0.2126, 0.7152, 0.0722])


def read_exr(path):
    """Fallback reader for ZIP-compressed half-float scanline EXR written by Ember."""
    with open(path, "rb") as f:
        magic, ver = struct.unpack("<II", f.read(8))
        if magic != 0x01312f76:
            return None
        attrs = {}
        while True:
            name = b""
            while True:
                c = f.read(1)
                if not c or c == b"\0": break
                name += c
            if not name: break
            type_ = b""
            while True:
                c = f.read(1)
                if not c or c == b"\0": break
                type_ += c
            size, = struct.unpack("<I", f.read(4))
            val = f.read(size)
            attrs[name.decode()] = (type_.decode(), val)
        dw = attrs["dataWindow"][1]
        x_min, y_min, x_max, y_max = struct.unpack("<iiii", dw)
        width, height = x_max - x_min + 1, y_max - y_min + 1
        num_blocks = (height + 15) // 16
        offsets = struct.unpack(f"<{num_blocks}Q", f.read(num_blocks * 8))
        img = np.zeros((height, width, 3), dtype=np.float32)
        for bi, off in enumerate(offsets):
            f.seek(off)
            y_coord, data_size = struct.unpack("<ii", f.read(8))
            buf = bytearray(zlib.decompress(f.read(data_size)))
            for i in range(1, len(buf)):
                buf[i] = (buf[i] + buf[i - 1] - 128) & 0xff
            half_len = (len(buf) + 1) // 2
            raw = bytearray(len(buf))
            raw[0::2] = buf[:half_len]
            raw[1::2] = buf[half_len:]
            lines_in_block = min(16, height - bi * 16)
            line_stride = width * 2 * 3
            for v in range(lines_in_block):
                line_raw = raw[v * line_stride : (v + 1) * line_stride]
                b = np.frombuffer(line_raw[0 : width * 2], dtype=np.float16).astype(np.float32)
                g = np.frombuffer(line_raw[width * 2 : width * 4], dtype=np.float16).astype(np.float32)
                r = np.frombuffer(line_raw[width * 4 : width * 6], dtype=np.float16).astype(np.float32)
                y = bi * 16 + v
                img[y, :, 0] = b
                img[y, :, 1] = g
                img[y, :, 2] = r
        return img


def read(path):
    """linear rgb as float64, shape (H, W, 3), top row first"""
    if path.lower().endswith(".pfm"):
        with open(path, "rb") as f:
            assert f.readline().strip() == b"PF", "not a colour PFM"
            w, h = map(int, f.readline().split())
            scale = float(f.readline())
            d = np.frombuffer(f.read(), dtype="<f4" if scale < 0 else ">f4")
        return d.reshape(h, w, 3)[::-1].astype(np.float64)   # a PFM is stored bottom-up
    im = None
    try:
        import cv2
        im = cv2.imread(path, cv2.IMREAD_UNCHANGED)
    except Exception:
        pass
    if im is None and path.lower().endswith(".exr"):
        im = read_exr(path)
    if im is None:
        sys.exit(f"cannot read {path}")
    return im[..., ::-1].astype(np.float64)   # BGR -> RGB


def stats(path, top):
    a = read(path); y = a @ LUMA; H, W = y.shape
    bad = ~np.isfinite(a).all(axis=2)
    y = np.where(bad, 0, y)
    print(f"{path}: {W}x{H}  mean {y.mean():.5g}  median {np.median(y):.5g}  max {y.max():.5g}  NaN/Inf pixels {bad.sum()}")
    flat = np.sort(y.ravel())[::-1]; k = max(1, flat.size // 1000)
    print(f"brightest 0.1% of pixels ({k}) hold {flat[:k].sum() / max(flat.sum(), 1e-30) * 100:.1f}% of the light; "
          f"p99.9 {flat[k]:.4g}  (a healthy image: a few % unless it has real lights in view)")
    for i in np.argsort(y.ravel())[::-1][:top]:
        print(f"  x={i % W:5d} y={i // W:5d}  luminance {y.ravel()[i]:.5g}")
    if bad.any():
        ys, xs = np.nonzero(bad); print("NaN/Inf at", list(zip(xs[:5].tolist(), ys[:5].tolist())))


def blocks(x, B=64):
    y = x @ LUMA; h, w = y.shape[0] // B * B, y.shape[1] // B * B
    return y[:h, :w].reshape(h // B, B, w // B, B).mean(axis=(1, 3))


def diff(pa, pb):
    A, B = blocks(read(pa)), blocks(read(pb))
    eps = 0.01 * A.mean()   # a floor so a dark block's noise does not read as a large ratio
    r = np.log((B + eps) / (A + eps)); a = np.abs(r)
    print(f"bias |median r| {abs(np.median(r)) * 100:.2f}%   spread median |r| {np.median(a) * 100:.2f}%   "
          f"blocks over 25%: {(a > 0.25).sum()}   worst {a.max() * 100:.0f}%")
    print("  noise only (two seeds of one render): bias <= 0.5%, spread <= 1.0%, <= 4 blocks over 25%.  Worst blocks (x, y of the 64x64 block):")
    for i in np.argsort(a.ravel())[::-1][:5]:
        by, bx = divmod(i, a.shape[1]); print(f"  block at x={bx * 64} y={by * 64}: {r.ravel()[i] * 100:+.0f}%")


def mask(pi, pm):
    a, m = read(pi), read(pm)[..., 1]
    cov = np.clip(m / max(m.max(), 1e-30), 0, 1); sel = cov >= 0.5
    if not sel.any(): sys.exit("the mask covers no pixel")
    y = a @ LUMA
    print(f"{sel.sum()} pixels covered; luminance there: mean {y[sel].mean():.5g}  max {y[sel].max():.5g}  "
          f"share over 1.0: {(y[sel] > 1).mean() * 100:.1f}%")


if __name__ == "__main__":
    v = sys.argv[1:]
    if len(v) >= 2 and v[0] == "stats": stats(v[1], int(v[v.index("--top") + 1]) if "--top" in v else 5)
    elif len(v) == 3 and v[0] == "diff": diff(v[1], v[2])
    elif len(v) == 3 and v[0] == "mask": mask(v[1], v[2])
    else: sys.exit(__doc__)
