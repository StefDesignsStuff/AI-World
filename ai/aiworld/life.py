"""One AI's life on the real planet: a Population of one, tied to a body in Godot, that can be
saved and go on later. Used by scripts/live_ai.py (the game starts that)."""
from __future__ import annotations

import os
import pickle
from collections import deque
from pathlib import Path

import numpy as np

from .drives import FEELINGS
from .godot_link import GodotLink
from .interface import ACTION_DIM, ACTIONS, SENSOR_DIM, TRIGGER_THRESHOLD, VISION_SLICE
from .population import Population
from .replay import ReplayBuffer, Window
from .tuning import load as load_tuning

SAVE_VERSION = 1      # raise it when old lives can't go on: they are kept aside, not thrown away
NAMES = ("Ama", "Bo", "Cleo", "Dov", "Eno", "Fia", "Gus", "Hana", "Ivo", "Juna", "Kip", "Lio",
         "Mika", "Noa", "Oro", "Pip", "Rue", "Sol", "Tavi", "Uma", "Wren", "Yara", "Zeb")
HOMES = 8             # so many different places to be born
FULL_KCAL = 800.0     # as full_stomach_kcal in tuning.cfg
TRIGGERS = {"grab": "grabbing", "eat": "eating", "drop": "letting go", "throw": "throwing", "hit": "hitting",
            "jump": "jumping", "crouch": "kneeling", "run": "running", "attach": "pressing together"}


class OneLife:
    def __init__(self, seed: int, world: int = 0):
        self.seed, self.world = seed, world
        self.pop = Population(seed=seed, capacity=2)     # one, and a spare place
        self.pop.seed(1)
        self.name = NAMES[seed % len(NAMES)]
        self.action = np.zeros(ACTION_DIM, np.float32)
        self.pos: list[float] | None = None
        self.day_fraction = 0.5
        self.hours: list[dict] = []        # what every hour of its life brought
        self.kcal = self.gulps = self.reward = 0.0
        self.cause = ""
        self._mood = np.zeros(len(FEELINGS))
        self._recent = deque(maxlen=40)
        self._new_hour()

    # ------------------------------------------------------------------ living
    @property
    def ticks(self) -> int:
        return self.pop.ticks

    @property
    def age_hours(self) -> float:
        """Hours lived on the clock (its body ages life_speed times faster)."""
        return self.pop.sim_time / 3600.0

    @property
    def alive(self) -> bool:
        return bool(self.pop.alive[0])

    def hello(self) -> dict:
        return {"name": self.name, "colour": [float(c) for c in self.pop.ph.colour[0]],
                "pos": self.pos, "needs_home": self.pos is None, "home": self.seed % HOMES,
                "day_fraction": self.day_fraction}

    def tick(self, link: GodotLink, debug: bool = False) -> None:
        pop = self.pop
        frame, ev = link.step(self.action, int(pop.ph.rays[0]), float(pop.ph.eyesight[0]),
                              asleep=bool(pop.drives.asleep[0]), day_seconds=pop.sec_per_day,
                              debug=debug, show=self.show())
        self.pos, self.day_fraction = link.pos, link.day_fraction
        water = float(pop.body.water[0])
        out, log = pop.tick(frame, ev, link.time_of_day)
        self.action = out.values[0]
        for e in log:
            if e["event"] == "death":
                self.cause = e["cause"]
        kcal, gulp = float(ev.ate_kcal[0]) * FULL_KCAL, float(ev.drank[0])
        self.kcal += kcal
        self.gulps += gulp > link.juice + 1e-6
        h = self.hour
        h["kcal"] += kcal
        h["bites"] += kcal > 0
        h["water"] += max(0.0, min(gulp, 1.0 - water))
        h["asleep"] += bool(pop.drives.asleep[0]) / 7200.0
        h["reward"] += float(pop.last_reward[0])
        self._mood += 0.05 * (np.array([pop.drives.last[k][0] for k in FEELINGS]) - self._mood)
        if self.ticks % 7200 == 0:
            self.hours.append(self.hour)
            self._new_hour()

    def _new_hour(self):
        self.hour = {"kcal": 0.0, "bites": 0, "water": 0.0, "asleep": 0.0, "reward": 0.0}

    def forget_red(self) -> None:
        """For experiments: no inborn reactions to anything it sees."""
        R = self.pop.brain.view("R")
        R[:, :, VISION_SLICE] = 0.0
        R[:, :, self.pop.nerve.dots] = 0.0

    # ------------------------------------------------------------------ for the screen
    def show(self) -> dict:
        return about(self.pop, 0, self.action, self._mood) | {
            "name": self.name, "hours": self.age_hours, "kcal": self.kcal, "kcal_hour": self.hour["kcal"],
            "kcal_before": self.hours[-1]["kcal"] if self.hours else -1.0, "gulps": int(self.gulps)}

    # ------------------------------------------------------------------ saving
    def save(self, path: str | Path) -> None:
        """Write to a second file first, so a crash halfway can't eat a life."""
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        with open(tmp, "wb") as f:
            pickle.dump({"version": SAVE_VERSION, "senses": SENSOR_DIM, "inputs": self.pop.D,
                         "actions": ACTION_DIM, "life": self}, f, protocol=pickle.HIGHEST_PROTOCOL)
        os.replace(tmp, path)

    @staticmethod
    def load(path: str | Path, world: int = 0) -> "OneLife | None":
        """The saved life, or None if there is none that can go on. (Only open your own files:
        a pickle can run code.)"""
        path = Path(path)
        if not path.exists():
            return None
        try:
            with open(path, "rb") as f:
                d = pickle.load(f)
            fits = (d["version"], d["senses"], d["actions"]) == (SAVE_VERSION, SENSOR_DIM, ACTION_DIM)
            life = d["life"] if fits else None
            fits = fits and life.pop.D == Population(capacity=1).D
            if fits:
                catch_up(life.pop)
        except Exception as e:      # a file from an older version of the code can fail in any way
            print("could not read the saved life:", repr(e), flush=True)
            fits = False
        if not fits:
            os.replace(path, path.with_suffix(".old.pkl"))
            return None
        if life.world != world:
            life.pos, life.world = None, world      # another planet: find a new home there
        return life


