# AI-World
A low-poly 3D planet where 100 blank-brained AI agents live, evolve and build a civilization from scratch.

**Status: build step 3, the first AI.** One newborn with its own learning brain lives on the
planet (press **I**). You can walk around in the same kind of body yourself. Next: 100 of them.

![The test player in a jungle, next to the starter pile](docs/player.jpg)

## Run it (Kubuntu / Linux)

1. Get **Godot 4.8** (standard version, not .NET) from <https://godotengine.org/download/linux/>.
   Unzip it, right-click the file → Properties → Permissions → tick "Is executable".
2. Get the code:
   ```bash
   git clone https://github.com/StefDesignsStuff/ai-world.git
   ```
3. Open Godot → **Import** → pick `ai-world/project.godot` → **Import & Edit**.
4. Press **F5** (or the ▶ play button top right). The planet takes a few seconds to build,
   then you're standing on it next to a small pile of sticks, stones, vines and berries.

## The AI (press I)

Once, in Konsole: `sudo apt install python3-numpy gcc` (the brain is a small Python + C program).

**I** brings a newborn to life and follows it. The panel shows its needs, what it feels, what it
does and how much it finds to eat. **I** again goes back to the planet, **Enter** into your own
body; the AI lives on. Wheel = zoom, drag = look around it, **F2** = see what it sees.

- It is born between berry bushes near fresh water. Nothing is put there for it.
- Its brain starts blank, with inborn reflexes like a baby's: grab what touches the hand, put it in
  the mouth, spit out what isn't food, look toward red things among green, hold the head level,
  swallow when the mouth is wet. They are genes (`ai/aiworld/species.py`), so evolution can change
  them later. When to do what, it has to learn.
- Berries are mostly juice, so eating them also helps against thirst.
- It learns while awake and dreams about its day while asleep.
- It is saved when you stop the game and every ten minutes, and goes on where it was next time
  (`~/.local/share/godot/app_userdata/AI World/ai/life.pkl`). Delete that file for a new one.
- If it dies, the panel says of what. **I** then starts a new life with a blank brain: what one AI
  learned isn't inherited.
- F4 (benchmark) and R (new planet) save it and send it away first.

## Body controls (you start in the body)

| Key / mouse | What it does |
|---|---|
| W A S D | Walk. Shift = run. Space = jump (in water: swim up) |
| Mouse | Look / turn. Wheel = camera distance. **V** = eyes view ↔ third person |
| **C** | Kneel (toggle). Kneel + look down = you can reach the ground |
| **Hold** left / right mouse button | The mouse now moves your left / right hand instead of the view (both buttons = both hands). Wheel = further / nearer. Shift + mouse or wheel = turn the hand and what it holds. The hand stays where you leave it, also when you look up or down. Z = hands back |
| **Click** left / right mouse button | Grab. If you put the hand on something it closes there, else it reaches for what's under the **+**. Click again = drop |
| Q / E (hold, let go) | Throw from the left / right hand. Longer hold = harder throw |
| X | Punch with an empty hand, or swing what you hold (hit things with it) |
| P (hold) | Push what's under the +. G = press held things together (only sticky stuff like resin holds) |
| T | Eat what you hold (berries are food, stones are not) |
| F (hold) | Press held things down |
| R (hold) | Rub: the hand that holds something moves fast back and forth (both full = only the right one, the left keeps its thing still) |
| K (hold) | Wind: left hand circles around what the right hand holds |
| Alt / Ctrl (hold) | Same as holding the left / right mouse button |
| 1–9, 0, -, = | God power, spawn: stick, green stick, log, stone, flint, dry grass, resin, vine, sapling, board, berry, bone |
| N | Move to a new spot of land. B = drop a test boulder where you look |
| Enter | Leave the body (overview camera below) / go back in. In overview, Tab = world edit mode |
| F1 / H | Hide the help / all text. Esc frees the mouse. [debug] F6 sets the aimed thing on fire, F7 soaks it |

Things to try:
- **Fire by friction:** kneel (C) in front of the board, look down, grab a stick standing up
  on the board, then hold **F + R** together. Hard rubbing lights it after ~30–50 s
  (the log in the corner says "FIRE!"). Drop dry grass on it to spread the fire. The hand
  holding the burning stick feels the heat and hurts.
- **Throwing:** pick up a stone, hold E for a second, let go.
- **Eat:** grab a berry, press T. The HUD counts the kcal.
- **Swim:** walk into a lake or the sea, you float with your head out.
- **Rope:** hold the green stick in the right hand (in front of your chest), grab a vine end
  with the left hand, hold **K** for a few seconds. The log says "KNOT!" when the wrap
  locks by friction; it stays tied when you let go.
- **Trees are solid:** walk into one. Bushes are not (you push through them).

