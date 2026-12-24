# AI core (agents' DNA, brains and feelings)

World-independent part of AI World. Python + numpy only (no torch, no CUDA), runs batched
on the CPU. The Godot planet will talk to it later; for now a tiny stub "berry field"
stands in for the world so everything can be tested.

```
pip install numpy pytest
cd ai
python -m pytest            # 38 tests, ~10 s
python scripts/berry_demo.py --ticks 6000   # blank brains in the stub world
```

## What's in here

| File | What it does |
|---|---|
| `tuning.toml` | Every number (gene ranges, mutation rates, brain sizes, feeling volumes, sleep, aging). |
| `aiworld/genome.py` | Diploid DNA. Mendelian genes (dominant/recessive, e.g. eye colour brown > green > blue), polygenic sliding traits (6 small loci each, e.g. height), XY sex, chromosomes with crossover, mutation, neutral drift markers, genetic distance and cross-species fertility. Brain **birth wiring** is genes too. |
| `aiworld/traits.py` | Genome -> body: ~60 traits (body, brain size, memory size, ray count, feeling volumes, organs, markings, taste in looks, body clock, talents). Looks signature for the lidar, symmetry, attractive vs creepy. |
| `aiworld/brain.py` | Tiny blank brains, every agent with its own weights, all run as one batched op. Encoder -> GRU memory -> action / value / world-prediction heads, plus a fixed inherited instinct path. Hand-written backprop-through-time (checked against finite differences). Brain-size genes switch units off inside fixed max sizes so everyone batches. |
| `aiworld/drives.py` | Feelings = rewards: food, drink, hunger, thirst, pain, cold/heat, rest, exhaustion, curiosity, boredom, social, loneliness, empathy, guilt, grief, pride, imitation, parent bond, baby comfort, mating, sleep deprivation. Sleep pressure + body clock, startle reflex, familiarity between agents. |
| `aiworld/body.py` | Organs as numbers (brain, heart, lungs, gut, liver, muscles, bones, skin/fat, immune) with damage, aging wear and healing; stomach, fat, water, protein, vitamins, body heat, milk; trainable skills with talent ceilings. |
| `aiworld/population.py` | Slots, founders (3 seed species), mating, 25-day pregnancy, births, deaths, learning windows, sleep replay, possession, inspector data, event log. |
| `aiworld/replay.py` | The current learning window and each agent's stored "day" for sleep replay. |
| `aiworld/species.py` | Seed species profiles and the starter instincts. |
| `aiworld/interface.py` | The plug: sensor layout (slices, lidar dots, sounds, touch, room for later senses, body feelings), action layout, world events. |
| `aiworld/stubworld.py` | Flat test world with berries, a pond and other agents. |

## How the design decisions map to code

* **Kids get genetic wiring, never learned weights.** `Genome.birth_wiring()` is what a newborn's brain starts as; lifetime learning only touches `BrainBatch.params`, which is never read when making a child. Test: `test_babies_inherit_birth_wiring_not_learning`.
* **Starter instincts** (`species.starter_instincts`): hungry -> grab + put in mouth, thirsty -> drink, pain -> back off, see kin -> turn toward them, tired -> lie down, baby -> cling. They live in the inherited reflex wiring `R`, which evolution can tune or lose but learning never edits.
* **Curiosity fades with predictability**: pays for learning progress of the agent's own world-prediction (plus a small, capped surprise), so pure noise and already-known stuff stop paying.
* **Sleep is chosen**: the `sleep` action lies down; you only fall asleep if sleepy (pressure + darkness, gene-shifted body clock). Wakes on its own inside a gene-set 100 sim-minute window, or from pain/a startle. While asleep the brain replays stored windows (importance-clipped) and tidies/repairs its wiring.
* **Possession**: `tick(..., forced_actions={slot: actions})`. The agent records those actions as its own choice and learns from them. It still gets tired: it falls asleep when it lies down tired, and wakes when you move it. Moves the brain would almost never pick itself teach at a limited speed, so long possessions do not wreck it.
* **Anti reward hacking**: rest fades if you just lie there, social reward is capped, empathy only reacts to real suffering, boredom grows if nothing new happens, mating has a cool-down (the very first demo run found the "mate forever" loop, now patched).

## Plugging into the world later

Each brain tick the world fills `SensorFrame.values` (`[capacity, SENSOR_DIM]`: slices, lidar dots, sounds, touch) and a `WorldEvents` (what was eaten, damage, neighbours, kills, imitations...), calls `Population.tick`, and applies the returned `ActionFrame`. Births/deaths come back in the event log so the world can spawn or remove bodies. A first link for one agent exists:

```
godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd -- --no-plants     # the world
```

and in Python `GodotLink` (`aiworld/godot_link.py`): `frame, events = link.step(actions, rays, eyesight)`, then `Population.tick(frame, events)`. The world waits while the brain thinks. The eyes have two parts. The corner of the eye is a fan of 6-24 slices; each reports the one thing that stands out most in it and how high it is. The lidar (`body/lidar_eyes.gd`) is 168 tiny dots in a fixed pattern (`[senses] dots` in `tuning.toml`), each giving distance and colour; the brain aims them and squeezes or spreads them with the actions `aim_side`, `aim_up` and `focus`. Inputs for smell, wind, injuries, moods and illness are reserved in `interface.py` (`NOT_YET`) and ignored until they work. On the Godot side `body/agent_senses.gd` makes the senses and `body/brain_link.gd` turns actions into `BodyControls`. Hearing is still empty because nothing in the world makes sound. Check: `godot --headless --fixed-fps 60 --script res://tests/senses_test.gd`.

## Speed (honest numbers)

On this 4-core cloud box: about 35 brain ticks per second for 100 agents including learning. At 0.5 sim-seconds per tick that is ~18x real time. A Ryzen 7 7700 should be a few times faster, but the 1000x headless target will need more work: think less often (`tick_seconds`), learn every other window, or move the hot loops to numba/C. Learning (backprop + optimizer) is most of the cost.