def about(p: Population, s: int, a: np.ndarray, mood: np.ndarray) -> dict:
    """What the screen says about the agent in slot s."""
    b = p.body
    asleep = bool(p.drives.asleep[s])
    doing = ["sleeping"] if asleep else [
        word for name, word in TRIGGERS.items() if a[ACTIONS.index(name)] > TRIGGER_THRESHOLD]
    if not asleep and abs(a[0]) > 0.15:
        doing.insert(0, "walking" if a[0] > 0 else "backing off")
    order = np.argsort(-np.abs(mood))[:3]
    return {"sex": "boy" if p.ph.male[s] else "girl",
            "full": float(np.clip(b.stomach[s], 0, 1)), "fat": float(b.fat[s]), "water": float(b.water[s]),
            "temp": float(b.temp[s]), "health": float(b.vital_health()[s]),
            "tired": float(np.clip(p.drives.sleep_pressure[s], 0, 1)), "asleep": asleep, "doing": doing,
            "feels": [[FEELINGS[k], float(mood[k])] for k in order if abs(mood[k]) > 1e-4],
            "lessons": int(p.brain.adam_t[s])}


def catch_up(pop: Population) -> None:
    """A life saved by an older version goes on with today's code. It keeps its brain and body,
    but if its memories of the day were written down differently, it starts a fresh day."""
    now = load_tuning()
    for name, section in now.items():
        for key, value in section.items():
            pop.t[name].setdefault(key, value)
    pop.brain.lr *= now.brain.base_lr / pop.t.brain.base_lr      # lessons are as big as today's
    pop.t["brain"]["base_lr"] = now.brain.base_lr
    d, w, r = pop.drives, pop.window, pop.replay
    if not hasattr(d, "chill"):
        d.chill, d.swelter = (np.full(pop.capacity, np.nan, np.float32) for _ in range(2))
    if not hasattr(pop, "learns"):
        pop.learns = np.ones(pop.capacity, bool)
    if w.logp.shape != w.A.shape:
        pop.window = Window(w.T, pop.capacity, pop.D, pop.A, w.m0.shape[1])
        pop.window.m0[:] = pop.brain.memory
        pop.replay = ReplayBuffer(r.K, r.T, pop.capacity, pop.D, pop.A, w.m0.shape[1])
