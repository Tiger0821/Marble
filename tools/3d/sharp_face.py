"""Give a fitted bust SHARP's more detailed face, keeping its own head, sides and back.

usage: python sharp_face.py <in.bust> <relief_dir> <sharp_depth_dir> <out.bust> [preview_dir]
                            [--mode replace|detail] [--scale 0.15] [--strength 1.0] [--subdivide 1]

<in.bust> is a finished bust (e.g. Photos/tim-wired.bust), <relief_dir> is Marble's
`--dump-relief` output for the same photo and <sharp_depth_dir> holds sharp_depth.npy from
sharp_depth.py. Write <out.bust> to ~/Library/Application Support/Marble/Busts/<photo>.bust:
Marble prefers a bust there, and it never goes in the repo or a release (SHARP's license is
research-only; see SHARP_PLAN.md).

Only vertices the photo saw and that face the camera move, weighted by a soft face area from
Apple Vision's landmarks (forehead included), so the hairline, ears and jaw blend back into the
original. SHARP's depth is fitted to the bust's own depth over the face (robust linear fit), then:
  replace  the face takes SHARP's shape (default)
  detail   the face keeps its overall shape and takes SHARP's features smaller than
           --scale × face height (default 0.15)
--subdivide splits the face's triangles first (each pass ×4) so the mesh can hold the detail.
"""
import argparse
import json
import os
import subprocess

import numpy as np
import trimesh
from PIL import Image
from scipy.ndimage import gaussian_filter, map_coordinates
from scipy.spatial import ConvexHull

from bustlib import read_bust, render_front, write_bust

ap = argparse.ArgumentParser()
ap.add_argument("src"); ap.add_argument("relief_dir"); ap.add_argument("depth_dir"); ap.add_argument("dst")
ap.add_argument("preview_dir", nargs="?")
ap.add_argument("--mode", choices=["replace", "detail"], default="replace")
ap.add_argument("--strength", type=float, default=1.0)
ap.add_argument("--subdivide", type=int, default=1)
ap.add_argument("--scale", type=float, default=0.15, help="detail mode: features smaller than this × face height")
a = ap.parse_args()
here = os.path.dirname(os.path.abspath(__file__))

lum_path = os.path.join(a.relief_dir, "lum.png")
W, H = Image.open(lum_path).size
mask = np.asarray(Image.open(os.path.join(a.relief_dir, "mask.png")).convert("L")) / 255.0
D = np.load(os.path.join(a.depth_dir, "sharp_depth.npy")).astype(np.float64)
assert D.shape == (H, W), f"sharp_depth is {D.shape[::-1]}, relief is {W}×{H}"

V, F = read_bust(a.src)
X = np.stack([V[:, 0] * W, V[:, 1] * H, V[:, 2] * H], 1).astype(np.float64)   # photo px, z toward viewer
seen0 = V[:, 3].copy()
nz0 = V[:, 6].copy()

# Face area: hull of Vision's 76 landmarks plus the forehead above the brows, softened.
out = subprocess.run([os.path.join(here, "landmarks"), lum_path], capture_output=True, text=True).stdout
P = np.array(json.loads(out)[lum_path]["points"])
face_h = P[:, 1].max() - P[:, 1].min()
top = P[P[:, 1] < P[:, 1].min() + 0.15 * face_h]
pts = np.concatenate([P, top - [0, 0.45 * face_h]], 0)
hull = pts[ConvexHull(pts).vertices]
from PIL import ImageDraw
im = Image.new("L", (W, H), 0)
ImageDraw.Draw(im).polygon([tuple(p) for p in hull], fill=255)
area = np.asarray(im) / 255.0
weight_img = gaussian_filter(gaussian_filter(area, 0.03 * face_h) * (mask > 0.5), 0.05 * face_h)
weight_img = np.clip(weight_img / max(weight_img.max(), 1e-6) * 1.25, 0, 1)


def sample(img, X):
    return map_coordinates(img, [X[:, 1] - 0.5, X[:, 0] - 0.5], order=1, mode="nearest")


def smoothstep(x, lo, hi):
    t = np.clip((x - lo) / (hi - lo), 0, 1)
    return t * t * (3 - 2 * t)


# Subdivide the face so it can hold the detail (linear midpoints; attributes follow).
if a.subdivide > 0:
    for _ in range(a.subdivide):
        wv = sample(weight_img, X) * (seen0 > 0.5)
        fi = np.nonzero(wv[F].min(1) > 0.01)[0]
        attrs = np.concatenate([X, seen0[:, None], nz0[:, None]], 1)
        attrs, F = trimesh.remesh.subdivide(attrs, F, face_index=fi)
        X, seen0, nz0 = attrs[:, :3], attrs[:, 3], attrs[:, 4]
    print(f"subdivided the face: {len(X):,} vertices, {len(F):,} triangles")

