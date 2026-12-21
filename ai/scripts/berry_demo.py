"""First "is this even working" run: blank brains in the stub berry field.

    python scripts/berry_demo.py --ticks 6000

Prints berries eaten, average reward and average feelings per block of ticks.
No graphics: this exercises the AI core only.
"""
import argparse
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from aiworld.population import Population  # noqa: E402
from aiworld.stubworld import BerryField  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ticks", type=int, default=6000)
    ap.add_argument("--agents", type=int, default=100)
    ap.add_argument("--block", type=int, default=500)
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()
    pop = Population(seed=args.seed)
    pop.seed(args.agents)
    world = BerryField(pop, seed=args.seed)
    print(f"{pop.alive.sum()} agents, {pop.brain.P} brain weights each")
    t0 = time.time()
    done = 0
    while done < args.ticks:
        eaten0, drunk0 = world.eaten, world.drunk
        rewards = []
        for _ in range(args.block):
            world.run(1, time_of_day=3600.0)   # keep it daytime for this test
            rewards.append(pop.last_reward[pop.alive].mean())
        done += args.block
        a = pop.alive
        print(f"tick {done:6d} | eaten {world.eaten - eaten0:4d} drunk {world.drunk - drunk0:4d} "
              f"| reward {np.mean(rewards):+.4f} | stomach {pop.body.stomach[a].mean():.2f} "
              f"water {pop.body.water[a].mean():.2f} | alive {a.sum()} | {done / (time.time() - t0):.0f} ticks/s")


if __name__ == "__main__":
    main()
