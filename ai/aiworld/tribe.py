"""Many AIs living together on the real planet: one Population, one message for everybody.
Used by scripts/live_tribe.py (the game starts that with key I)."""
from __future__ import annotations

import json
import os
import pickle
import socket
from pathlib import Path

import numpy as np

from .body import ORGANS
from .drives import FEELINGS
from .interface import ACTION_DIM, DOTS, OWN_SLICE, SENSOR_DIM, WORLD_DIM, SensorFrame, WorldEvents, action_index
from .life import FULL_KCAL, about, catch_up
from .population import Population

SAVE_VERSION = 1
SIGHT = 15.0          # metres, for average eyes
NEAR = 5.0            # metres: closer than this they feel each other's company
MILK_REACH = 0.7      # closeness at which a baby can drink from its mother (1.5 m)
MILK = 0.01           # of a full stomach per tick
HOMES = 8
OWN_DIM = OWN_SLICE.stop - OWN_SLICE.start
FIRST = ("Ama", "Bo", "Cle", "Do", "E", "Fi", "Gu", "Ha", "I", "Ju")
LAST = ("la", "ro", "na", "ki", "mo", "su", "ven", "ri", "ta", "bel")


def name_of(agent_id: int) -> str:
    n = f"{FIRST[agent_id % 10]}{LAST[(agent_id // 10 + agent_id) % 10]}"
    return n if agent_id < 100 else f"{n} {agent_id // 100 + 1}"


def neighbours(pos: np.ndarray, slots: np.ndarray) -> np.ndarray:
    """Pairs (i, j, closeness 0..1) of agents within NEAR metres."""
    d = np.linalg.norm(pos[:, None] - pos[None], axis=2)
    np.fill_diagonal(d, np.inf)
    i, j = np.nonzero(d < NEAR)
    return np.stack([slots[i], slots[j], 1.0 - d[i, j] / NEAR], axis=1)


class TribeLink:
    """The socket to body/ai_tribe.gd. Everybody's moves out, everybody's senses in."""

    def __init__(self, port: int = 8765):
        self.sock = socket.create_connection(("127.0.0.1", port))
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.file = self.sock.makefile("rb", buffering=1 << 20)

    def send(self, msg: dict, blob: bytes | None = None):
        if blob is not None:
            msg["bytes"] = len(blob)
        self.sock.sendall((json.dumps(msg) + "\n").encode() + (blob or b""))

    def answer(self) -> tuple[dict, np.ndarray]:
        line = self.file.readline()
        if not line:
            raise ConnectionError("the world stopped")
        d = json.loads(line)
        blob = self.file.read(d["bytes"])
        if len(blob) < d["bytes"]:
            raise ConnectionError("the world stopped")
        return d, np.frombuffer(blob, np.float32).reshape(len(d["events"]), -1)

    def close(self):
        self.sock.close()