# Work in image space: one smooth height change dz(x, y) for the whole face, applied to every
# vertex near the front surface. Moving vertices one by one tears the mesh wherever neighbours
# disagree (one seen, the next hidden), which shows as dark seams along the nose and jaw.
_, zb0 = render_front(X, F, W, H)
front = np.isfinite(zb0)
Hf = np.where(front, zb0, np.nan)                     # the bust's own front height, px


def nanblur(img, sigma):
    ok = np.isfinite(img)
    return gaussian_filter(np.where(ok, img, 0), sigma) / np.maximum(gaussian_filter(ok.astype(float), sigma), 1e-6)


def nanfill(img):
    out = img.copy()
    for sigma in (2, 6, 18, 54):
        out = np.where(np.isfinite(out), out, nanblur(out, sigma))
    return np.nan_to_num(out, nan=np.nanmedian(img))


# Robust fit Hf ≈ s·D + c + tilt over the face (Huber IRLS): SHARP's units → the bust's. The tilt
# terms let the face keep the bust's own angle (which matches the rest of the head) and take only
# SHARP's shape.
core = (weight_img > 0.6) & front & np.isfinite(D)
yy, xx = np.mgrid[0:H, 0:W] / face_h


def design(m):
    return np.stack([D[m], np.ones(m.sum()), xx[m], yy[m]], 1)


A = design(core)
y = Hf[core]
w = np.ones(len(y))
for _ in range(10):
    sw = np.sqrt(w)
    coef, *_ = np.linalg.lstsq(A * sw[:, None], y * sw, rcond=None)
    r = np.abs(A @ coef - y)
    delta = 1.345 * np.median(r) / 0.6745 + 1e-9
    w = np.where(r <= delta, 1, delta / r)
s = coef[0]
print(f"face height {face_h:.0f}px; fit: height = {s:.1f}·depth {coef[1]:+.1f}, tilt {coef[2]:+.1f}·x {coef[3]:+.1f}·y "
      f"(residual median {np.median(r):.2f}px, {np.median(r) / face_h * 100:.1f}% of face)")

T = nanfill(s * D + coef[1] + coef[2] * xx + coef[3] * yy)
Hff = nanfill(Hf)
if a.mode == "replace":
    dz = T - Hff
else:   # swap the bust's features smaller than `scale` for SHARP's, keep its overall shape
    sc = a.scale * face_h
    dz = (T - gaussian_filter(T, sc)) - (Hff - gaussian_filter(Hff, sc))
# Soft cap: they disagree hugely only where one of them is wrong (a hole, an edge).
cap = 0.08 * face_h
dz = cap * np.tanh(dz / cap)
dz = gaussian_filter(dz * weight_img, 1.0) * a.strength

# Vertices well behind the front surface (back of the head) don't take the face's change.
h = X[:, 2]
gap = sample(np.where(front, zb0, -1e9), X) - h
wd = 1 - smoothstep(gap, 0.08 * face_h, 0.3 * face_h)
move = sample(dz, X) * wd
X[:, 2] += move
on_face = sample(weight_img, X) > 0.6
print(f"moved {(np.abs(move) > 0.5).sum():,} vertices; max {np.abs(move).max():.1f}px, "
      f"rms over the face {np.sqrt((move[on_face] ** 2).mean()):.2f}px")

# Recompute visibility from the photo's camera and the normals (as refine_landmarks.py does).
img, zb = render_front(X, F, W, H)
xi = np.clip(X[:, 0].astype(np.int64), 0, W - 1)
yi = np.clip(X[:, 1].astype(np.int64), 0, H - 1)
inside = (X[:, 0] >= 0) & (X[:, 0] < W) & (X[:, 1] >= 0) & (X[:, 1] < H)
seen = (inside & (X[:, 2] >= zb[yi, xi] - 0.012 * H)).astype(np.float32)
posed = trimesh.Trimesh(vertices=np.stack([X[:, 0] / H, -X[:, 1] / H, X[:, 2] / H], 1), faces=F, process=False)
Vout = np.zeros((len(X), 8), np.float32)
Vout[:, 0] = X[:, 0] / W
Vout[:, 1] = X[:, 1] / H
Vout[:, 2] = X[:, 2] / H
Vout[:, 3] = seen
Vout[:, 4:7] = posed.vertex_normals
os.makedirs(os.path.dirname(os.path.abspath(a.dst)), exist_ok=True)
write_bust(a.dst, Vout, F)
print(f"wrote {a.dst}: {seen.mean() * 100:.0f}% seen")

if a.preview_dir:
    os.makedirs(a.preview_dir, exist_ok=True)
    V0, F0 = read_bust(a.src)
    before, _ = render_front(np.stack([V0[:, 0] * W, V0[:, 1] * H, V0[:, 2] * H], 1), F0, W, H)
    pair = np.concatenate([before, img], 1)
    Image.fromarray((pair * 255).astype(np.uint8)).save(os.path.join(a.preview_dir, "front_before_after.png"))
    Image.fromarray((weight_img * 255).astype(np.uint8)).save(os.path.join(a.preview_dir, "face_weight.png"))
    print(f"previews in {a.preview_dir}")
