# AI-World
A low-poly 3D planet where 100 blank-brained AI agents live, evolve and build a civilization from scratch.

**Status: build step 1 — the tiny planet.** No agents yet, just the world they will live on.

![Mountains](docs/mountains.jpg)

## Run it (Kubuntu / Linux)

1. Get **Godot 4.8** (standard version, not .NET) from <https://godotengine.org/download/linux/>.
   Unzip it, right-click the file → Properties → Permissions → tick "Is executable".
2. Get the code:
   ```bash
   git clone https://github.com/StefDesignsStuff/ai-world.git
   ```
3. Open Godot → **Import** → pick `ai-world/project.godot` → **Import & Edit**.
4. Press **F5** (or the ▶ play button top right). The planet takes a few seconds to build.

## Controls

| Key / mouse | What it does |
|---|---|
| Mouse wheel | Zoom from orbit down to the ground |
| Left drag | Drag the planet around |
| Right drag | Turn and tilt the camera |
| W A S D / arrows | Move over the surface (hold Shift = faster) |
| Q / E | Turn left / right |
| Page Up / Down | Tilt |
| R | Make a new random planet (throws away unsaved edits; the seed shows top left) |
| Tab | Edit mode on / off (see "Editing the world") |
| Ctrl+S | Save the planet to `world/planet.world` |
| B | Drop a test boulder where you look (checks gravity) |
| H | Hide / show the text |
| F9 | PC benchmark (takes ~2 minutes, see below). F9 again closes the results, Esc cancels |

## Editing the world

There is ONE planet. First run generates it from the seed; press **Ctrl+S** to save it to
`world/planet.world`. From then on the game loads that file, and you shape it by hand.
Commit the file to git so every change can be undone.

Press **Tab** for edit mode. Hold left mouse to use the tool (a yellow ring shows the brush):

| Key | Tool |
|---|---|
| 1 / 2 | Raise / lower ground |
| 3 | Flatten (to the height under the brush centre) |
| 4 | Smooth |
| 5 | Paint biome (C cycles which one) |
| 6 / 7 | Plant / remove trees, bushes and rocks |
| 8 | River: click a high spot, it flows downhill to the sea or a lake |
| [ / ] | Brush smaller / bigger |
| - / = | Weaker / stronger |

The top-left text says if the world is saved, unsaved, or has unsaved edits.
To start over from the seed, delete `world/planet.world` (or set `use_saved_world=0`).

## Your own Blender models

Drop `pine.glb`, `tree.glb`, `jungle.glb`, `bush.glb`, `rock.glb` or `cactus.glb` (plus
optional `_far` versions) into `models/` and they replace the built-in ones, keeping your
own materials. Export rules (1 unit = 1 m, origin at the base) are in [models/README.md](models/README.md).

## The tuning file

Every number lives in [`tuning.cfg`](tuning.cfg): seed, planet size, gravity, land/water shares,
mountain heights, how many trees per 100 m², camera speeds. Edit it in any text editor
(or inside Godot), save, and run again. Same seed = same planet.

## What's in step 1

- Sphere planet built from a seed, flat-shaded low-poly look.
- Surface shares hit the numbers in `tuning.cfg` exactly (measured by area, shown on screen):
  45% water (25% of it fresh: lakes, inland seas, rivers), 55% land.
- About 45 rivers run downhill from the hills to the sea or lakes, carving little
  canyons, with steps (waterfalls) where the ground drops.
- Rocky snowy peaks stick out well above the pine-covered mountain slopes.
- Climate bands: hot at the equator, cold at the poles and up high.
  Coldest land = frozen poles, highest = mountains (75% cold pine forest, 25% rock with snow),
  hot band = jungle (wet) and desert (dry), temperate band = forest (wet) and grass (dry).
  Land: mountains 30%, forest 23%, grass 23%, jungle 12%, desert 7%, poles 5%.
  Cold temperate forests grow pines; grass looks duller when cold and drier when hot.
- Trees, pines, jungle giants, bushes, rocks and cacti scattered by biome (~72k objects).
  Trees have a trunk, real branches and twigs with leaf clumps; they swap to a cheap
  model beyond 400 m.
- Gravity pulls toward the planet centre (Jolt physics); the ground has collision.
- Overview camera from orbit to ground level.

Planet size: 1200 m radius (7.5 km around) by default; it builds in small steps with a
progress line, so the game never freezes. Not yet (later steps): day/night, weather,
the player body, agents.

## PC benchmark (F9)

Press F9 in game and wait ~2 minutes (live progress shows on screen, Esc cancels). It drops 100 → 4000 lumpy boulders at once and
measures FPS and physics time, then builds 2x and 4x bigger planets and measures build time
and FPS. The results show on screen, are copied to your clipboard and saved to
`~/.local/share/godot/app_userdata/AI World/benchmark.txt`, and printed line by line in
Godot's Output panel. Paste them in the chat. Close other games first for honest numbers.

## Project layout

```
main.gd / main.tscn        sets up the world, camera, HUD
tuning.cfg                 all the numbers
core/tuning.gd             reads tuning.cfg
planet/planet.gd           planet generator + gravity (Planet.gravity_at(pos))
planet/props.gd            low-poly tree/rock/bush meshes (built in code, or from models/)
planet/world_editor.gd     the Tab edit mode
world/planet.world         the saved planet (after Ctrl+S)
models/                    your Blender models (optional)
camera/overview_camera.gd  the free camera
debug/benchmark.gd         the F9 benchmark
tests/smoke_test.gd        automatic check (see below)
```

## Automatic check

```bash
godot --headless --path . --fixed-fps 60 --script res://tests/smoke_test.gd
```
Prints PASS/FAIL for the land/water shares, prop scattering and dropped boulders landing.