class Tribe:
    def __init__(self, seed: int, agents: int = 100, world: int = 0, capacity: int | None = None):
        self.seed, self.world = seed, world
        self.pop = pop = Population(seed=seed, capacity=capacity or max(agents, round(agents * 1.6)))
        pop.seed(agents)
        cap = pop.capacity
        self.spot = np.arange(cap)                  # which place to be born each one gets
        self.pos = np.full((cap, 3), np.nan)
        self.action = np.zeros((cap, ACTION_DIM), np.float32)
        self.day_fraction: float | None = None
        self.kcal, self.gulps = np.zeros(cap), np.zeros(cap)
        self.bites = np.zeros(cap, int)
        self.kcal_hour, self.kcal_before = np.zeros(cap), np.full(cap, -1.0)
        self.born_at = np.zeros(cap)                # hours on the clock
        self.mood = np.zeros((cap, len(FEELINGS)))
        self.births = self.deaths = 0
        self.watch = 0
        self.news: list[dict] = []                  # births and deaths the world has to hear about
        self.causes: dict[int, str] = {}            # slot -> how its last owner died

    @property
    def hours(self) -> float:
        return self.pop.sim_time / 3600.0

    @property
    def alive(self) -> int:
        return int(self.pop.alive.sum())

    def _who(self, s: int) -> dict:
        return {"slot": int(s), "name": name_of(int(self.pop.agent_id[s])),
                "colour": [float(c) for c in self.pop.ph.colour[s]]}

    def hello(self) -> dict:
        new = self.day_fraction is None
        people = []
        for s in np.flatnonzero(self.pop.alive):
            e = self._who(s)
            e |= {"spot": int(self.spot[s])} if new or np.isnan(self.pos[s, 0]) else {"pos": self.pos[s].tolist()}
            people.append(e)
        out = {"people": people, "needs_home": new, "home": self.seed % HOMES}
        return out if new else out | {"day_fraction": self.day_fraction}

    # ------------------------------------------------------------------ living
    def tick(self, link: TribeLink) -> None:
        pop = self.pop
        ids = np.flatnonzero(pop.alive)
        asleep = pop.drives.asleep[ids]
        moves = self.action[ids]
        moves[asleep] = 0.0         # sleepers lie down with their eyes shut, whatever anyone wants
        moves[asleep, action_index("sleep")] = 1.0
        msg = {"ids": ids.tolist(), "rays": pop.ph.rays[ids].astype(int).tolist(), "dots": DOTS,
               "sight": (SIGHT * pop.ph.eyesight[ids]).tolist(), "asleep": asleep.tolist(),
               "deaths": [e for e in self.news if "cause" in e], "births": [e for e in self.news if "mum" in e]}
        self.news = []
        if self.watch in ids:
            msg |= {"show": self.show(self.watch), "show_slot": int(self.watch)}
        link.send(msg, moves.astype(np.float32).tobytes())
        d, senses = link.answer()
        self.watch = int(d["watch"])
        self.pos[ids] = d["pos"]

        frame = SensorFrame.empty(pop.capacity)
        frame.values[ids, :WORLD_DIM] = senses[:, :WORLD_DIM]
        frame.values[ids, OWN_SLICE] = senses[:, WORLD_DIM:WORLD_DIM + OWN_DIM]
        ev = self._events(ids, d["events"])
        ev.neighbors = neighbours(self.pos[ids], ids)
        ev.nursing = self._milk(ev.neighbors)
        self.day_fraction = float(d["events"][0]["day_fraction"])
        out, log = pop.tick(frame, ev, (self.day_fraction - 0.25) % 1.0 * pop.sec_per_day)
        self.action = out.values

        kcal = ev.ate_kcal * FULL_KCAL
        self.kcal += kcal
        self.kcal_hour += kcal
        self.bites += kcal > 0
        juice = np.zeros(pop.capacity)
        juice[ids] = [e.get("juice", 0.0) for e in d["events"]]
        self.gulps += ev.drank > juice + 1e-6
        self.mood += 0.05 * (np.stack([pop.drives.last[k] for k in FEELINGS], axis=1) - self.mood)
        for e in log:
            if e["event"] == "death":
                self.deaths += 1
                self.causes[e["slot"]] = e["cause"]
                self.news.append({"slot": e["slot"], "cause": e["cause"]})
            elif e["event"] == "birth":
                self._born(e["slot"], e["mother_slot"])
        if pop.ticks % 7200 == 0:
            self.kcal_before, self.kcal_hour = self.kcal_hour, np.zeros(pop.capacity)

    def _born(self, slot: int, mum: int):
        self.births += 1
        for a in (self.kcal, self.gulps, self.bites, self.kcal_hour, self.mood, self.action):
            a[slot] = 0
        self.kcal_before[slot] = -1.0
        self.born_at[slot] = self.hours
        self.pos[slot] = self.pos[mum]
        self.news.append(self._who(slot) | {"mum": int(mum)})

    def _events(self, ids: np.ndarray, events: list[dict]) -> WorldEvents:
        cap = self.pop.capacity
        ev = WorldEvents()
        for name in ("ate_kcal", "drank", "ambient_temp", "light", "effort", "holding", "body_temp"):
            a = np.full(cap, {"ambient_temp": 20.0, "body_temp": np.nan}.get(name, 0.0), np.float32)
            a[ids] = [e[name] for e in events]
            setattr(ev, name, a)
        ev.ate_vitamins = ev.ate_kcal * 0.25
        ev.damage = np.zeros((cap, len(ORGANS)), np.float32)
        for s, e in zip(ids, events):
            ev.damage[s, ORGANS.index("skin_fat")] = 0.02 * e["hurt"]
            for organ, lost in e["damage"].items():
                ev.damage[s, ORGANS.index(organ)] += lost
        return ev

    def _milk(self, near: np.ndarray) -> np.ndarray | None:
        """A hungry baby right next to its mother drinks."""
        pop = self.pop
        babies = pop.babies() > 0
        if not babies.any() or not len(near):
            return None
        i, j, c = near[:, 0].astype(int), near[:, 1].astype(int), near[:, 2]
        ok = babies[j] & (c > MILK_REACH) & (pop.mum_id[j] == pop.agent_id[i]) & (pop.body.stomach[j] < 0.9)
        return np.stack([i[ok], j[ok], np.full(ok.sum(), MILK)], axis=1) if ok.any() else None

    # ------------------------------------------------------------------ for the screen
    def show(self, s: int) -> dict:
        return about(self.pop, s, self.action[s], self.mood[s]) | {
            "name": name_of(int(self.pop.agent_id[s])), "hours": self.hours - float(self.born_at[s]),
            "kcal": float(self.kcal[s]), "kcal_hour": float(self.kcal_hour[s]),
            "kcal_before": float(self.kcal_before[s]), "gulps": int(self.gulps[s]),
            "alive": self.alive, "births": self.births, "deaths": self.deaths}

    # ------------------------------------------------------------------ saving
    def save(self, path: str | Path, wait: bool = True) -> None:
        """Hundreds of MB. wait=False: a copy of this program writes it while life goes on
        (Linux; elsewhere it waits)."""
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            while os.waitpid(-1, os.WNOHANG)[0]:     # earlier copies that are done
                pass
        except (ChildProcessError, AttributeError):
            pass
        child = 0 if wait or not hasattr(os, "fork") else os.fork()
        if child:
            return
        try:
            tmp = path.with_suffix(".tmp" if wait else ".tmp2")
            with open(tmp, "wb") as f:
                pickle.dump({"version": SAVE_VERSION, "senses": SENSOR_DIM, "inputs": self.pop.D,
                             "actions": ACTION_DIM, "tribe": self}, f, protocol=pickle.HIGHEST_PROTOCOL)
            os.replace(tmp, path)
        finally:
            if not wait and hasattr(os, "fork"):
                os._exit(0)

    @staticmethod
    def load(path: str | Path, world: int = 0) -> "Tribe | None":
        """The saved tribe, or None if there is none that can go on. (Only open your own files:
        a pickle can run code.)"""
        path = Path(path)
        if not path.exists():
            return None
        tribe = None
        try:
            with open(path, "rb") as f:
                d = pickle.load(f)
            if (d["version"], d["senses"], d["actions"]) == (SAVE_VERSION, SENSOR_DIM, ACTION_DIM) \
                    and d["inputs"] == Population(capacity=1).D:
                tribe = d["tribe"]
                catch_up(tribe.pop)
        except Exception as e:      # a file from an older version of the code can fail in any way
            print("could not read the saved tribe:", repr(e), flush=True)
            tribe = None
        if tribe is None or not tribe.alive:
            os.replace(path, path.with_suffix(".old.pkl"))
            return None
        if tribe.world != world:
            tribe.pos[:], tribe.day_fraction, tribe.world = np.nan, None, world     # a new home there
            tribe.spot[np.flatnonzero(tribe.pop.alive)] = np.arange(tribe.alive)
        return tribe
