"""Fit a generated bust mesh onto Marble's photo crop and export it for the wallpaper.

usage: python align_mesh.py <mesh.obj> <relief_dir> <out.bust> [preview_dir]

relief_dir is the output of `Marble --dump-relief <photo> <dir>` (mask.png, depth.png).
The mesh is posed so that, seen straight on, its silhouette matches the photo's cut-out;
each vertex then gets photo coordinates (u, v), a depth in image-height units, a normal,
and whether the photo actually saw it (visible from the front, not hidden behind itself).

.bust layout (little endian): b"MBST", u32 version=1, u32 vertexCount, u32 triangleCount,
vertexCount × 8 float32 (u, v, z, seen, nx, ny, nz, 0), triangleCount × 3 uint32.
Normals: x right, y up, z toward the viewer.
"""
import os
import struct
import sys

import numpy as np
import trimesh
from PIL import Image
from skimage.morphology import closing as binary_closing, disk

mesh_path, relief_dir, out_path = sys.argv[1:4]
prev_dir = sys.argv[4] if len(sys.argv) > 4 else None

mask = np.asarray(Image.open(os.path.join(relief_dir, "mask.png")).convert("L"), dtype=np.float32) / 255.0
H, W = mask.shape
M = mask > 0.5
depth_ref = np.asarray(Image.open(os.path.join(relief_dir, "depth.png")).convert("L"), dtype=np.float32) / 255.0

mesh = trimesh.load(mesh_path, process=False, force="mesh")
print(f"mesh: {len(mesh.vertices)} verts, {len(mesh.faces)} faces")
pts, _ = trimesh.sample.sample_surface(mesh, 1_500_000, seed=1)


def rot(up, yaw_deg, pitch_deg=0.0):
    """Rotation taking the mesh's up axis to +y, then turning about y, then tilting about x."""
    if up == "y":
        A = np.eye(3)
    else:  # z-up → y-up
        A = np.array([[1, 0, 0], [0, 0, 1], [0, -1, 0]], dtype=np.float64)
    a = np.radians(yaw_deg)
    Ry = np.array([[np.cos(a), 0, np.sin(a)], [0, 1, 0], [-np.sin(a), 0, np.cos(a)]])
    b = np.radians(pitch_deg)
    Rx = np.array([[1, 0, 0], [0, np.cos(b), -np.sin(b)], [0, np.sin(b), np.cos(b)]])
    return Rx @ Ry @ A


def splat(P, s, tx, ty, w, h, scale=1.0):
    """Orthographic front view: silhouette + nearest depth (z toward viewer)."""
    X = ((P[:, 0] * s + tx) * scale).astype(np.int64)
    Y = ((-P[:, 1] * s + ty) * scale).astype(np.int64)
    ok = (X >= 0) & (X < w) & (Y >= 0) & (Y < h)
    occ = np.zeros((h, w), dtype=bool)
    occ[Y[ok], X[ok]] = True
    zb = np.full((h, w), -np.inf, dtype=np.float32)
    np.maximum.at(zb, (Y[ok], X[ok]), (P[ok, 2] * s * scale).astype(np.float32))
    return occ, zb


def iou(a, b):
    return (a & b).sum() / max(1, (a | b).sum())


def fit(P, w, h, m, stages=((0.06, 0.03), (0.02, 0.01), (0.007, 0.004))):
    """Scale/translate so the projected head width + top match the mask, then refine IoU."""
    ys, xs = np.nonzero(m)
    top = ys.min()
    band = ys < top + 0.35 * (ys.max() - top)
    hl, hr = xs[band].min(), xs[band].max()
    py = P[:, 1]
    ptop = py.max()
    # Same fraction of the mesh height as the band is of the mask's visible height.
    head = py > ptop - 0.35 * (ys.max() - top) / max(1, hr - hl) * (P[:, 0].max() - P[:, 0].min())
    px_l, px_r = P[head, 0].min(), P[head, 0].max()
    s = (hr - hl) / max(px_r - px_l, 1e-6)
    tx = hl - px_l * s
    ty = top + ptop * s
    best = (iou(splat(P, s, tx, ty, w, h)[0], m), s, tx, ty)
    for step_s, step_t in stages:
        improved = True
        while improved:
            improved = False
            _, s0, tx0, ty0 = best
            for ds in (-step_s, 0, step_s):
                for dx in (-step_t, 0, step_t):
                    for dy in (-step_t, 0, step_t):
                        s1 = s0 * (1 + ds)
                        cand = (s1, tx0 + dx * h, ty0 + dy * h)
                        sc = iou(splat(P, *cand, w, h)[0], m)
                        if sc > best[0] + 1e-5:
                            best = (sc, *cand)
                            improved = True
    return best


q = 0.25
wq, hq = int(W * q), int(H * q)
mq = np.asarray(Image.fromarray((M * 255).astype(np.uint8)).resize((wq, hq), Image.BILINEAR)) > 127
dref = np.asarray(Image.fromarray((depth_ref * 255).astype(np.uint8)).resize((wq, hq))) / 255.0


