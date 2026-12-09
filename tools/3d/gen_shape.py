"""Image -> 3D shape with Hunyuan3D-2mini on Apple Silicon (MPS).

usage: python gen_shape.py <cutout_rgba.png> <out.obj> [steps] [octree] [seed] [model]
"""
import os
import sys
import time

os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "Hunyuan3D-2"))

import torch  # noqa: E402
from PIL import Image  # noqa: E402
from hy3dgen.shapegen import Hunyuan3DDiTFlowMatchingPipeline  # noqa: E402

inp, out = sys.argv[1], sys.argv[2]
steps = int(sys.argv[3]) if len(sys.argv) > 3 else 30
octree = int(sys.argv[4]) if len(sys.argv) > 4 else 320
seed = int(sys.argv[5]) if len(sys.argv) > 5 else 1234
sub = sys.argv[6] if len(sys.argv) > 6 else "hunyuan3d-dit-v2-mini"

device = "mps" if torch.backends.mps.is_available() else "cpu"
dtype = torch.float16 if device == "mps" else torch.float32
t0 = time.time()
pipe = Hunyuan3DDiTFlowMatchingPipeline.from_pretrained(
    "tencent/Hunyuan3D-2mini", subfolder=sub, use_safetensors=True, device=device, dtype=dtype)
print(f"loaded {sub} on {device} in {time.time() - t0:.1f}s", flush=True)

image = Image.open(inp).convert("RGBA")
t1 = time.time()
mesh = pipe(image=image, num_inference_steps=steps, octree_resolution=octree, num_chunks=20000,
            generator=torch.Generator(device="cpu").manual_seed(seed), output_type="trimesh")[0]
print(f"generated in {time.time() - t1:.1f}s: {len(mesh.vertices)} verts, {len(mesh.faces)} faces", flush=True)
mesh.export(out)
print("wrote", out)
