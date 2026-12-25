# AI core (agents' DNA, brains and feelings)

World-independent part of AI World. Python + numpy, plus one C file for speed (no torch, no CUDA).
Runs on the CPU. The Godot planet will talk to it later; for now a tiny stub "berry field"
stands in for the world so everything can be tested.

```
pip install numpy pytest
cd ai
python -m pytest            # 51 tests, ~12 s
python scripts/berry_demo.py --ticks 6000   # blank brains in the stub world
```

## What's in here

| File | What it does |
|---|---|
| `tuning.toml` | Every number (gene ranges, mutation rates, brain sizes, feeling volumes, sleep, aging). |
| `aiworld/genome.py` | Diploid DNA. Mendelian genes (dominant/recessive, e.g. eye colour brown > green > blue), polygenic sliding traits (6 small loci each, e.g. height), XY sex, chromosomes with crossover, mutation, neutral drift markers, genetic distance and cross-species fertility. Brain **birth wiring** is genes too. |
| `aiworld/traits.py` | Genome -> body: ~60 traits (body, brain size, memory size, ray count, feeling volumes, organs, markings, taste in looks, body clock, talents). Looks signature for the lidar, symmetry, attractive vs creepy. |
| `aiworld/brain.py` | Tiny blank brains, every agent with its own weights, all run as one batched op. Encoder -> GRU memory -> action / value / world-prediction heads, plus a fixed inherited instinct path. Hand-written backprop-through-time (checked against finite differences). Brain-size genes switch units off inside fixed max sizes so everyone batches. |
| `aiworld/fastbrain.c`, `fastbrain.py` | The same brains in C, about 10 to 40x quicker, and the code that builds and calls it. |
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
* **Better or worse than usual**: lessons use reward minus the agent's own usual level (`UsualReward` in `replay.py`, speed `usual_reward_rate`). Without it, agents with a mostly nice life could not learn to use their memory at all.
* **Sleep is chosen**: the `sleep` action lies down; you only fall asleep if sleepy (pressure + darkness, gene-shifted body clock). Wakes on its own inside a gene-set 100 sim-minute window, or from pain/a startle. While asleep the brain replays stored windows (importance-clipped) and tidies/repairs its wiring.
* **Possession**: `tick(..., forced_actions={slot: actions})`. The agent records those actions as its own choice and learns from them. It still gets tired: it falls asleep when it lies down tired, and wakes when you move it. Moves the brain would almost never pick itself teach at a limited speed, so long possessions do not wreck it.
* **Anti reward hacking**: rest fades if you just lie there, social reward is capped, empathy only reacts to real suffering, boredom grows if nothing new happens, mating has a cool-down (the very first demo run found the "mate forever" loop, now patched).

## Plugging into the world later

Each brain tick the world fills `SensorFrame.values` (`[capacity, SENSOR_DIM]`: slices, lidar dots, sounds, touch) and a `WorldEvents` (what was eaten, damage, neighbours, kills, imitations...), calls `Population.tick`, and applies the returned `ActionFrame`. Births/deaths come back in the event log so the world can spawn or remove bodies. A first link for one agent exists:

```
godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd -- --no-plants     # the world
```

and in Python `GodotLink` (`aiworld/godot_link.py`): `frame, events = link.step(actions, rays, eyesight)`, then `Population.tick(frame, events)`. The world waits while the brain thinks. The eyes have two parts. The corner of the eye is a fan of 6-24 slices; each reports the one thing that stands out most in it and how high it is. The lidar (`body/lidar_eyes.gd`) is 1,000 tiny dots over the whole view (`[senses] dots` in `tuning.toml`), each giving distance and colour. To focus, the brain borrows up to 80 % of them from all over the view and packs them where it wants to look; the rest stay put. Actions: `aim_side`, `aim_up`, `borrow`, `focus_size`. The rays are shot by `native/lidar_core.c`, which is already built for Linux and Windows. Inputs for smell, wind, injuries, moods and illness are reserved in `interface.py` (`NOT_YET`) and ignored until they work. On the Godot side `body/agent_senses.gd` makes the senses and `body/brain_link.gd` turns actions into `BodyControls`. Hearing is still empty because nothing in the world makes sound. Check: `godot --headless --fixed-fps 60 --script res://tests/senses_test.gd`.

## Speed (honest numbers)

The brains run in C (`aiworld/fastbrain.c`), compiled for your CPU the first time you use them. That needs a compiler (`sudo apt install gcc`). Without one they still work through numpy, slower, with a warning. `brain.py` is the readable version of the same maths, and `tests/test_fastbrain.py` checks that the two agree. **If you change the maths in `act`, `learn` or `tidy`, change both.**

100 agents with average brains, 4-core cloud box, milliseconds per brain tick (0.5 sim-seconds), learning included:

| | numpy | C |
|---|---|---|
| 316 inputs (24 rays), awake | 20 | 2.6 |
| 316 inputs, everyone asleep (dreaming = extra learning) | 148 | 5.2 |
| ~1,020 inputs (168 lidar dots), awake | 52 | 4.7 |
| ~1,020 inputs, everyone asleep | 464 | 11.5 |

With a third of the day spent asleep, 168 dots gives about 70x real time (numpy: 3x). Most of what is left is waiting for memory, so extra cores help less than you'd hope. Inputs switched off by `in_mask` cost nothing, as long as they sit in long stretches.

The brains are no longer the slow part: one Godot body runs at a few times real time, 100 bodies at about real time (before eyes).

`AIWORLD_THREADS=4` limits the cores used, `AIWORLD_FAST=0` forces numpy.