def score(P, stages):
    sc, s, tx, ty = fit(P, wq, hq, mq, stages)
    occ, zb = splat(P, s, tx, ty, wq, hq)
    both = occ & mq & np.isfinite(zb)
    corr = np.corrcoef(zb[both], dref[both])[0, 1] if both.sum() > 50 else 0.0
    return sc + 0.15 * corr, sc, corr


# Coarse search: both up axes, yaw every 15 degrees (sparse points, quick fit).
coarse = pts[:: 25]
results = []
for up in ("y", "z"):
    for yaw in range(0, 360, 15):
        tot, sc, corr = score(coarse @ rot(up, yaw).T, ((0.05, 0.03),))
        results.append((tot, sc, corr, up, yaw, 0.0))
results.sort(reverse=True)
print("coarse best:", ", ".join(f"{r[3]}/{r[4]}° IoU {r[1]:.3f} corr {r[2]:+.2f}" for r in results[:4]))

# Fine search around the best few: yaw ±12° in 3° steps, pitch -12…+12°.
fine = pts[:: 8]
cands = []
for _, _, _, up, yaw0, _ in results[:3]:
    for dyaw in range(-12, 13, 3):
        for pitch in (-12, -6, 0, 6, 12):
            tot, sc, corr = score(fine @ rot(up, yaw0 + dyaw, pitch).T, ((0.05, 0.03), (0.02, 0.01)))
            cands.append((tot, sc, corr, up, yaw0 + dyaw, pitch))
cands.sort(reverse=True)
_, sc, corr, up, yaw, pitch = cands[0]
for dyaw in (-2, -1, 1, 2):
    for dp in (-3, 0, 3):
        tot, sc2, corr2 = score(fine @ rot(up, yaw + dyaw, pitch + dp).T, ((0.05, 0.03), (0.02, 0.01)))
        if tot > cands[0][0]:
            cands[0] = (tot, sc2, corr2, up, yaw + dyaw, pitch + dp)
_, sc, corr, up, yaw, pitch = cands[0]
print(f"chosen: up {up}, yaw {yaw}°, pitch {pitch}° (IoU {sc:.3f}, depth corr {corr:+.2f})")

# Full-res refinement.
R = rot(up, yaw, pitch)
P = pts @ R.T
sc, s, tx, ty = fit(P, W, H, M)
print(f"full-res IoU {sc:.3f}, scale {s:.1f} px/unit")
occ, zb = splat(P, s, tx, ty, W, H)
occ = binary_closing(occ, disk(2))

V = np.asarray(mesh.vertices, dtype=np.float64) @ R.T
X = V[:, 0] * s + tx
Y = -V[:, 1] * s + ty
Zpx = V[:, 2] * s
u, v = X / W, Y / H
zh = Zpx / H

# Visible from the photo's camera: in frame, and not behind the nearest surface there.
xi = np.clip(X.astype(np.int64), 0, W - 1)
yi = np.clip(Y.astype(np.int64), 0, H - 1)
inside = (X >= 0) & (X < W) & (Y >= 0) & (Y < H)
front = zb[yi, xi]
tol = 0.012 * H
seen = (inside & (Zpx >= front - tol)).astype(np.float32)

# Pivot depth: head centre (front/back midpoint of vertices above the neck line).
head_rows = v < np.percentile(v[v > 0], 45)
z_mid = 0.5 * (zh[head_rows].max() + zh[head_rows].min())
zh = zh - z_mid

# Normals in Marble's model space (x right, y up, z out) after the same pose.
posed = trimesh.Trimesh(vertices=np.stack([u * (W / H), -v, zh], axis=1), faces=mesh.faces, process=False)
N = posed.vertex_normals

verts = np.zeros((len(V), 8), dtype=np.float32)
verts[:, 0], verts[:, 1], verts[:, 2], verts[:, 3] = u, v, zh, seen
verts[:, 4:7] = N
faces = np.asarray(mesh.faces, dtype=np.uint32)
with open(out_path, "wb") as f:
    f.write(b"MBST")
    f.write(struct.pack("<III", 1, len(verts), len(faces)))
    f.write(verts.tobytes())
    f.write(faces.tobytes())
print(f"wrote {out_path}: {len(verts)} verts, {len(faces)} tris, {seen.mean() * 100:.0f}% seen by the photo, "
      f"depth span {zh.min():.3f}…{zh.max():.3f} (image heights)")

if prev_dir:
    os.makedirs(prev_dir, exist_ok=True)
    ov = np.zeros((H, W, 3), dtype=np.uint8)
    ov[..., 0] = (M & ~occ) * 255          # photo only: red
    ov[..., 1] = (M & occ) * 200           # both: green
    ov[..., 2] = (occ & ~M) * 255          # mesh only: blue
    Image.fromarray(ov).save(os.path.join(prev_dir, "silhouette_fit.png"))
    zf = np.where(np.isfinite(zb), zb, np.nan)
    lo, hi = np.nanpercentile(zf, 2), np.nanpercentile(zf, 98)
    dimg = np.nan_to_num((zf - lo) / max(hi - lo, 1e-6), nan=0).clip(0, 1)
    Image.fromarray((dimg * 255).astype(np.uint8)).save(os.path.join(prev_dir, "front_depth.png"))
    print("previews in", prev_dir)
