"""Builds every tree and bush in every season and saves them for the game.

    pip install bpy                                  (or run it inside Blender, see the README)
    python tools/blender/build_plants.py             all models
    python tools/blender/build_plants.py oak pine    only these
Add --sheet=FILE.jpg to also render the contact sheets, and --blend=FILE.blend for one
Blender file with everything side by side.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402

from plant_kit import LOOKS, to_object  # noqa: E402
from plant_species import GROUPS  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "models", "plants")
MOST = {"tree": 400, "bush": 100, "far": 30}


def looks_of(group):
    """It never snows in the jungle."""
    return LOOKS[:4] if group == "jungle" else LOOKS


def export(objects, path):
    bpy.ops.object.select_all(action="DESELECT")
    for ob in objects:
        ob.select_set(True)
    bpy.context.view_layer.objects.active = objects[0]
    bpy.ops.export_scene.gltf(filepath=path, export_format="GLB", use_selection=True, export_yup=True,
                              export_vertex_color="ACTIVE", export_all_vertex_colors=False, export_texcoords=False,
                              export_animations=False, export_extras=False)


def main(args):
    only = [a for a in args if not a.startswith("--")]
    blend = next((a.split("=", 1)[1] for a in args if a.startswith("--blend=")), "")
    sheet = next((a.split("=", 1)[1] for a in args if a.startswith("--sheet=")), "")
    bpy.ops.wm.read_factory_settings(use_empty=True)
    info, made, too_big = {}, {}, []
    for group, species in GROUPS.items():
        for name, (build, colours) in species.items():
            if only and name not in only:
                continue
            plant = build()
            far = None if group == "bush" else plant.make_far()
            obs = []
            for look in looks_of(group):
                obs.append(to_object(plant, look, colours, f"{name}_{look}"))
                if far:
                    obs.append(to_object(far, look, colours, f"{name}_{look}_far"))
            for ob in obs:
                bpy.context.scene.collection.objects.link(ob)
            os.makedirs(os.path.join(OUT, group), exist_ok=True)
            export(obs, os.path.join(OUT, group, name + ".glb"))
            tris = {ob.name[len(name) + 1:]: ob["triangles"] for ob in obs}
            for key, n in tris.items():
                limit = MOST["far" if key.endswith("_far") else "bush" if group == "bush" else "tree"]
                if n > limit:
                    too_big.append(f"{name} {key}: {n} triangles, the limit is {limit}")
            info[name] = {"type": group, "height_m": round(max(v.co.z for v in obs[0].data.vertices), 1), "triangles": tris}
            made[name] = obs
            print(f"{group:7}{name:13}{info[name]['height_m']:5} m ", tris)
    if not only:
        with open(os.path.join(OUT, "plants.json"), "w") as f:
            json.dump(info, f, indent="\t")
            f.write("\n")
    if blend:       # all plants next to each other, one row per season
        for i, (name, obs) in enumerate(made.items()):
            for ob in obs:
                key = ob.name[len(name) + 1:]
                row = LOOKS.index(key.removesuffix("_far")) + (6 if key.endswith("_far") else 0)
                ob.location = (i * 8, -row * 10, 0)
        bpy.ops.wm.save_as_mainfile(filepath=os.path.abspath(blend), compress=True)
    if sheet:
        import contact_sheet
        contact_sheet.render(made, info, sheet)
    for line in too_big:
        print("TOO MANY TRIANGLES", line)
    return 1 if too_big else 0


if __name__ == "__main__":
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
    sys.exit(main(argv))
