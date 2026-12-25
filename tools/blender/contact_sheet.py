"""Renders the contact sheets: every plant in every season, with its triangle counts."""
import math
import os
import tempfile

import bpy
from mathutils import Vector
from PIL import Image, ImageDraw, ImageFont

from plant_kit import LOOKS
from plant_species import GROUPS

CELL, TALL = 6.0, 6.6      # metres per cell; bigger plants are shown smaller
PX = 230                   # pixels per cell
ROW_PX = int(PX * 7.6 / CELL)
TITLES = {"leafy": "Leafy trees", "pine": "Pine trees", "jungle": "Jungle trees", "bush": "Bushes"}


def setup():
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    sc.cycles.samples = 24
    sc.cycles.use_denoising = False
    sc.cycles.max_bounces = 3
    sc.view_settings.view_transform = "Standard"
    sc.render.image_settings.file_format = "PNG"
    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy, sun.data.angle = 2.5, 0.03
    sun.rotation_euler = (math.radians(48), 0, math.radians(38))
    sc.collection.objects.link(sun)
    world = bpy.data.worlds.new("World")
    world.use_nodes = True
    bg = next(n for n in world.node_tree.nodes if n.type == "BACKGROUND")
    bg.inputs[0].default_value = (0.62, 0.74, 0.9, 1)
    bg.inputs[1].default_value = 0.65
    sc.world = world
    me = bpy.data.meshes.new("Ground")
    me.from_pydata([(-300, -300, 0), (300, -300, 0), (300, 300, 0), (-300, 300, 0)], [], [(0, 1, 2, 3)])
    mat = bpy.data.materials.new("Ground")
    mat.use_nodes = True
    next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"].default_value = (0.5, 0.56, 0.64, 1)
    me.materials.append(mat)
    sc.collection.objects.link(bpy.data.objects.new("Ground", me))
    cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam"))
    cam.data.type = "ORTHO"
    sc.collection.objects.link(cam)
    sc.camera = cam
    return sc, cam


def render(made, info, path):
    """One picture per plant type: FILE_leafy.jpg, FILE_pine.jpg, ..."""
    sc, cam = setup()
    font = lambda n: ImageFont.truetype(next(f for f in (
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
        "DejaVuSans-Bold.ttf") if os.path.exists(f) or "/" not in f), n)
    for obs in made.values():
        for ob in obs:
            ob.hide_render = True
    tmp = tempfile.mkdtemp()
    for group in GROUPS:
        names = [n for n in GROUPS[group] if n in made]
        if not names:
            continue
        looks = LOOKS[:4] if group == "jungle" else LOOKS
        rows = [(k, k) for k in looks] + ([] if group == "bush" else [("summer_far", "far away")])
        left, head = 120, 118
        out = Image.new("RGB", (left + PX * len(names), head + ROW_PX * len(rows)), "#e9eef4")
        draw = ImageDraw.Draw(out)
        draw.text((16, 12), TITLES[group], fill="#1d2b3a", font=font(30))
        for i, n in enumerate(names):
            t = info[n]["triangles"]
            x = left + PX * i + PX // 2
            draw.text((x, 66), n.replace("_", " "), fill="#1d2b3a", font=font(18), anchor="mm")
            sub = f"{info[n]['height_m']:g} m, {t['summer']} tris" + (f", far {t['summer_far']}" if "summer_far" in t else "")
            draw.text((x, 92), sub, fill="#54677a", font=font(13), anchor="mm")
        size = 1.45 if group == "bush" else 6.0
        for r, (key, label) in enumerate(rows):
            shown = []
            for i, n in enumerate(names):
                ob = next(o for o in made[n] if o.name == f"{n}_{key}")
                wide = max(max(abs(v.co.x), abs(v.co.y)) for v in made[n][0].data.vertices) * 2
                k = min(5.4 / wide, TALL / info[n]["height_m"], CELL / size)
                ob.scale = (k, k, k)
                ob.location = ((i - (len(names) - 1) / 2) * CELL, 0, 0)
                ob.rotation_euler = (0, 0, 0.5)
                ob.hide_render = False
                shown.append(ob)
            tilt = math.radians(14)
            cam.rotation_euler = (math.pi / 2 - tilt, 0, 0)
            cam.location = Vector((0, 0, 2.95)) + Vector((0, -math.cos(tilt), math.sin(tilt))) * 60
            cam.data.ortho_scale = max(CELL * len(names), 7.6)
            sc.render.resolution_x, sc.render.resolution_y = PX * len(names), ROW_PX
            sc.render.filepath = os.path.join(tmp, f"{group}_{key}.png")
            bpy.ops.render.render(write_still=True)
            with Image.open(sc.render.filepath) as im:
                out.paste(im.convert("RGB"), (left, head + ROW_PX * r))
            draw.text((left // 2, head + ROW_PX * r + ROW_PX // 2), label, fill="#1d2b3a", font=font(18), anchor="mm")
            for ob in shown:
                ob.hide_render = True
        base, ext = os.path.splitext(path)
        out.save(f"{base}_{group}{ext}", quality=90)
