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
| R | Make a new random planet (the seed shows top left) |
| B | Drop a test boulder where you look (checks gravity) |
| H | Hide / show the text |

## The tuning file

Every number lives in [`tuning.cfg`](tuning.cfg): seed, planet size, gravity, land/water shares,
mountain heights, how many trees per 100 m², camera speeds. Edit it in any text editor
(or inside Godot), save, and run again. Same seed = same planet.

## What's in step 1

- Sphere planet built from a seed, flat-shaded low-poly look.
- Surface shares hit the design exactly (measured by area, shown on screen):
  60% water (30% of it fresh, 70% salty ocean), 40% land.
  Land: 30% forest, 30% mountains (75% cold pine forest, 25% bare rock with snow caps),
  30% flat grass with berry bushes, 10% frozen poles + deserts.
- Trees, pines, bushes, rocks and cacti scattered by biome (~43k objects).
- Gravity pulls toward the planet centre (Jolt physics); the ground has collision.
- Overview camera from orbit to ground level.

Not yet (later steps): full 150 km size (needs chunked terrain), rivers and waterfalls,
day/night, weather, the player body, agents.

## Project layout

```
main.gd / main.tscn        sets up the world, camera, HUD
tuning.cfg                 all the numbers
core/tuning.gd             reads tuning.cfg
planet/planet.gd           planet generator + gravity (Planet.gravity_at(pos))
planet/props.gd            low-poly tree/rock/bush meshes, built in code
camera/overview_camera.gd  the free camera
tests/smoke_test.gd        automatic check (see below)
```

## Automatic check

```bash
godot --headless --path . --fixed-fps 60 --script res://tests/smoke_test.gd
```
Prints PASS/FAIL for the land/water shares, prop scattering and dropped boulders landing.
