# Blender models

Drop a model here and it replaces the built-in (code-made) one. No code changes.

| File name | Replaces |
|---|---|
| `pine.glb` / `pine_far.glb` | pine tree (cold forests, mountains) / its far-away version |
| `tree.glb` / `tree_far.glb` | leafy tree (forests, grass) |
| `jungle.glb` / `jungle_far.glb` | jungle tree |
| `bush.glb` | berry bush, without the berries (the game hangs those on it, about 0.7 m up) |
| `rock.glb` | scattered rock |
| `cactus.glb` | cactus |
| `fungus.glb` / `fungus_far.glb` | giant fungus (fungi plateaus); pale colours, the game tints them |
| `coral.glb` | coral clump (shallow sea); light colours, the game tints them |
| `kelp.glb` | kelp, about 4 m tall (scaled to the water depth) |
| `emergent.glb` | rainforest giant, about 19 m, wide flat crown, buttress roots |
| `fern.glb` | big rainforest fern, about 1 m |
| `log.glb` | fallen log, 4 m long, lying along X |
| `spruce.glb` | taiga spruce, about 9.5 m, narrow and dark |
| `birch.glb` | birch, about 7.5 m, pale trunk (not darkened by the Hestia tint) |
| `moss.glb` | moss hummock, about 1.8 m wide, 0.35 m high |

The `_far` versions are drawn beyond 300 m. Keep them very simple (under ~50 triangles),
because there are tens of thousands of them. If you only make the near one, the built-in
far one is still used.

## Exporting from Blender

1. **Scale:** 1 Blender unit = 1 metre. A tree should be about 5–9 m tall, a bush about 1 m.
   (Our agents will be about 1.7 m tall.)
2. **Origin at the base:** put the object origin where the trunk touches the ground
   (Object → Set Origin → Origin to 3D Cursor, with the cursor at the bottom).
3. **Up is +Z in Blender.** The glTF exporter turns it into Godot's +Y up for you.
4. **Apply transforms:** select the object → Ctrl+A → All Transforms.
5. **Low poly:** flat shading looks best (right-click → Shade Flat). Colours can be
   materials or vertex colours, both work.
6. **Export:** File → Export → glTF 2.0. Format: *glTF Binary (.glb)*. Tick
   *Apply Modifiers*. Save it in this folder with a name from the table.
7. Run the game. The Output panel says `Using Blender model res://models/pine.glb`.
   Press R to rebuild the planet if it was already running.

Leaves made of single flat planes: in the material, leave *Backface Culling* unticked
(the default), and Godot will draw both sides.

`.blend` files also work directly if Godot knows where Blender is
(Editor → Editor Settings → FileSystem → Import → Blender path), but `.glb` is simpler.
