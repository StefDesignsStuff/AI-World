"""A tiny flat stand-in world so the brains can be tested before the real planet exists.

Flat square (wraps at the edges), berry bushes that regrow, a freshwater pond, other agents.
It fills the same SensorFrame / WorldEvents the Godot world will fill, and reads the same
ActionFrame, so swapping it for the real planet later changes nothing in the AI core.
Not a game world: no physics, no rope, no fire. Just enough to see learning happen.
"""
from __future__ import annotations

import numpy as np

from .interface import (DOTS, DOTS_SLICE, GAZE_SLICE, RAY_DIM, SMELL_FEATURES, SMELL_SLICE, SensorFrame, WorldEvents,
                        action_index, dot_places, ray_index, touch_index)

BERRY_RGB = np.array([0.9, 0.1, 0.2], np.float32)
WATER_RGB = np.array([0.1, 0.3, 0.9], np.float32)

GRASS_RGB = np.array([0.2, 0.35, 0.15], np.float32)
EYE_HEIGHT = 1.5
# Eye limits in radians, as in tuning.cfg: half the wide view, half the focus, aim.
WIDE = np.deg2rad([80.0, 50.0])
TIGHT, LOOSE = np.deg2rad(3.0), np.deg2rad(30.0)
MOST_BORROWED = 0.8
AIM_LIMIT = np.deg2rad([70.0, 50.0])


