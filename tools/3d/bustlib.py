"""Shared helpers: read/write .bust files and render a posed mesh's front view."""
import struct

import numpy as np
import trimesh


def read_bust(path):
    with open(path, "rb") as f:
        assert f.read(4) == b"MBST"
        ver, nv, nt = struct.unpack("<III", f.read(12))
        V = np.frombuffer(f.read(nv * 32), dtype=np.float32).reshape(nv, 8).copy()
        F = np.frombuffer(f.read(nt * 12), dtype=np.uint32).reshape(nt, 3).copy()
    return V, F


def write_bust(path, V, F):
    with open(path, "wb") as f:
        f.write(b"MBST")
        f.write(struct.pack("<III", 1, len(V), len(F)))
        f.write(np.ascontiguousarray(V, dtype=np.float32).tobytes())
        f.write(np.ascontiguousarray(F, dtype=np.uint32).tobytes())


def render_front(Xpx, F, W, H, samples=6_000_000, light=(-0.35, 0.45, 0.82)):
    """Shaded orthographic front view of a mesh given in photo pixels (x right, y down, z toward viewer).
    Returns (gray image 0..1, zbuffer in px, -inf where empty)."""
    m = trimesh.Trimesh(vertices=Xpx * np.array([1, -1, 1]), faces=F, process=False)  # y up for normals
    pts, fi = trimesh.sample.sample_surface(m, samples, seed=3)
    n = m.face_normals[fi]
    L = np.array(light) / np.linalg.norm(light)
    shade = np.clip(0.15 + 0.85 * np.clip(n @ L, 0, 1), 0, 1)
    X = pts[:, 0].astype(np.int64)
    Y = (-pts[:, 1]).astype(np.int64)
    Z = pts[:, 2]
    ok = (X >= 0) & (X < W) & (Y >= 0) & (Y < H)
    X, Y, Z, shade = X[ok], Y[ok], Z[ok], shade[ok]
    zb = np.full((H, W), -np.inf)
    np.maximum.at(zb, (Y, X), Z)
    front = Z >= zb[Y, X] - 0.5
    img = np.zeros((H, W))
    img[Y[front], X[front]] = shade[front]
    # Fill pinholes left by sampling.
    from scipy.ndimage import grey_closing
    img = np.where(np.isfinite(zb), grey_closing(img, size=(3, 3)), 0)
    return img, zb
