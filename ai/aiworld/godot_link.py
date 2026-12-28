"""Talks to the real planet: tools/brain_link_server.gd runs the world, this gives the
AI core its senses and events back. One agent for now (build step 3: "one dumb agent")."""
from __future__ import annotations

import json
import socket

import numpy as np

from .body import ORGANS
from .interface import ACTION_DIM, DOTS, OWN_SLICE, WORLD_DIM, SensorFrame, WorldEvents, action_index


class GodotLink:
    def __init__(self, capacity: int, slot: int = 0, port: int = 8765, sight: float = 15.0):
        self.capacity, self.slot, self.sight = capacity, slot, sight
        self.time_of_day: float | None = None    # seconds since sunrise where the agent is
        self.day_fraction = 0.5                  # 0 = midnight, 0.5 = noon there
        self.pos: list[float] = []
        self.juice = 0.0                         # how much of what it just drank came from fruit
        self.sock = socket.create_connection(("127.0.0.1", port))
        self.file = self.sock.makefile("r")
        self.debug: dict = {}
        self.raw_events: dict = {}

    def step(self, actions: np.ndarray, rays: int, eyesight: float = 1.0, *, debug: bool = False,
             skip_seconds: float = 0.0, asleep: bool = False,
             day_seconds: float = 43200.0, show: dict | None = None) -> tuple[SensorFrame, WorldEvents]:
        """Send one action vector, let the world run one brain tick, return what it feels like.
        `show` = anything the game may put on screen about this agent."""
        assert len(actions) == ACTION_DIM
        if asleep:   # the body lies down with its eyes shut, whatever anyone wants
            actions = np.zeros(ACTION_DIM, np.float32)
            actions[action_index("sleep")] = 1.0
        msg = {"actions": [float(a) for a in actions], "rays": int(rays), "dots": DOTS,
               "sight": float(self.sight * eyesight), "debug": debug, "skip_seconds": skip_seconds,
               "asleep": bool(asleep)}   # eyes shut
        if show:
            msg["show"] = show
        self.send(msg)
        reply = self.file.readline()
        if not reply:
            raise ConnectionError("the world stopped")
        d = json.loads(reply)
        self.debug = d.get("debug", {})
        e = self.raw_events = d["events"]
        self.pos = d["pos"]
        self.juice = e.get("juice", 0.0)
        self.day_fraction = e["day_fraction"]
        self.time_of_day = (e["day_fraction"] - 0.25) % 1.0 * day_seconds    # the planet counts from midnight
        frame = SensorFrame.empty(self.capacity)
        frame.values[self.slot, : WORLD_DIM] = d["senses"]
        frame.values[self.slot, OWN_SLICE] = d["own"]
        ev = WorldEvents()
        for name in ("ate_kcal", "drank", "ambient_temp", "light", "effort", "holding"):
            arr = np.full(self.capacity, 20.0 if name == "ambient_temp" else 0.0, np.float32)
            arr[self.slot] = e[name]
            setattr(ev, name, arr)
        ev.ate_vitamins = ev.ate_kcal * 0.25
        ev.damage = np.zeros((self.capacity, len(ORGANS)), np.float32)
        ev.damage[self.slot, ORGANS.index("skin_fat")] = 0.02 * e["hurt"]
        for organ, lost in e["damage"].items():
            ev.damage[self.slot, ORGANS.index(organ)] += lost
        ev.body_temp = np.full(self.capacity, np.nan, np.float32)
        ev.body_temp[self.slot] = e["body_temp"]
        return frame, ev

    def send(self, msg: dict):
        self.sock.sendall((json.dumps(msg) + "\n").encode())

    def close(self):
        self.sock.close()
