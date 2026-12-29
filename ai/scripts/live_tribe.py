"""The brains of all the AIs that live together on the planet. The game starts this by itself
(key I, tuning.cfg [ai] agents).

By hand, as fast as the PC can go, without pictures:
    godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd -- --tribe --no-plants --bare
    python3 ai/scripts/live_tribe.py --agents 100 --hours 6 --save my_tribe.pkl
"""
import argparse
import os
import sys
import time
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, default=8765)
ap.add_argument("--agents", type=int, default=100, help="how many, if a new tribe has to be born")
ap.add_argument("--save", default="", help="go on with the tribe in this file, and keep it there")
ap.add_argument("--log", default="", help="write what happens to this file instead of the screen")
ap.add_argument("--world", type=int, default=0, help="which planet (its seed)")
ap.add_argument("--seed", type=int, default=-1, help="which newborns, if they have to be born")
ap.add_argument("--hours", type=float, default=0.0, help="stop after this many hours of life (0 = never)")
ap.add_argument("--threads", type=int, default=4, help="processor cores for the brains")
args = ap.parse_args()
if args.log:
    sys.stdout = sys.stderr = open(args.log, "w", buffering=1)
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
os.environ.setdefault("AIWORLD_THREADS", str(args.threads))
for name in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ.setdefault(name, "1")
from aiworld.tribe import Tribe, TribeLink  # noqa: E402

SAVE_EVERY = 3600       # ticks: half an hour of their lives


def connect(port: int) -> TribeLink:
    for _ in range(300):
        try:
            return TribeLink(port)
        except OSError:
            time.sleep(0.2)
    raise SystemExit("the game doesn't answer")


def main():
    tribe = Tribe.load(args.save, args.world) if args.save else None
    if tribe is None:
        tribe = Tribe(args.seed if args.seed >= 0 else time.time_ns() % 2**31, args.agents, args.world)
    link = connect(args.port)
    link.send({"hello": tribe.hello()})
    print(f"{tribe.alive} AIs (seed {tribe.seed}), {tribe.hours:.1f} hours lived", flush=True)
    try:
        while tribe.alive and (not args.hours or tribe.hours < args.hours):
            tribe.tick(link)
            if tribe.pop.ticks % 1200 == 0:
                a, b = tribe.pop.alive, tribe.pop.body
                print(f"{tribe.hours:6.2f} h | alive {a.sum()} | born {tribe.births} died {tribe.deaths} | "
                      f"{tribe.kcal[a].mean():.0f} kcal each | stomach {b.stomach[a].mean():.2f} "
                      f"water {b.water[a].mean():.2f} {b.temp[a].mean():.1f} C | "
                      f"asleep {tribe.pop.drives.asleep[a].sum()}", flush=True)
            if args.save and tribe.pop.ticks % SAVE_EVERY == 0:
                tribe.save(args.save, wait=False)
    except (ConnectionError, OSError):
        print("the game stopped", flush=True)
    if args.save:
        tribe.save(args.save)
    link.close()


main()
