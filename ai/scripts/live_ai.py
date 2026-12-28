"""The brain of the one AI on the planet. The game starts this by itself (key I).

By hand, as fast as the PC can go, without pictures:
    godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd -- --home --no-plants --bare
    python3 ai/scripts/live_ai.py --hours 6 --save my_ai.pkl

--no-learning = the same newborn, but nothing it lives through changes its brain. Compare with
that to see what learning (and not luck or instinct) brings.
"""
import argparse
import os
import sys
import time
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, default=8765)
ap.add_argument("--save", default="", help="go on with the life in this file, and keep it there")
ap.add_argument("--log", default="", help="write what happens to this file instead of the screen")
ap.add_argument("--world", type=int, default=0, help="which planet (its seed)")
ap.add_argument("--seed", type=int, default=-1, help="which newborn, if one has to be born")
ap.add_argument("--hours", type=float, default=0.0, help="stop after this many hours of life (0 = never)")
ap.add_argument("--no-learning", action="store_true")
ap.add_argument("--no-red", action="store_true", help="a newborn without the inborn pull to red things: "
                "it has to find out by itself what berries look like")
args = ap.parse_args()
if args.log:
    sys.stdout = sys.stderr = open(args.log, "w", buffering=1)

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
# One small brain on several cores is slower than on one, and the game needs the others.
for name in ("AIWORLD_THREADS", "OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ.setdefault(name, "1")
from aiworld.godot_link import GodotLink  # noqa: E402
from aiworld.life import OneLife  # noqa: E402

SAVE_EVERY = 1200       # ticks: ten minutes of its life


def connect(port: int) -> GodotLink:
    for _ in range(300):
        try:
            return GodotLink(2, 0, port)
        except OSError:
            time.sleep(0.2)
    raise SystemExit("the game doesn't answer")


def report(life: OneLife):
    h, b = life.hours[-1], life.pop.body
    print(f"{life.name} hour {len(life.hours):3d} | {h['kcal']:5.0f} kcal in {h['bites']:3d} bites, "
          f"{h['water']:.2f} water, slept {h['asleep']:.2f} h, reward {h['reward']:+7.2f} | "
          f"stomach {b.stomach[0]:.2f} fat {b.fat[0]:.2f} water {b.water[0]:.2f} {b.temp[0]:.1f} C "
          f"health {b.vital_health()[0]:.2f}", flush=True)


def main():
    life = OneLife.load(args.save, args.world) if args.save else None
    if life is None or not life.alive:
        life = OneLife(args.seed if args.seed >= 0 else time.time_ns() % 2**31, args.world)
    if args.no_red:
        life.forget_red()
    if args.no_learning:
        life.pop.brain.lr[:] = 0.0
        life.pop.t.replay["cleanup_decay"] = 0.0
    link = connect(args.port)
    link.send({"hello": life.hello()})
    print(f"{life.name} (newborn {life.seed}), {life.age_hours:.1f} hours old", flush=True)
    keep = lambda: life.save(args.save) if args.save else None
    try:
        while life.alive and (not args.hours or life.age_hours < args.hours):
            n = len(life.hours)
            life.tick(link)
            if len(life.hours) > n:
                report(life)
            if life.ticks % SAVE_EVERY == 0:
                keep()
    except (ConnectionError, OSError):
        print("the game stopped", flush=True)
    keep()
    if not life.alive:
        print(f"{life.name} died of {life.cause} after {life.age_hours:.1f} hours, "
              f"{life.kcal:.0f} kcal eaten", flush=True)
        try:
            link.send({"died": life.cause, "show": life.show()})
        except OSError:
            pass
    link.close()


main()
