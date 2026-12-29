"""Does learning help? A tribe of twins on the real planet: of every pair one can learn and one
can't. Same genes, born next to each other, same weather, same berries around them, so what
differs between the two halves (over many pairs) comes from learning.

    python3 ai/scripts/learning_test.py --godot /path/to/godot --out results --seeds 1 2 3 4 --hours 12
    python3 ai/scripts/learning_test.py --out results --show          # the results so far

Runs one world per seed, all at once, without pictures. Every hour of their lives is written down
at once, so a stopped test still tells something. --hours too long for tonight? Just stop it.
"""
import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("--godot", default="godot")
ap.add_argument("--out", required=True)
ap.add_argument("--seeds", type=int, nargs="+", default=[1, 2, 3, 4])
ap.add_argument("--hours", type=float, default=12.0)
ap.add_argument("--agents", type=int, default=100)
ap.add_argument("--port", type=int, default=9100, help="this one and the next ones, one per seed")
ap.add_argument("--every", type=float, default=1.0, help="write down the numbers every so many hours")
ap.add_argument("--set", nargs="*", default=[], help="other numbers than in tuning.toml, like brain.base_lr=0.002")
ap.add_argument("--no-red", action="store_true", help="newborns without the inborn pull to red things")
ap.add_argument("--one", type=int, default=None, help=argparse.SUPPRESS)
ap.add_argument("--show", action="store_true")
args = ap.parse_args()
AI = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(AI))
os.environ.setdefault("AIWORLD_THREADS", "2")
for name in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ.setdefault(name, "1")
import numpy as np  # noqa: E402

OUT = Path(args.out)
# How the body feels. Not the whole reward: a brain that never learns stays surprised for ever and
# collects more curiosity.
BODY = ("food", "drink", "hunger", "thirst", "pain", "cold", "heat", "exhaustion")
SUMS = ("kcal", "bites", "gulps", "body", "food", "hunger", "thirst", "pain", "cold", "asleep_h", "hungry_h",
        "cold_h", "company_h", "walked_m", "lived_h")
NOW = ("stomach", "fat", "water", "temp", "health")


def twins(tribe, rng):
    """The second half of the tribe become copies of the first half. Returns who learns."""
    pop, n = tribe.pop, args.agents // 2
    learns = np.zeros(pop.capacity, bool)
    for i in range(n):
        pop._place(i + n, pop.genomes[i], species=int(pop.species[i]), adult=True)
        # the same body and the same start in everything that has some luck in it
        for part in (pop.ph, pop.body, pop.drives, pop.brain):
            for v in vars(part).values():
                if isinstance(v, np.ndarray) and v.shape[:1] == (pop.capacity,):
                    v[i + n] = v[i]
        tribe.spot[i], tribe.spot[i + n] = 2 * i, 2 * i + 1
        learns[i if rng.random() < 0.5 else i + n] = True
    return learns


def one(seed: int):
    from aiworld.interface import VISION_SLICE
    from aiworld.tribe import Tribe, TribeLink
    from aiworld.tuning import load
    n = args.agents // 2
    tribe = Tribe(seed, 2 * n, capacity=2 * n)
    pop = tribe.pop
    for kv in args.set:
        key, value = kv.split("=")
        section, name = key.rsplit(".", 1)
        t = pop.t
        for k in section.split("."):
            t = t[k]
        if name not in t:
            raise SystemExit(f"no {key} in tuning.toml")
        if name in ("base_lr",):
            pop.brain.lr *= float(value) / t[name]
        if name == "seeing_rate":
            pop.brain.seeing_rate = float(value)
        t[name] = type(t[name])(float(value))
    if args.no_red:
        R = pop.brain.view("R")
        R[:, :, VISION_SLICE] = 0.0
        R[:, :, pop.nerve.dots] = 0.0
    learns = twins(tribe, np.random.default_rng(seed + 7))
    pop.learns[:] = learns
    link = None
    for _ in range(900):
        try:
            link = TribeLink(args.port + args.seeds.index(seed))
            break
        except OSError:
            time.sleep(0.3)
    link.send({"hello": tribe.hello()})
    total = {k: np.zeros(2 * n) for k in SUMS}
    every = round(args.every * 7200)
    t0 = time.time()
    with open(OUT / f"seed{seed}.jsonl", "w") as f:
        while tribe.alive and tribe.hours < args.hours:
            alive, before = pop.alive.copy(), tribe.pos.copy()
            tribe.tick(link)
            d, b = pop.drives, pop.body
            for k in ("food", "hunger", "thirst", "pain", "cold"):
                total[k] += d.last[k]
            total["body"] += sum(d.last[k] for k in BODY)
            h = alive / 7200.0
            total["lived_h"] += h
            total["asleep_h"] += h * d.asleep
            total["hungry_h"] += h * (b.stomach < 0.5)
            total["cold_h"] += h * (b.temp < 36.5)
            moved = np.linalg.norm(tribe.pos - before, axis=1)
            total["walked_m"] += np.where(np.isfinite(moved) & (moved < 20), moved, 0.0)
            near = np.linalg.norm(tribe.pos[:, None] - tribe.pos[None], axis=2)
            total["company_h"] += h * ((near < 5.0) & alive[None]).sum(axis=1).clip(1, 2) - h
            if pop.ticks % every == 0 or not tribe.alive:
                total["kcal"][:], total["bites"][:], total["gulps"][:] = tribe.kcal, tribe.bites, tribe.gulps
                row = {"seed": seed, "hours": tribe.hours, "real_s": round(time.time() - t0),
                       "learns": learns.astype(int).tolist(), "alive": pop.alive.astype(int).tolist(),
                       "causes": {str(k): v for k, v in tribe.causes.items()}}
                row |= {k: np.round(v, 3).tolist() for k, v in total.items()}
                row |= {k: np.round(getattr(b, k) if k != "health" else b.vital_health(), 3).tolist() for k in NOW}
                f.write(json.dumps(row) + "\n")
                f.flush()
    link.send({"quit": True})
    link.close()