## Overview camera controls (Enter leaves the body)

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
| , / . | Sky time slower / faster (paused, 1x, 60x, 600x, 6000x). / = normal speed |
| O | Moon orbit lines on / off (zoom far out to see them) |
| J | Try the weather: real, clear, rain, storm, fog |
| U | Puffy 3D clouds from space on / off (the FPS is shown next to it) |
| B | Drop a test boulder where you look (checks gravity) |
| H | Hide / show the text |
| F2 | See what an AI sees: its lidar dots in the world, then only the dots, then off. **]** borrows more dots for a tight focus on what you look at, **[** gives them back |
| F4 | PC benchmark (takes ~2 minutes, see below). F4 again closes the results, Esc cancels |

## The sky

An orange star, two moons and a spinning planet ([`sky/`](sky/), numbers in `tuning.cfg` `[sky]`).

- **Spin:** a day is 12 hours (6 light, 6 dark), a year is 100 days. Physics keeps the ground
  still and turns the sky; zoom out and you see the planet turn in front of the stars.
- **Orbits:** real ellipses that obey Kepler's laws. The outer moon is slower, and moons
  speed up when they are closer. Phases (full, half, new) come from where the star is.
- **Forces:** the moons and the star pull on the sea, bodies, objects and ropes. The sea rises
  and falls about twice a day and floods the low beaches. The strength is exaggerated,
  because real tides on a planet this small would be under 0.01 mm.
- Sky speed only speeds up the sky, not bodies or objects.

Test: `godot --headless --script res://tests/sky_test.gd`

![Moonrise at night](docs/moons.jpg)

## Cold, wet and falls

The body has a temperature, wet or dry skin, and six parts that can get hurt
([`body/body_condition.gd`](body/body_condition.gd), air in [`sky/climate.gd`](sky/climate.gd)).
The `Health:` line on screen shows it.

- **Air:** colder towards the poles, up high, in winter and at night. Desert nights are cold.
- **Body heat:** wet skin, wind and water cool you, sun, running and fire warm you. Below 36 C you
  get stiff and slow, below 35 C or above 40 C organs get damaged (agents can die of it).
- **Falls:** landings faster than 6.5 m/s (a 1.8 m drop) hurt, kneeling helps a little, and about
  12 m kills an agent. You, the test player, only get badly hurt.
- **Hurt parts** (head, torso, arms, legs) keep aching and work worse until they heal
  (15 days for a broken one). **N** puts you on a new spot, healed.

Each has an on/off switch in `tuning.cfg` `[realism]`; numbers in `[air]` and `[body_condition]`.
Test: `godot --headless --fixed-fps 60 --script res://tests/condition_test.gd`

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

## The weather

Wind, clouds, rain, wet ground, rivers that rise and fall, fog and thunderstorms
([`sky/weather.gd`](sky/weather.gd), numbers and switches in `tuning.cfg` `[weather]`).
Press **J** in game to try it: real weather, clear, rain, storm, fog.

- **Clouds** are puffy 3D lumps from far away and a flat layer near the ground, both where
  the map has clouds.
- **One coarse map** of 72 x 36 patches covers the planet at any size, with new weather every
  15 minutes of sky time. It is not an air simulation, so it costs almost nothing in fast-forward.
- **Cause and effect:** rainforests make the air damp, the desert dries it, mountains catch the
  rain. Rain soaks the ground and runs downhill through the rivers, so a river can rise
  hours after rain somewhere else. Sun and wind dry everything again.
- **Same day, same weather:** it follows from the seed and the sky clock, nothing needs saving.
- **On things:** rain soaks loose objects and puts out fires unless something solid is overhead.
  Wind blows light things around.
- **Lightning** hits the tallest thing nearby, drops burning branches from trees, and hurts.
- **Eclipses:** when a moon covers the star it really gets dark, in one part of the planet.
- **Night glow:** the sea lights up where something moves in it, fungi and corals glow softly.
- Fog, lightning and floods are off at the start (`fog=0` and so on), so the first brains learn
  in an easy world.
- **Floods** (`floods=1`): after heavy rain upstream, rivers and lakes spill over the low land
  beside them, up to about 70 m from a river. You can wade, swim and drink there. Steep valleys
  stay dry, and the water drains away again.

Any code can ask `Weather.wind_at(pos)`, `rain_at(pos)`, `rain_on(pos, space)`, `ground_wet_at(pos)`,
`cloud_at(pos)`, `fog_at(pos)`, `sight_share_at(pos)`, `sun_at(pos)` and `river_rise_at(pos, level)`.

Tests: `godot --headless --script res://tests/weather_test.gd`,
`godot --headless --fixed-fps 60 --script res://tests/weather_things_test.gd` and
`godot --headless --fixed-fps 60 --script res://tests/flood_test.gd`

![Puffy clouds from space, day and night side](docs/puffy_clouds.jpg)
![Thunderstorm](docs/storm.jpg)
![The same river, dry and in a flood](docs/flood.jpg)
![Total eclipse](docs/eclipse.jpg)
![Fungi glowing at night](docs/glow.jpg)

## Your own Blender models

Drop `pine.glb`, `tree.glb`, `jungle.glb`, `bush.glb`, `rock.glb` or `cactus.glb` (plus
optional `_far` versions) into `models/` and they replace the built-in ones, keeping your
own materials. Export rules (1 unit = 1 m, origin at the base) are in [models/README.md](models/README.md).

## See the planet on your phone

```bash
godot --headless --script res://tools/export_planet.gd
```

This writes `export/planet.glb`: the whole planet as one 3D model of about 18 MB, however big the
planet is. It uses your saved world (Ctrl+S in the game), or the planet from the seed if there is none.
The page in [`tools/planet_viewer/`](tools/planet_viewer/) shows any file made this way
(Facts → "Open another planet file"), so a new planet needs a new export and no new code.
It is a copy, not live. Blender can open the file too, but may leave out the trees.

## The tuning file

Every number lives in [`tuning.cfg`](tuning.cfg): seed, planet size, gravity, land/water shares,
mountain heights, how many trees per 100 m², camera speeds. Edit it in any text editor
(or inside Godot), save, and run again. Same seed = same planet.

## The planet: Hestia

Modelled on Hestia, the "superhabitable" planet from Kurzgesagt's video (our own take, not a copy):

- **Archipelago:** a few dozen continents plus lots of islands in long arcs (~185
  landmasses), so no land is far from the sea. 60% water, mostly shallow sunlit sea
  (max 25 m deep) with coral and kelp. 6% of the water is fresh: lakes and lagoons,
  plus ~60 rivers with waterfalls.
- **Land** (shares in `tuning.cfg`): dark tropical rainforest 43% (before
  the plains between forests are cut out of it), mountain ranges 15%
  (pine slopes, rock and snow peaks), coasts with beaches and grass 15%, cactus-forest
  islands 8%, fungi forests on flat high plateaus 8%, cool ice-free poles 7%
  (temperate forest + tundra), and ONE big flat desert (4%) in the middle of one
  continent.
- **Mountains come in long ranges**, never lone lumps, and climb in stages like the
  Alps: rolling foothills, then forested slopes cut by ridges and valleys, then alpine
  meadows above the treeline, then bare rock, scree and snow on top. Loose rock slides
  until no slope is steeper than about 38°, so there are no summit-to-base walls; a few
  spots keep real cliffs.
- **Realistic forests:** the rainforest has layers like the Amazon (giant trees with
  buttress roots and hanging lianas above the canopy, smaller trees, big ferns, fallen
  logs). Cold forests are taiga (narrow dark spruce, patches of pale birch, moss).
  Tundra is Iceland-style: treeless rolling moss and grass with rocks.
- **Plains between forests:** two different kinds of forest never touch. A strip of open
  grassland without trees (200-500 m wide, about 12% of the land, cut mostly out of the
  rainforest) lies between them, and every forest thins out over its last 300 m
  (`[plains]` in `tuning.cfg`).
- **One volcano** in the rainforest, far from the desert and the great range: a cone
  with a crater, rich dark soil around it where plants grow thicker, and patches of
  sharp black obsidian on its slopes. No eruptions (yet).
- **Small ground plants** (grass tufts, flowers, pebbles, small ferns, moss) only grow
  in around the camera and the agents (`[detail]` in `tuning.cfg`). They aren't saved
  and aren't solid.
- **Heat ladder:** every land type has a heat value (tundra 0, mountains and alpine meadow 1, forest and
  fungi 2, coast and rainforest 3, cactus and desert 4). Neighbours may differ by at
  most 2, so a desert never sits next to mountains.
- **Every island looks a bit different:** its plants get their own colour, size and lean.
  Plants are darker than on Earth (Hestia's sun is an orange dwarf).
- **Gravity 1.2x Earth** (11.77 m/s²): jumps are lower, throws shorter.
- **Size: 150 km around** (23.9 km radius). Mountains are up to ~600 m with the
  highest peak near 930 m, and the one desert continent is ~10 km across.
- **The ground loads in pieces.** The whole planet is a coarse shape (triangles ~100 m).
  Near the camera each coarse triangle is split into finer ones (down to ~3 m) with a
  smooth curved surface and small bumps and ridges, so far away you see the shape and
  up close you see the detail (`[fine]` in `tuning.cfg`). The ground is only solid
  around agents and loose things (40 m), and it matches what you see to a few mm.
- **Plants are grown where someone looks.** Trees, bushes, ferns, rocks... are grown from
  the seed per coarse triangle only near the camera (all of them within 350 m, the
  trees out to 1 km) and solid only near agents and loose things (`[props]`). The same
  spot always grows the same plants, so the rainforest can be really dense (giant
  emergents, a full canopy, ferns and logs below) without your PC drawing 100 million
  trees. Your edits (Tab mode) are saved as changes on top of that.
- To grow the planet later (500–1000 km), raise `[world] radius_m` and `subdivisions`;
  `size_scale` and `[terrain] height_scale` keep mountains, rivers and the volcano in
  proportion. Nothing else needs remaking.

Realism pass, before and after (same spots, same seed):

![Great range](docs/realism_range.jpg)
![Mountain slope](docs/realism_slope.jpg)
![Taiga](docs/realism_taiga.jpg)
![Tundra](docs/realism_tundra.jpg)
![Volcano](docs/realism_volcano.jpg)

Older saved worlds (`world/planet.world` from an older generator) are not loaded: the game
makes a new planet and tells you. Press Ctrl+S to save the new one.

## PC benchmark (F4)

Press F4 in game and wait ~2 minutes (live progress shows on screen, Esc cancels). It drops 100 → 4000 lumpy boulders at once and
measures FPS and physics time, then FPS on your planet from orbit, on open land and in the
rainforest, in clear weather and in a storm. (`planet_sizes` in `tuning.cfg` lets it build
bigger planets too, which takes minutes.) The results show on screen, are copied to your clipboard and saved to
`~/.local/share/godot/app_userdata/AI World/benchmark.txt`, and printed line by line in
Godot's Output panel. Paste them in the chat. Close other games first for honest numbers.

Don't press F9 when you run the game from the Godot editor: that is Godot's own Suspend key and
freezes the whole game (pictures keep drawing, nothing moves). F9 again unfreezes it.

## Project layout

```
main.gd / main.tscn        sets up the world, camera, HUD
tuning.cfg                 all the numbers
core/tuning.gd             reads tuning.cfg
planet/planet.gd           planet generator + gravity (Planet.gravity_at(pos))
planet/terrain_lod.gd      ground in pieces: fine near the camera, solid near agents
planet/prop_streamer.gd    trees and plants grown and drawn near the camera and agents
planet/props.gd            low-poly trees, fungi, coral, kelp... (built in code, or from models/)
planet/world_editor.gd     the Tab edit mode
world/planet.world         the saved planet (after Ctrl+S)
models/                    your Blender models (optional)
camera/overview_camera.gd  the free camera
body/agent_body.gd         THE body (agents + player): walking on the sphere, swimming,
                           two hands, grab/drop/throw/push/hit/attach/eat, touch senses
body/lidar_eyes.gd         the AI's 1,000 lidar dots: where they point, what is around them
native/                    the fast part of the eyes in C (built files included; build.sh)
body/body_controls.gd      what a body can be told each tick (keyboard now, brain later)
player/human_player.gd     keyboard + mouse -> BodyControls, third-person/eyes camera, spawning
body/ai_life.gd            the AI in the world: its body, and the talking with its brain program
body/brain_link.gd         a brain's actions -> BodyControls, what happened -> its feelings
player/ai_panel.gd         the panel about the AI you watch
player/player_hud.gd       help text, what you look at / feel, event log (fire, knots)
debug/benchmark.gd         the F4 benchmark
tests/smoke_test.gd        automatic check (see below)
```

## Known gaps

- **Learning on the planet is not shown yet.** In the flat test field (`ai/aiworld/stubworld.py`)
  newborns without the pull to red find about half more berries after two hours of learning
  (with it, about a tenth more). On the planet, 12 newborns that
  learned for 3 hours ate no better than the same ones with learning off. What feeds them today is
  mostly their inborn reflexes. Compare for yourself: `ai/README.md`, `--no-learning`.
- You can't step into the AI's body yet, only into your own.
- Tying a stone *onto* a stick by hand (two things in one wrap) is untested: both hands are
  busy, so the stone has to lie on the stick on the ground while you wind.
- Rubbing (R) and winding (K) are helper paths; you can also do both yourself by holding a mouse button.
- Your own body never gets hungry or thirsty; the AI's does.

## Automatic check

```bash
godot --headless --path . --fixed-fps 60 --script res://tests/smoke_test.gd
```
Prints PASS/FAIL for the land/water shares, prop scattering and dropped boulders landing.

```bash
godot --headless --path . --fixed-fps 60 --script res://tests/player_test.gd
```
Drives the body like a keyboard would: stands, walks, turns, jumps, kneels, grabs a stick off
the ground, carries and throws it, eats a berry, lights a fire by rubbing, swims (~20 s).
