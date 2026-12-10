"""Turn SHARP's Gaussian splats into a depth map lined up with Marble's relief.

usage: python sharp_depth.py <sharp.ply> <relief_dir> <out_dir> [marble.depth]

Run SHARP on <relief_dir>/color.png (written by `Marble --dump-relief`), so its image is
exactly Marble's crop. Each Gaussian's centre is projected back into that image with the
camera stored in the .ply (OpenCV axes: x right, y down, z forward); the nearest opaque one
per pixel wins, small gaps are filled and the result lightly smoothed.

With [marble.depth] it also writes the depth as Marble's local depth file (disparity, "MDEP"
format, see LocalDepth in BustModel.swift) for photos drawn as a 2.5D relief: put it at
~/Library/Application Support/Marble/Busts/<photo>.depth.

Writes <out_dir>/sharp_depth.npy (float32, H×W, distance from the camera in SHARP's units,
NaN outside the subject) and sharp_depth.png (a preview: near = bright).

SHARP's license is research-only: keep its .ply and these outputs out of the repo (see
SHARP_PLAN.md). Nothing here contains SHARP code.
"""
import os
import struct
import sys

import numpy as np
from PIL import Image
from plyfile import PlyData
from scipy.ndimage import binary_erosion, gaussian_filter

ply_path, relief_dir, out_dir = sys.argv[1:4]
marble_path = sys.argv[4] if len(sys.argv) > 4 else None
os.makedirs(out_dir, exist_ok=True)

W, H = Image.open(os.path.join(relief_dir, "lum.png")).size
mask = np.asarray(Image.open(os.path.join(relief_dir, "mask.png")).convert("L")) / 255.0

ply = PlyData.read(ply_path)
v = ply["vertex"]
xyz = np.stack([np.asarray(v["x"]), np.asarray(v["y"]), np.asarray(v["z"])], 1).astype(np.float64)
opacity = 1 / (1 + np.exp(-np.asarray(v["opacity"], dtype=np.float64)))
K = np.asarray(ply["intrinsic"]["intrinsic"], dtype=np.float64).reshape(3, 3)
iw, ih = (int(s) for s in np.asarray(ply["image_size"]["image_size"]))
print(f"{len(xyz):,} gaussians, image {iw}×{ih}, f {K[0, 0]:.1f}px")
if (iw, ih) != (W, H):
    print(f"note: SHARP saw {iw}×{ih}, relief is {W}×{H}; scaling (run SHARP on color.png to avoid this)")

# Project the centres. Only fairly opaque Gaussians in front of the camera count as surface.
ok = (xyz[:, 2] > 1e-6) & (opacity > 0.35)
x, y, z = xyz[ok, 0], xyz[ok, 1], xyz[ok, 2]
u = (K[0, 0] * x / z + K[0, 2]) * W / iw
w_ = (K[1, 1] * y / z + K[1, 2]) * H / ih
xi, yi = np.floor(u).astype(np.int64), np.floor(w_).astype(np.int64)
inside = (xi >= 0) & (xi < W) & (yi >= 0) & (yi < H)
xi, yi, z = xi[inside], yi[inside], z[inside]

# Nearest surface per pixel.
zb = np.full((H, W), np.inf)
np.minimum.at(zb, (yi, xi), z)
hit = np.isfinite(zb)

# Drop pixels much farther than their neighbourhood (background showing through gaps),
# then fill holes with a normalized blur and smooth lightly.
zf = np.where(hit, zb, 0.0)
local = gaussian_filter(zf, 3) / np.maximum(gaussian_filter(hit.astype(float), 3), 1e-6)
hit &= zb < local * 1.03
zf = np.where(hit, zb, 0.0)
for sigma in (1.0, 2.5, 6.0):
    filled = gaussian_filter(zf, sigma) / np.maximum(gaussian_filter(hit.astype(float), sigma), 1e-6)
    zf = np.where(hit, zf, filled)
    hit = hit | (gaussian_filter(hit.astype(float), sigma) > 0.05)
depth = gaussian_filter(zf, 1.6)   # centres jitter a little: light smoothing removes the grain

subject = binary_erosion(mask > 0.5, iterations=2)
coverage = (np.isfinite(zb) & subject).sum() / max(subject.sum(), 1)
depth = np.where(mask > 0.5, depth, np.nan).astype(np.float32)
np.save(os.path.join(out_dir, "sharp_depth.npy"), depth)

d = depth[subject]
lo, hi = np.percentile(d, 1), np.percentile(d, 99)
prev = np.clip((hi - np.nan_to_num(depth, nan=hi)) / (hi - lo), 0, 1)
Image.fromarray((prev * 255).astype(np.uint8)).save(os.path.join(out_dir, "sharp_depth.png"))
print(f"depth {lo:.3f}…{hi:.3f} over the subject, {coverage * 100:.0f}% of it hit directly")
print(f"wrote {out_dir}/sharp_depth.npy and sharp_depth.png")

if marble_path:
    # Disparity (larger = nearer); outside the subject it is the subject's farthest value.
    disp = 1.0 / np.where(np.isfinite(depth), depth, hi)
    disp = np.where(np.isfinite(depth), disp, 1.0 / hi).astype(np.float32)
    os.makedirs(os.path.dirname(os.path.abspath(marble_path)), exist_ok=True)
    with open(marble_path, "wb") as f:
        f.write(b"MDEP")
        f.write(struct.pack("<III", 1, W, H))
        f.write(np.ascontiguousarray(disp).tobytes())
    print(f"wrote {marble_path}")