def show():
    rows = {}
    for p in sorted(OUT.glob("seed*.jsonl")):
        for line in open(p):
            r = json.loads(line)
            rows.setdefault(round(r["hours"], 2), []).append(r)
    if not rows:
        return print("nothing yet")
    most = max(len(v) for v in rows.values())
    print("worlds:", {h: len(v) for h, v in rows.items()})
    last = max(h for h, v in rows.items() if len(v) == most)
    r0 = rows[last]
    print("real seconds:", [r["real_s"] for r in r0], "| causes of death:",
          [sorted(r["causes"].values()) for r in r0])
    middle = min(rows, key=lambda h: abs(h - last / 2))
    for title, now, before in ((f"0 - {last} h", r0, None), (f"{middle} - {last} h", r0, rows[middle])):
        if before is not None and middle == last:
            break
        print(f"--- {title}: learners, their twins, difference +- standard error (pairs), per world")
        for k in SUMS + (NOW + ("alive",) if before is None else ()):
            L, O, per = [], [], []
            for r in now:
                v = np.array(r[k], float)
                if before is not None:
                    b = [x for x in before if x["seed"] == r["seed"]]
                    if not b:
                        continue
                    v = v - np.array(b[0][k], float)
                n = len(v) // 2
                a, c, first = v[:n], v[n:], np.array(r["learns"][:n], bool)
                l, o = np.where(first, a, c), np.where(first, c, a)
                L.append(l), O.append(o), per.append((l - o).mean())
            l, o = np.concatenate(L), np.concatenate(O)
            d = l - o
            print(f"{k:9s} {l.mean():9.2f} {o.mean():9.2f} {d.mean():+8.2f} +-{d.std(ddof=1) / len(d) ** 0.5:6.2f}"
                  f"  {' '.join(f'{p:+.2f}' for p in per)}")


def main():
    if args.show:
        return show()
    if args.one is not None:
        return one(args.one)
    OUT.mkdir(parents=True, exist_ok=True)
    from aiworld import fastbrain
    print("fast brains:", fastbrain.available(), flush=True)      # builds them once, before all worlds want to
    running = []
    for k, seed in enumerate(args.seeds):
        world = subprocess.Popen([args.godot, "--headless", "--fixed-fps", "60", "--path", str(AI.parent),
                                  "--script", "res://tools/brain_link_server.gd", "--", "--tribe", "--no-plants",
                                  "--bare", f"--port={args.port + k}"],
                                 stdout=open(OUT / f"seed{seed}.world.txt", "w"), stderr=subprocess.STDOUT)
        brains = subprocess.Popen([sys.executable, __file__, *sys.argv[1:], "--one", str(seed)],
                                  stdout=open(OUT / f"seed{seed}.brains.txt", "w"), stderr=subprocess.STDOUT)
        running.append((world, brains))
    try:
        for world, brains in running:
            while brains.poll() is None and world.poll() is None:
                time.sleep(1)
            time.sleep(3)
    finally:
        for pair in running:
            for p in pair:
                if p.poll() is None:
                    p.terminate()
    show()


main()
