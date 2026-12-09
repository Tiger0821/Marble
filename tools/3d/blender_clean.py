"""Blender (headless) cleanup + turntable preview for a generated bust.

usage: Blender -b -P blender_clean.py -- <in.obj> <out.obj> <preview_dir> [target_faces]
"""
import math
import os
import sys

import bpy
import bmesh

argv = sys.argv[sys.argv.index("--") + 1:]
src, dst, prev = argv[0], argv[1], argv[2]
target = int(argv[3]) if len(argv) > 3 else 160000
os.makedirs(prev, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.wm.obj_import(filepath=src)
obj = bpy.context.selected_objects[0]
bpy.context.view_layer.objects.active = obj

# Keep only the largest connected piece (generators leave floating crumbs).
me = obj.data
bm = bmesh.new()
bm.from_mesh(me)
bm.verts.ensure_lookup_table()
seen, parts = set(), []
for v in bm.verts:
    if v.index in seen:
        continue
    stack, part = [v], []
    seen.add(v.index)
    while stack:
        cur = stack.pop()
        part.append(cur)
        for e in cur.link_edges:
            o = e.other_vert(cur)
            if o.index not in seen:
                seen.add(o.index)
                stack.append(o)
    parts.append(part)
parts.sort(key=len, reverse=True)
for part in parts[1:]:
    bmesh.ops.delete(bm, geom=part, context="VERTS")
bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
holes = bmesh.ops.holes_fill(bm, edges=bm.edges, sides=0)
bm.to_mesh(me)
bm.free()
print(f"kept 1 of {len(parts)} pieces, filled {len(holes.get('faces', []))} holes")

# Light smoothing to remove marching-cubes terracing, then decimate.
sm = obj.modifiers.new("smooth", "CORRECTIVE_SMOOTH")
sm.iterations = 4
sm.factor = 0.5
sm.use_only_smooth = True
bpy.ops.object.modifier_apply(modifier="smooth")
faces = len(obj.data.polygons)
if faces > target:
    dec = obj.modifiers.new("dec", "DECIMATE")
    dec.ratio = target / faces
    bpy.ops.object.modifier_apply(modifier="dec")
bpy.ops.object.shade_smooth()
print(f"faces {faces} -> {len(obj.data.polygons)}")

bpy.ops.wm.obj_export(filepath=dst, export_selected_objects=True, export_materials=False,
                      export_uv=False, export_normals=True)
print("wrote", dst)

# Turntable preview (Workbench, studio light) so the shape can be judged quickly.
scene = bpy.context.scene
scene.render.engine = "BLENDER_WORKBENCH"
scene.display.shading.light = "STUDIO"
scene.display.shading.color_type = "SINGLE"
scene.display.shading.single_color = (0.8, 0.8, 0.8)
scene.render.resolution_x = 480
scene.render.resolution_y = 480
scene.render.film_transparent = False
scene.world = bpy.data.worlds.new("w")
cam_data = bpy.data.cameras.new("cam")
cam_data.type = "ORTHO"
cam = bpy.data.objects.new("cam", cam_data)
scene.collection.objects.link(cam)
scene.camera = cam
co = [obj.matrix_world @ v.co for v in obj.data.vertices]
lo = [min(c[i] for c in co) for i in range(3)]
hi = [max(c[i] for c in co) for i in range(3)]
center = [(a + b) / 2 for a, b in zip(lo, hi)]
size = max(b - a for a, b in zip(lo, hi))
cam_data.ortho_scale = size * 1.15
for i, ang in enumerate(range(0, 360, 45)):
    # Views around the vertical axis of the OBJ import (Blender Z up after import).
    r = size * 3
    a = math.radians(ang)
    cam.location = (center[0] + r * math.sin(a), center[1] - r * math.cos(a), center[2])
    cam.rotation_euler = (math.radians(90), 0, a)
    scene.render.filepath = os.path.join(prev, f"view_{ang:03d}.png")
    bpy.ops.render.render(write_still=True)
print("previews in", prev)
