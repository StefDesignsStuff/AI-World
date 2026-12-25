# Sandbox physics

World-independent physics for AI World: materials, heat and fire, ropes and bendy
wood, knots that hold by friction, and the generic hand actions agents use.
There are **no crafting recipes** anywhere in here. A stone axe exists only if a
stone is physically wrapped onto a stick tightly enough that friction holds it.

## Try it

- **Playground:** open `res://physics/test/physics_playground.tscn` and press F6.
  The help text in the corner lists the controls. Things to try:
  - *Fire plough:* grab a stick (LMB), hold it on the dry board, hold **F** (press
    down) and **R** (rub). After about 30–40 s of hard rubbing it lights. Rub
    gently and it never will. Drop dry grass on it to spread the fire.
  - *Tie a stone to a stick:* hold the green stick in your right hand (RMB), put
    the flint against it, grab a vine end with your left hand and hold **K** to wind
    it around. When the wrap is tight enough, the event log says it locked. (Fiddly
    with a mouse; `test_wrap_lock_holds_bundle` shows it working reliably.)
  - *Knapping:* throw a stone (Q/E) hard at the flint. Broken flint gets sharp.
  - Bend a sapling. Try to lift the boulder (you can't). Glue stones with resin (G).
- **Tests (headless, ~1 min):**
  `godot --headless --fixed-fps 60 -s res://physics/test/physics_tests.gd`
  Run some tests with `-- --only=test_friction_fire,test_friction_fire_far`.
  Tests ending in `_far` run 23.9 km from the origin (the 150 km planet's surface).
- **Collision matrix (~10 s):**
  `godot --headless --fixed-fps 60 -s res://physics/test/collision_matrix.gd`
  Every item kind on two kinds of ground, dropped on every other kind, thrown hard
  at a trunk, a board and the ground, swung by a hand through a log, a vine on each,
  and a whole starter pile on a hillside. Prints each thing that tunnels, jitters,
  sinks, won't settle, jumps or breaks by itself. Add `-- --far` to run it 23.9 km out.
- **Cost check:**
  `godot --headless --fixed-fps 60 -s res://physics/test/physics_benchmark.gd`

The playground needs a `project.godot` at the repo root (the planet branch adds it).

## Plugging it into the planet

```gdscript
var physics := PhysicsSandboxWorld.new()   # one per scene
add_child(physics)
SandboxPhysics.gravity_provider = Planet.gravity_at   # point gravity to the centre
SandboxPhysics.ambient_temp_provider = func(pos): return weather.temp_at(pos)  # later
SandboxPhysics.wetness_provider = func(pos): return water.wetness_at(pos)      # later
agent_body.add_to_group(SandboxPhysics.FOCUS_GROUP)   # detail physics runs near it
```

`SandboxPhysics` is a static class, so **no autoload is needed**. Spawn items with
`physics.spawn("stick", position)` (this is the "spawn items" god power).

Agents use `Hand` nodes (two per body): move the node where the hand should be,
then call `grab()`, `release()`, `throw(dir, effort)`, `push(...)`, `push_held(dir, effort)`,
`hit(...)` and `attach()`. `strength` comes from the muscle genes.
`felt_temperature()` is what touch reports (holding a burning stick hurts).
Grabbing right next to a leaf on a branch plucks it.

### Plants agents can touch

Next to a planet that offers `props_near(pos, r, types)` (PR 13), the physics
world starts a `PlantSpawner` by itself (`plants/plant_spawner.gd`; nothing to
wire in `main.gd`). On trees within 25 m of an agent (groups `detail_watchers` /
`physics_focus`) it grows low leafy branches, hanging vines and a few saplings,
and removes them when everyone has left (40 m). Same tree, same plants. Things
an agent took (a vine pulled down, a broken-off piece) stay. The parts:

```gdscript
physics.grow_branch(base, dir, length, thickness, leaf_count)  # bends, springs back, snaps, sheds leaves
physics.hang_vine(top, length)        # tear it down by pulling > plants.vine_hold_force (600 N)
physics.plant_sapling(at, up, height) # a young rooted tree
```

Thin twigs bend much further than thick branches before they snap (it is the
stretch of the wood's outside that breaks it). Leaves are only pictures riding on
the branch until they come off (shaken, plucked, or the branch breaks), so a tree
full of them costs nothing. Loose leaves float down (air drag on every object,
Hestia's air is 1.5x Earth's).

### Clay and cooking

Spawn `"clay"` (a fist of wet clay) and `"meat"`. Nothing is labelled for the
agents; they only notice what happens:

- **Clay** is soft while wet and dries hard (`clay_wet` <-> `clay`). Press into a
  wet lump with something narrow (a thumb via `Hand.push`, a stick's end, a
  pebble) and it dents; keep pressing from one side and it becomes a bowl that
  opens towards you (a fist of clay = 16 cm bowl, 0.7 l). Broad things (the
  ground, a board) don't shape it. A bowl in water fills; carry it and it keeps
  its water; tip it and it spills. An unbaked bowl soaks its water up and slumps
  back into a lump in about a minute. Put a dry bowl *in* a fire (bulk above
  400 C) and after a few minutes it is pottery (`clay_fired`) for good. Pottery
  shatters into sharp shards. API: `ClayForm.pour(bowl, kg)`, `bowl.water_kg`.
- **Meat** is food with germs. Its own water keeps it at 100 C or less while it
  cooks; cooked through (`MaterialChanges.cooked(o) == 1`) the germs are gone and
  it gives 30 % more energy. Leave it on once it has dried out and it chars into
  `charcoal` (not food; burns hot). Bodies read `o.food_kcal_per_kg()` and
  `o.food_germs()`; `AgentBody.ate_germs` fires for a sick stomach later.
- The rules live in each material's `"changes"` entry in the tuning file
  (`when_wet`, `when_dry`, `bake`, `cook`, `char`, `shape`), so any material can
  get them.

## How it works

| Part | File | Idea |
|---|---|---|
| Materials | `tuning/physics_tuning.json` | Density, hardness, friction, flexibility, bend limit, tensile strength, toughness, brittleness, flammability, ignition temp, burn temp/rate, specific heat, absorbency, stickiness. Every number lives in this file. |
| Objects | `objects/sandbox_object.gd` | Rigid pieces. Mass comes from material x size. Contact friction becomes heat; hits damage and split them (brittle stuff gets sharp edges); grinding on harder stuff makes them sharper. |
| Heat & fire | `thermal/thermal_system.gd` | Each object has a bulk temperature and a small "hotspot" where rubbing happens. Heat moves between touching things and out through the surface into the air (chunky things stay hot for minutes). Things sitting in flames heat right through. Past the ignition temperature it burns, uses up mass, and flames heat things nearby. Wet things stay at 100 C until they dry. |
| Ropes & bendy wood | `flex/flex_body.gd`, `flex/flex_system.gd` | Particle chains (Verlet). Stiffness 0 = vine, high = green sapling. They collide with objects, the ground and each other, pull on what they're tied to, tear when overloaded and snap when the wood's outside stretches past `max_strain`. Rooted plants remember their grown shape (`set_rest_shape`) and spring back to it. Rope ends hanging from a branch don't stretch. |
| Changing materials | `materials/material_changes.gd` | Heat and water turn one material into another (clay soft/hard/pottery, meat raw/cooked/charcoal). Heat collected above a temperature is a "dose"; enough dose and it changes. |
| Clay shapes | `objects/clay_form.gd` | Pressing wet clay into a bowl, bowls holding and spilling water, unbaked bowls slumping. |
| Leaves | `flex/flex_leaves.gd` | Pictures on a branch until shaken off, plucked or broken off; then a real leaf item. |
| Plants near agents | `plants/plant_spawner.gd` | Puts branches, vines and saplings on the planet's trees near agents only. |
| Knots | `flex/friction_lock.gd` | When a settled wrap goes around things enough turns, it locks. Hold force follows the capstan rule (more turns and rougher materials = much stronger, capped by rope strength); tucked crossings add more. Hit or pull harder than that and it slips. |
| Detail near agents | `lod/physics_lod.gd` | Beyond `detail_radius` (40 m) everything goes dormant: frozen bodies, paused ropes, heat ticking every 2 s (so forest fires still spread). Ropes lying still also sleep until something moves near them. |

## Numbers measured (cloud test box, 4 slow cores, busy)

- 3,300 objects (300 near the agent), 20 ropes, 5 fires: **~13 ms per frame**
  (was ~5 ms on a quieter box in round 1; the same test, so the box is slower now).
- Plus 50 trees' worth of plants near the agent (150 leafy branches, 100 hanging
  vines): they all fall asleep within ~2 s and then add about 2 ms. Each rope or
  plant being pulled or shaken costs 2 to 4 ms in GDScript, so with many agents
  tying things at once the rope solver is the part to move to C++ (GDExtension).

## Why it holds up at 23.9 km

Far from the origin positions snap to ~2 mm, so contacts flicker and per-step
speeds buzz. Friction heat therefore uses each touching pair's pressing force and
3-step-averaged slip (not single contact points), hits only count with a real
closing speed (`impact.min_hit_speed`), and the hand holds things with a velocity
controller instead of a spring. `project.godot` sets Jolt's penetration slop to
3 mm (default 2 cm let a light board sink and thin things pass through the
one-sided terrain).

## Known simplifications

- The hotspot is per object, so a rubbed stick catches fire as a whole, not just at the tip.
- Burning ropes burn and fall apart but don't light other things yet.
- Sharpening changes a sharpness number, not the mesh shape.
- Ropes ignore agent bodies (they collide with the ground and objects only).
- Bending stiffness doesn't grow with thickness yet (a thick branch is as easy to
  bend as a thin one, it just snaps sooner).
- The body steps over things up to 30 cm (`[body] step_height` in tuning.cfg);
  anything taller blocks it, there is no climbing.
- A Jolt warning about the job system can show once in headless runs; it is harmless.