class BerryField:
    def __init__(self, pop, size: float = 60.0, n_berries: int = 120, seed: int = 0,
                 fov_degrees: float = 160.0, sight: float = 15.0, pond_radius: float = 4.0,
                 regrow_seconds: float = 600.0):
        self.pop = pop
        self.size = size
        self.rng = np.random.default_rng(seed)
        cap = pop.capacity
        self.pos = self.rng.uniform(size * 0.3, size * 0.7, (cap, 2)).astype(np.float32)
        self.heading = self.rng.uniform(-np.pi, np.pi, cap).astype(np.float32)
        self.berries = self.rng.uniform(0, size, (n_berries, 2)).astype(np.float32)
        self.berry_ready = np.ones(n_berries, bool)
        self.berry_timer = np.zeros(n_berries, np.float32)
        self.pond = np.array([size * 0.5, size * 0.5], np.float32)
        self.pond_radius = pond_radius
        self.fov = np.deg2rad(fov_degrees)
        self.sight = sight
        self.wide_at, self.focus_at, self.turn_to_go = dot_places()
        self.aim = np.zeros((cap, 2), np.float32)      # where the focus points (right, up)
        self.borrowed = np.zeros(cap, np.float32)      # 0 all dots wide .. 1 most in the focus
        self.focus_size = np.ones(cap, np.float32)     # 0 tight .. 1 wide
        self.regrow = regrow_seconds
        self.eaten = 0
        self.drunk = 0
        self._events = WorldEvents()

    def spawn_near(self, slot: int, other: int):
        self.pos[slot] = self.pos[other] + self.rng.normal(0, 0.5, 2)
        self.heading[slot] = self.rng.uniform(-np.pi, np.pi)

    def _wrap(self, d):
        return (d + self.size / 2) % self.size - self.size / 2

    def sense(self) -> tuple[SensorFrame, WorldEvents]:
        pop = self.pop
        cap = pop.capacity
        frame = SensorFrame.empty(cap)
        x = frame.values
        alive = pop.alive
        objs = [self.berries[self.berry_ready]]
        rgb = [np.repeat(BERRY_RGB[None], objs[0].shape[0], 0)]
        size = [np.full(objs[0].shape[0], 0.1, np.float32)]
        kin = [np.zeros(objs[0].shape[0], np.float32)]
        marks = [np.zeros((objs[0].shape[0], 3), np.float32)]
        owner = [np.full(objs[0].shape[0], -1)]
        a_idx = np.flatnonzero(alive)
        objs.append(self.pos[a_idx]); rgb.append(pop.ph.colour[a_idx]); size.append(np.full(a_idx.size, 0.5, np.float32))
        kin.append(np.ones(a_idx.size, np.float32)); marks.append(pop.ph.look[a_idx]); owner.append(a_idx)
        objs.append(self.pond[None]); rgb.append(WATER_RGB[None]); size.append(np.array([1.0], np.float32))
        kin.append(np.zeros(1, np.float32)); marks.append(np.zeros((1, 3), np.float32)); owner.append(np.array([-2]))
        O = np.concatenate(objs); RGB = np.concatenate(rgb); S = np.concatenate(size)
        K = np.concatenate(kin); MK = np.concatenate(marks); OWN = np.concatenate(owner)
        rel = self._wrap(O[None, :, :] - self.pos[:, None, :])          # [cap, n_obj, 2]
        dist = np.linalg.norm(rel, axis=2)
        dist[:, OWN == -2] = np.maximum(0.0, dist[:, OWN == -2] - self.pond_radius)
        ang = np.arctan2(rel[..., 1], rel[..., 0]) - self.heading[:, None]
        ang = (ang + np.pi) % (2 * np.pi) - np.pi
        me = OWN[None, :] == np.arange(cap)[:, None]
        rays = pop.ph.rays
        sight = self.sight * pop.ph.eyesight
        for n in a_idx:
            nr = int(rays[n])
            width = self.fov / nr
            k = np.floor((ang[n] + self.fov / 2) / width).astype(int)
            ok = (k >= 0) & (k < nr) & (dist[n] < sight[n]) & ~me[n]
            best = np.full(nr, -1)
            bd = np.full(nr, np.inf)
            for o in np.flatnonzero(ok):
                if dist[n, o] < bd[k[o]]:
                    bd[k[o]] = dist[n, o]
                    best[k[o]] = o
            for r in range(nr):
                base = r * RAY_DIM
                o = best[r]
                if o < 0:
                    x[n, base + 1] = 1.0
                    continue
                x[n, base: base + RAY_DIM] = (1.0, bd[r] / sight[n], *RGB[o], S[o], K[o], *MK[o], 0.0)
            self._dots(x[n, DOTS_SLICE].reshape(DOTS, -1), n, ang[n], dist[n], RGB, S,
                       (dist[n] < sight[n]) & ~me[n])
        x[:, GAZE_SLICE] = np.column_stack([self.aim / AIM_LIMIT, self.borrowed, self.focus_size])
        # touch: something right next to me
        x[:, touch_index("torso", "temperature")] = 0.5
        # smell, no wind here: same spreading and same nose as body/smell.gd
        share = 1.0 / (4 * np.pi * np.maximum(dist, 0.3))
        share[me] = 0.0
        ready = objs[0].shape[0]
        air = np.zeros((cap, len(SMELL_FEATURES)), np.float32)
        air[:, 0] = share[:, :ready].sum(1)       # fruit
        air[:, 3] = share[:, OWN == -2].sum(1)    # damp
        air[:, 7] = share[:, OWN >= 0].sum(1)     # other bodies
        x[:, SMELL_SLICE] = np.clip(np.log1p(air / 0.01) / np.log1p(10.0 / 0.01), 0.0, 1.0)
        # neighbors for social feelings
        ag = self.pos[a_idx]
        rel_a = self._wrap(ag[None] - ag[:, None])
        da = np.linalg.norm(rel_a, axis=2)
        ii, jj = np.nonzero((da < 5.0) & (da > 0))
        nb = np.stack([a_idx[ii], a_idx[jj], 1.0 - da[ii, jj] / 5.0], axis=1) if ii.size else np.zeros((0, 3))
        ev = self._events
        ev.neighbors = nb
        return frame, ev

    def _focus_radius(self):
        return (TIGHT * (LOOSE / TIGHT) ** self.focus_size)[:, None]

    def _dots(self, out, n, ang, dist, rgb, size, near):
        """The lidar dots of agent n: things are balls lying on flat ground."""
        lent = (self.turn_to_go < self.borrowed[n] * MOST_BORROWED)[:, None]
        at = np.where(lent, self.aim[n] + self.focus_at * self._focus_radius()[n], self.wide_at * WIDE)
        down = np.maximum(-np.sin(at[:, 1]), 1e-6)
        reach = np.minimum(EYE_HEIGHT / down, self.sight * self.pop.ph.eyesight[n])
        ground = reach < self.sight * self.pop.ph.eyesight[n]
        out[:, 0] = 1.0
        out[:, 1:] = np.where(ground[:, None], GRASS_RGB, 0.0)
        for o in np.flatnonzero(near):
            r = size[o] * 0.8
            away = np.hypot(dist[o], EYE_HEIGHT - r)
            up = -np.arctan2(EYE_HEIGHT - r, dist[o])
            hit = (np.hypot(at[:, 0] - ang[o], at[:, 1] - up) < np.arctan2(r, away)) & (away < reach + r)
            reach[hit] = away
            out[hit, 1:] = rgb[o]
            ground |= hit
        out[ground, 0] = np.minimum(1.0, reach[ground] / (self.sight * self.pop.ph.eyesight[n]))

    def act(self, actions, dt: float):
        """Apply actions, return the events they caused (for the next tick)."""
        pop = self.pop
        cap = pop.capacity
        a = actions.values
        alive = pop.alive & ~actions.asleep
        speed = 1.5 * pop.ph.speed
        push = np.stack([a[:, action_index("aim_side")], a[:, action_index("aim_up")]], 1)
        look = self._focus_radius() * 0.5 * (push - self.aim / WIDE)   # as lidar_eyes.gd
        self.aim = np.clip(self.aim + look * alive[:, None], -AIM_LIMIT, AIM_LIMIT).astype(np.float32)
        for now, name in ((self.borrowed, "borrow"), (self.focus_size, "focus_size")):
            now[:] = np.clip(now + 0.35 * a[:, action_index(name)] * alive, 0, 1)
        self.heading += np.where(alive, a[:, action_index("turn")] * 0.6, 0.0).astype(np.float32)
        step = np.where(alive, a[:, action_index("move")] * speed * dt, 0.0)
        self.pos += np.stack([np.cos(self.heading), np.sin(self.heading)], 1) * step[:, None]
        self.pos %= self.size
        ev = WorldEvents()
        ev.ate_kcal = np.zeros(cap, np.float32)
        ev.ate_vitamins = np.zeros(cap, np.float32)
        ev.drank = np.zeros(cap, np.float32)
        ev.effort = np.abs(a[:, action_index("move")]).astype(np.float32) * 0.5
        eat = actions.triggered("eat") & alive
        for n in np.flatnonzero(eat):
            d = np.linalg.norm(self._wrap(self.berries - self.pos[n]), axis=1)
            d[~self.berry_ready] = np.inf
            b = int(np.argmin(d))
            if d[b] < 1.2:
                self.berry_ready[b] = False
                self.berry_timer[b] = self.regrow
                ev.ate_kcal[n] = 0.08
                ev.ate_vitamins[n] = 0.02
                self.eaten += 1
            elif np.linalg.norm(self._wrap(self.pond - self.pos[n])) < self.pond_radius + 0.5:
                ev.drank[n] = 0.1
                self.drunk += 1
        self.berry_timer -= dt
        regrown = ~self.berry_ready & (self.berry_timer <= 0)
        if regrown.any():
            self.berries[regrown] = self.rng.uniform(0, self.size, (regrown.sum(), 2))
            self.berry_ready[regrown] = True
        self._events = ev
        return ev

    def run(self, ticks: int, time_of_day: float | None = None):
        dt = self.pop.t.time.tick_seconds
        for _ in range(ticks):
            frame, ev = self.sense()
            actions, log = self.pop.tick(frame, ev, time_of_day)
            for e in log:
                if e["event"] == "birth":
                    self.spawn_near(e["slot"], e["mother_slot"])
            self.act(actions, dt)
