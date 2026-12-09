"""Warp a fitted bust so its facial features sit exactly under the photo's.

usage: python refine_landmarks.py <in.bust> <relief_dir> <out.bust> [preview_dir] [iterations]

The silhouette fit pins the outline, but the generated face can be shorter, longer or shifted
inside it (e.g. the chin higher than the real one), which paints photo skin onto the wrong
surfaces and smears when the head turns. Vision face landmarks are found on the photo and on a
shaded front render of the mesh; a smooth thin-plate warp of the image-plane position moves the
mesh's face onto the photo's, held fixed along the silhouette so the rest view is unchanged.
"""
import json
import os
import subprocess
import sys

import numpy as np
import trimesh
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt, gaussian_filter

from bustlib import read_bust, render_front, write_bust

here = os.path.dirname(os.path.abspath(__file__))
src, relief_dir, dst = sys.argv[1:4]
prev = sys.argv[4] if len(sys.argv) > 4 else None
iters = int(sys.argv[5]) if len(sys.argv) > 5 else 3
if prev:
    os.makedirs(prev, exist_ok=True)

lum_path = os.path.join(relief_dir, "lum.png")
W, H = Image.open(lum_path).size
mask = np.asarray(Image.open(os.path.join(relief_dir, "mask.png")).convert("L")) > 127
V, F = read_bust(src)
X = np.stack([V[:, 0] * W, V[:, 1] * H, V[:, 2] * H], 1).astype(np.float64)   # photo px, z toward viewer


def landmarks(paths):
    out = subprocess.run([os.path.join(here, "landmarks"), *paths], capture_output=True, text=True).stdout
    d = json.loads(out)
    return [np.array(d[p]["points"]) if d.get(p) else None for p in paths]


P, = landmarks([lum_path])
assert P is not None, "no face found in the photo"
face_h = P[:, 1].max() - P[:, 1].min()

# Movement fades out toward the silhouette (never more than half the distance to it), so the
# outline, and with it the rest view, stays put and the warp can't fold. The frame's bottom edge
# is not an outline: the bust is just cut there.
padded = np.concatenate([mask, np.ones((40, W), dtype=bool)], 0)
edge_dist = gaussian_filter(distance_transform_edt(padded), 12)[:H]


def fit_affine(src_pts, dst_pts, delta):
    """Least-squares affine src→dst with Huber reweighting (landmarks on a sculpt are noisy)."""
    A1 = np.concatenate([src_pts, np.ones((len(src_pts), 1))], 1)
    w = np.ones(len(src_pts))
    for _ in range(8):
        sw = np.sqrt(w)[:, None]
        T, *_ = np.linalg.lstsq(A1 * sw, dst_pts * sw, rcond=None)
        r = np.linalg.norm(A1 @ T - dst_pts, axis=1)
        w = np.where(r <= delta, 1.0, delta / np.maximum(r, 1e-9))
    return T


for it in range(iters):
    M = None
    for li, light in enumerate([(-0.35, 0.45, 0.82), (0.0, 0.25, 1.0), (0.35, 0.45, 0.82)]):
        img, zb = render_front(X, F, W, H, light=light)
        fpath = os.path.join(prev or "/tmp", f"front_{it}{'abc'[li]}.png")
        Image.fromarray((img * 255).astype(np.uint8)).save(fpath)
        M, = landmarks([fpath])
        if M is not None:
            break
    if M is None:
        print(f"iteration {it}: no face found on the mesh render, stopping")
        break
    D = P - M
    rms = np.sqrt((D ** 2).sum(1).mean())
    print(f"iteration {it}: landmark rms {rms:.1f}px ({rms / face_h * 100:.1f}% of face height), "
          f"mean dx {D[:, 0].mean():+.1f} dy {D[:, 1].mean():+.1f}")
    if prev:
        im = Image.open(lum_path).convert("RGB")
        dr = ImageDraw.Draw(im)
        for (px, py), (mx, my) in zip(P, M):
            dr.line([mx, my, px, py], fill=(255, 255, 0))
            dr.ellipse([px - 2, py - 2, px + 2, py + 2], fill=(0, 255, 0))
            dr.ellipse([mx - 2, my - 2, mx + 2, my + 2], fill=(255, 0, 0))
        im.save(os.path.join(prev, f"landmarks_{it}.png"))
    if it == iters - 1 or rms < 0.012 * face_h:
        break
    T = fit_affine(M, P, 0.03 * face_h)
    xy1 = np.concatenate([X[:, :2], np.ones((len(X), 1))], 1)
    d = xy1 @ T - X[:, :2]
    xi = np.clip(X[:, 0].astype(np.int64), 0, W - 1)
    yi = np.clip(X[:, 1].astype(np.int64), 0, H - 1)
    room = 0.45 * edge_dist[yi, xi]
    n = np.linalg.norm(d, axis=1)
    # Soft limit (≈1 when there's plenty of room, → room/|d| near the outline): no kink, no crease.
    d *= (np.tanh(room / np.maximum(n, 1e-9)) * np.maximum(n, 1e-9) / np.maximum(n, 1e-9))[:, None]
    print(f"   affine: scale x {np.linalg.norm(T[0]):.3f} y {np.linalg.norm(T[1]):.3f}, shift {T[2, 0]:+.1f},{T[2, 1]:+.1f}; "
          f"max move {np.abs(d).max():.1f}px")
    X[:, :2] += d

# Recompute visibility from the photo's camera and the normals.
img, zb = render_front(X, F, W, H)
xi = np.clip(X[:, 0].astype(np.int64), 0, W - 1)
yi = np.clip(X[:, 1].astype(np.int64), 0, H - 1)
inside = (X[:, 0] >= 0) & (X[:, 0] < W) & (X[:, 1] >= 0) & (X[:, 1] < H)
seen = (inside & (X[:, 2] >= zb[yi, xi] - 0.012 * H)).astype(np.float32)
posed = trimesh.Trimesh(vertices=np.stack([X[:, 0] / H, -X[:, 1] / H, X[:, 2] / H], 1), faces=F, process=False)
out = V.copy()
out[:, 0] = X[:, 0] / W
out[:, 1] = X[:, 1] / H
out[:, 2] = X[:, 2] / H
out[:, 3] = seen
out[:, 4:7] = posed.vertex_normals
write_bust(dst, out, F)
moved = np.linalg.norm(X[:, :2] - np.stack([V[:, 0] * W, V[:, 1] * H], 1), axis=1)
print(f"wrote {dst}: max move {moved.max():.1f}px, {seen.mean() * 100:.0f}% seen")
