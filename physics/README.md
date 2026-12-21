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
- **Tests (headless, ~8 s):**
  `godot --headless --fixed-fps 60 -s res://physics/test/physics_tests.gd`
  Run a single test with `-- --only=test_friction_fire`.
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

## How it works

| Part | File | Idea |
|---|---|---|
| Materials | `tuning/physics_tuning.json` | Density, hardness, friction, flexibility, bend limit, tensile strength, toughness, brittleness, flammability, ignition temp, burn temp/rate, specific heat, absorbency, stickiness. Every number lives in this file. |
| Objects | `objects/sandbox_object.gd` | Rigid pieces. Mass comes from material x size. Contact friction becomes heat; hits damage and split them (brittle stuff gets sharp edges); grinding on harder stuff makes them sharper. |
| Heat & fire | `thermal/thermal_system.gd` | Each object has a bulk temperature and a small "hotspot" where rubbing happens. Heat moves between touching things and into the air. Past the ignition temperature it burns, uses up mass, and flames heat things nearby. Wet things stay at 100 C until they dry. |
| Ropes & bendy wood | `flex/flex_body.gd`, `flex/flex_system.gd` | Particle chains (Verlet). Stiffness 0 = vine, high = green sapling. They collide with objects, the ground and each other, pull on what they're tied to, tear when overloaded and snap when bent too far. |
| Knots | `flex/friction_lock.gd` | When a settled wrap goes around things enough turns, it locks. Hold force follows the capstan rule (more turns and rougher materials = much stronger, capped by rope strength); tucked crossings add more. Hit or pull harder than that and it slips. |
| Detail near agents | `lod/physics_lod.gd` | Beyond `detail_radius` (40 m) everything goes dormant: frozen bodies, paused ropes, heat ticking every 2 s (so forest fires still spread). Ropes lying still also sleep until something moves near them. |

## Numbers measured (cloud test box, 4 slow cores)

- 3,300 objects (300 near the agent), 20 ropes resting, 5 fires: **~5 ms per frame**.
- The same with all 20 ropes being handled at once: ~21 ms. Each active rope costs
  about 0.75 ms in GDScript. Stef's Ryzen 7700 should be roughly twice as fast.
  If lots of agents tie things at the same time, the rope solver is the part to move
  to C++ (GDExtension) later.

## Known simplifications

- The hotspot is per object, so a rubbed stick catches fire as a whole, not just at the tip.
- Burning ropes burn and fall apart but don't light other things yet.
- Sharpening changes a sharpness number, not the mesh shape.
- Ropes ignore agent bodies (they collide with the ground and objects only).
- A Jolt warning about the job system can show once in headless runs; it is harmless.
