"""Everyone together: slots, births, deaths, pregnancy, feelings, brains, learning, sleep.

One call per brain tick:
    actions, log = pop.tick(sensors, events, time_of_day)
The world fills `sensors` (vision/hearing/touch), the core fills the body-feelings block,
picks actions for awake agents, learns, and replays memories for sleepers.
"""
from __future__ import annotations

import numpy as np

from . import tuning as tuning_mod
from .body import Bodies
from .brain import BrainBatch
from .drives import COLLAPSE, Drives
from .eyenerve import from_tuning as eye_nerve
from .genome import SEX_X, SEX_Y, Genome, GenomeSpec, fertility_between, genetic_distance
from .interface import (ACTION_DIM, MAX_RAYS, ActionFrame, input_mask,
                        SensorFrame, WorldEvents, action_index)
from .replay import ReplayBuffer, UsualReward, Window
from .species import SEED_SPECIES, birth_habits, eye_instincts, starter_instincts
from .traits import Phenotypes

STIR = 0.3   # a possessed sleeper wakes when told to do anything stronger than this


class Population:
    def __init__(self, tuning=None, seed: int = 0, capacity: int | None = None):
        self.t = tuning or tuning_mod.load()
        self.rng = np.random.default_rng(seed)
        b = self.t.brain
        self.capacity = cap = capacity or self.t.population.capacity
        self.nerve = eye_nerve(self.t)
        self.D, self.A = self.nerve.dim, ACTION_DIM     # what the brain sees: the senses after the eye nerve
        self.brain = BrainBatch(cap, self.D, b.max_hidden, b.max_memory, self.A,
                                min_log_std=b.min_log_std, max_log_std=b.max_log_std,
                                seeing_rate=b.seeing_rate)
        self.brain.surprise[:] = self.nerve.surprise_weight()
        self.spec = GenomeSpec.from_tuning(self.t, self.brain.layout)
        self.ph = Phenotypes(cap, self.spec, self.t)
        self.body = Bodies(cap, self.t)
        self.drives = Drives(cap, self.t)
        self.window = Window(b.window, cap, self.D, self.A, b.max_memory)
        self.usual = UsualReward(cap, b.usual_reward_rate)
        r = self.t.replay
        self.replay = ReplayBuffer(r.windows_per_agent, b.window, cap, self.D, self.A, b.max_memory)
        self.alive = np.zeros(cap, bool)
        self.learns = np.ones(cap, bool)       # False = nothing it lives through changes its brain (tests)
        self.genomes: list[Genome | None] = [None] * cap
        self.agent_id = np.full(cap, -1, np.int64)
        self.mum_id = np.full(cap, -1, np.int64)
        self.dad_id = np.full(cap, -1, np.int64)
        self.species = np.full(cap, -1, np.int32)
        self.generation = np.zeros(cap, np.int32)
        self.mate_cooldown = np.zeros(cap, np.float64)   # sim seconds until mating can feel good again
        self.pregnant = np.zeros(cap, bool)
        self.preg_left = np.zeros(cap, np.float64)
        self.preg_child: list[tuple | None] = [None] * cap
        self.next_id = 0
        self.ticks = 0
        self.sim_time = 0.0
        self.prev_pred = np.zeros((cap, self.D), np.float32)
        self.pred_err = np.zeros(cap, np.float32)
        self.last_reward = np.zeros(cap, np.float32)
        self.species_base: list[np.ndarray] = []
        self.log: list[dict] = []
        self.sec_per_day = self.t.time.day_hours * 3600.0

    # ================================================================== slots
    def free_slot(self) -> int | None:
        free = np.flatnonzero(~self.alive)
        return int(free[0]) if free.size else None

    def _place(self, slot: int, genome: Genome, *, species: int, mum=-1, dad=-1, adult=False, gen=0):
        self.genomes[slot] = genome
        self.alive[slot] = True
        self.agent_id[slot] = self.next_id
        self.next_id += 1
        self.mum_id[slot], self.dad_id[slot] = mum, dad
        self.species[slot] = species
        self.generation[slot] = gen
        self.learns[slot] = True
        self.pregnant[slot] = False
        self.preg_child[slot] = None
        self.mate_cooldown[slot] = 0.0
        self.ph.express(slot, genome, self.rng)
        ph = self.ph
        lr = self.t.brain.base_lr * float(ph.learning_speed[slot])
        self.brain.set_agent(slot, genome.birth_wiring(), hidden=int(ph.hidden_units[slot]),
                             memory=int(ph.memory_units[slot]), input_mask=self.nerve.around(input_mask(int(ph.rays[slot])), 1.0), lr=lr)
        self.body.born(slot, ph, adult=adult, rng=self.rng)
        self.drives.born(slot, ph.look[slot])
        self.replay.clear(slot)
        self.usual.born(slot)
        self.window.reset[self.window.k, slot] = 1.0
        self.prev_pred[slot] = 0.0

    # ================================================================== founders
    def seed(self, n: int | None = None, n_species: int | None = None):
        """Generation one: ~3 seed species, adults, blank random brains + starter instincts."""
        n = n or self.t.population.start_agents
        n_species = n_species or self.t.population.seed_species
        profiles = [SEED_SPECIES[i % len(SEED_SPECIES)] for i in range(n_species)]
        self.species_base = [self.brain.random_wiring(self.rng, self.t.brain.init_weight_scale) for _ in profiles]
        for w in self.species_base:
            for name, values in birth_habits().items():
                lo, hi, _ = self.brain.offsets[name]
                w[lo:hi] = values
        a, b_, shape = self.brain.offsets["R"]
        for i in range(n):
            s = i % n_species
            prof = profiles[s]
            sex = SEX_Y if i % 2 else SEX_X
            g = Genome.founder(self.spec, self.rng, sex=sex, trait_means=prof["traits"],
                               mendel_freqs=prof.get("mendel"), marker_mean=prof["markers"],
                               base_wiring=self.species_base[s])
            # instincts depend on how many rays this body has
            rays = self._rays_for(g)
            g.wiring[:, a:b_] = (self.nerve.around(starter_instincts(rays), 0.0) + eye_instincts(self.nerve)).ravel()[None, :]
            slot = self.free_slot()
            self._place(slot, g, species=s, adult=True)
            self._log("founder", slot)

    def _rays_for(self, g: Genome) -> int:
        from .traits import MIN_RAYS, TRAIT_RANGES, _sigmoid
        s = g.trait_scores(self.spec)[self.spec.trait_index["vision_rays"]]
        lo, hi = TRAIT_RANGES["vision_rays"]
        v = lo + (hi - lo) * _sigmoid(s)
        return int(round(MIN_RAYS + (MAX_RAYS - MIN_RAYS) * v))

    # ================================================================== family
    def is_kid_of(self, parents: np.ndarray, kids: np.ndarray) -> np.ndarray:
        pid = self.agent_id[parents]
        return ((self.mum_id[kids] == pid) | (self.dad_id[kids] == pid)).astype(np.float32)

    def babies(self) -> np.ndarray:
        return (self.alive & (self.body.age_years() < 1.0)).astype(np.float32)

    def slot_of(self, agent_id: int) -> int | None:
        s = np.flatnonzero(self.alive & (self.agent_id == agent_id))
        return int(s[0]) if s.size else None

    # ================================================================== the tick
    def tick(self, sensors: SensorFrame | np.ndarray, events: WorldEvents | None = None,
             time_of_day: float | None = None, forced_actions: dict[int, np.ndarray] | None = None):
        """Advance one brain tick. `forced_actions` = possession: those slots do what Stef
        does, and the agent remembers it as its own choice and learns from it. It still gets
        tired and falls asleep; moving wakes it up again."""
        t = self.t
        dt = t.time.tick_seconds
        ev = events or WorldEvents()
        x = (sensors.values if isinstance(sensors, SensorFrame) else sensors).astype(np.float32, copy=True)
        if time_of_day is None:
            time_of_day = self.sim_time % self.sec_per_day
        alive = self.alive.copy()
        log_start = len(self.log)
        # ---------------- body
        died = self.body.tick(dt, alive, self.ph, self.ph.hidden_units, self.ph.memory_units, ev, self.drives.asleep)
        # ---------------- social contact
        close, i, j, c = self.drives.meet(ev.neighbors, self.ph, dt)
        pairs = (i, j, c)
        babies = self.babies()
        mother_near = np.zeros(self.capacity, bool)
        if len(i):
            mum_pair = (self.mum_id[i] == self.agent_id[j]) & (c > 0.5)
            mother_near[i[mum_pair]] = True
        # ---------------- kills -> guilt (before deaths so familiarity still counts)
        if ev.kills is not None:
            for killer, victim in np.asarray(ev.kills, int).reshape(-1, 2):
                if alive[killer]:
                    self.drives.on_kill(killer, victim, self.ph, self.species[killer] == self.species[victim])
                    self._log("kill", killer, victim=int(self.agent_id[victim]))
        if ev.nursing is not None:
            for m, bb, amt in np.asarray(ev.nursing, np.float32).reshape(-1, 3):
                self.body.nurse(int(m), int(bb), float(amt))
        if ev.practice is not None:
            for s, k, amt in np.asarray(ev.practice, np.float32).reshape(-1, 3):
                self.body.practice(int(s), int(k), float(amt))
        # ---------------- reflexes and sleep
        forced = np.zeros((self.capacity, self.A), np.float32)
        possessed = np.zeros(self.capacity, bool)
        for slot, act in (forced_actions or {}).items():
            if alive[slot]:
                forced[slot] = np.asarray(act, np.float32)
                possessed[slot] = True
        startled = self.drives.startle(x, self.ph, alive)
        self.drives.settle_startle(dt, self.body.pain)
        prev_actions = self.window.A[self.window.k - 1] if self.window.k > 0 else np.zeros((self.capacity, self.A), np.float32)
        want_sleep = prev_actions[:, action_index("sleep")] > 0.5
        sleepy = self.drives.update_sleep(dt, time_of_day, self.ph, alive, want_sleep, startled, self.body.pain, self.body.temp,
                                          water=self.body.water,
                                          starving=(self.body.stomach <= 0.01) & (self.body.fat < t.drives.wake_fat))
        # a sleeper who is moved by whoever possesses it wakes up
        stir = np.abs(np.delete(forced, action_index("sleep"), axis=1)).max(axis=1) > STIR
        self.drives.wake(possessed & stir & (sleepy < COLLAPSE))
        # ---------------- mating (both want it, close, opposite sexes, adults)
        matings = self._mating(prev_actions, pairs, alive)
        # ---------------- curiosity: how wrong was last tick's guess of these senses?
        light = 1.0 - self.drives.darkness_drive(time_of_day, np.zeros(self.capacity, np.float32))
        holding = np.zeros(self.capacity, np.float32) if ev.holding is None else np.asarray(ev.holding, np.float32)
        baby_cling = babies * (~mother_near)
        self.drives.fill_intero(x, self.body, self.ph, light, sleepy, holding, self.pregnant, baby_cling)
        x = self.nerve.squeeze(x, self.alive)       # from here on: what the brain sees
        m = self.brain.in_mask * self.brain.surprise
        self.pred_err = (((self.prev_pred - x) ** 2) * m).sum(axis=1) / np.maximum(m.sum(axis=1), 1.0)
        reward = self.drives.rewards(dt, ev=ev, body=self.body, ph=self.ph, alive=alive, sleepy=sleepy,
                                     pred_err=self.pred_err, close=close, pairs=pairs,
                                     kin_of=None, kids_of=self.is_kid_of, babies=babies,
                                     mother_near=mother_near, matings=matings)
        self.last_reward = reward
        # ---------------- deaths (after rewards so the last moment counts)
        for s in died:
            self._die(s, self.body.cause[s])
        # ---------------- learning window bookkeeping
        w = self.window
        if w.k > 0:
            w.R[w.k - 1] = reward
        w.X[w.k] = x
        if w.k == w.T:
            self._learn_window()
            w.restart(self.brain.memory)
        # ---------------- act
        lr_scale, noise = self.drives.deprivation_effects()
        awake = self.alive & ~self.drives.asleep
        # Possessed moves count as the agent's own choice; sleepers lie still.
        actions, info = self.brain.act(x, self.rng, noise_scale=noise,
                                       override=forced * awake[:, None], override_mask=possessed | ~awake,
                                       who=self.alive)
        self.brain.memory[~self.alive] = 0.0
        # startle overrides whatever the brain wanted: flinch and jump away
        st = startled > 0
        out_actions = np.clip(actions, -1.0, 1.0)
        out_actions[st, action_index("jump")] = 1.0
        out_actions[st, action_index("move")] = -1.0
        w.A[w.k] = actions
        w.logp[w.k] = info["logp"]
        w.active[w.k] = awake
        w.k += 1
        # prediction for next tick (curiosity) - with the action actually taken
        self.prev_pred = info["pred"]
        # ---------------- sleepers dream: replay the day
        if self.ticks % t.replay.replay_every_ticks == 0:
            self._sleep_replay()
        # ---------------- pregnancy and births
        self._pregnancies(dt)
        self.ticks += 1
        self.sim_time += dt
        frame = ActionFrame(values=out_actions, asleep=self.drives.asleep.copy(), startled=st)
        return frame, self.log[log_start:]

    # ================================================================== learning
    def _learn_window(self):
        w, b = self.window, self.t.brain
        agents = (w.active.sum(axis=0) > 0) & self.learns
        if not agents.any():
            return
        # Feelings saturate: a bad fall hurts more than a berry pleases, but not 15 times as much.
        # Without this one tumble drowned out the lessons of the next hundred bites.
        most = b.strongest_feeling
        w.R[:] = most * np.tanh(w.R / most)
        w.R[:] = self.usual.subtract(w.R, w.active, w.reset, agents)    # dreams replay this too
        lr_scale, _ = self.drives.deprivation_effects()
        self.brain.learn(w.X, w.A, w.R, w.m0, reset=w.reset, active=w.active,
                         gamma=b.gamma, lam=b.gae_lambda, value_coef=b.value_coef,
                         forward_coef=b.forward_coef, entropy_coef=b.entropy_coef,
                         grad_clip=b.grad_clip, lr_scale=lr_scale, agents=agents.astype(np.float32))
        self.replay.store(w, agents)
        # thinking back to the day's big moments, also while awake
        awake = agents & self.alive & ~self.drives.asleep
        for _ in range(self.t.replay.think_back):
            self._relive(awake)

    def _relive(self, who: np.ndarray):
        b = self.t.brain
        # (no entropy bonus: old moments are for learning from, not for trying new things)
        self.replay.replay_into(self.brain, who, self.rng,
                                gamma=b.gamma, lam=b.gae_lambda, value_coef=b.value_coef,
                                forward_coef=b.forward_coef, entropy_coef=0.0,
                                grad_clip=b.grad_clip)

    def _sleep_replay(self):
        sleepers = self.alive & self.learns & self.drives.asleep & (self.replay.count > 0)
        if not sleepers.any():
            return 0
        r = self.t.replay
        for _ in range(r.replay_batch):
            self._relive(sleepers)
        repaired = self.brain.tidy(sleepers, r.cleanup_decay)
        if repaired:
            self._log("brain_repair", -1, weights=repaired)
        return int(sleepers.sum())

    # ================================================================== life and death
    def _die(self, slot: int, cause: str):
        if not self.alive[slot]:
            return
        self._log("death", slot, cause=cause, age_years=float(self.body.age_years()[slot]))
        self.drives.on_death(slot, self.ph)
        self.alive[slot] = False
        self.pregnant[slot] = False
        self.preg_child[slot] = None
        self.drives.asleep[slot] = False
        self.brain.memory[slot] = 0.0
        # cut the learning window here: no bootstrapping into whoever gets this slot next
        self.window.reset[self.window.k, slot] = 1.0
        self.genomes[slot] = None

    def kill(self, slot: int, cause: str = "killed"):
        """For the world: something killed this agent outright."""
        self.body.cause[slot] = cause
        self._die(slot, cause)

    def _mating(self, prev_actions, pairs, alive) -> np.ndarray:
        got = np.zeros(self.capacity, np.float32)
        self.mate_cooldown = np.maximum(0.0, self.mate_cooldown - self.t.time.tick_seconds)
        i, j, c = pairs
        if not len(i):
            return got
        want = prev_actions[:, action_index("mate")] > 0.5
        adult = self.body.age_years() >= self.t.time.adult_years
        awake = alive & ~self.drives.asleep
        ok = (c > 0.7) & want[i] & want[j] & adult[i] & adult[j] & awake[i] & awake[j] \
            & (~self.ph.male[i]) & self.ph.male[j] \
            & (self.mate_cooldown[i] <= 0) & (self.mate_cooldown[j] <= 0)
        for mum, dad in zip(i[ok], j[ok]):
            if self.mate_cooldown[mum] > 0 or self.mate_cooldown[dad] > 0:
                continue   # already mated this tick
            # feels good once, then a cool-down (else it's an endless reward loop)
            got[mum] = got[dad] = 1.0
            self.mate_cooldown[mum] = self.mate_cooldown[dad] = self.t.population.mate_cooldown_hours * 3600.0
            if self.pregnant[mum] or self.body.fat[mum] < self.t.body.min_fat_for_pregnancy:
                continue
            fert = fertility_between(self.genomes[mum], self.genomes[dad], self.spec, self.t.genome.species_fertility_scale)
            p = 0.05 * fert * float(self.ph.fertility[mum] * self.ph.fertility[dad])
            if self.rng.random() < p:
                child = Genome.child(self.genomes[mum], self.genomes[dad], self.spec, self.rng)
                self.pregnant[mum] = True
                self.preg_left[mum] = self.t.time.pregnancy_days * self.sec_per_day
                self.preg_child[mum] = (child, int(self.agent_id[dad]),
                                        max(self.generation[mum], self.generation[dad]) + 1)
                self._log("conception", int(mum), dad=int(self.agent_id[dad]), fertility=fert)
        return got

    def conceive(self, mum: int, dad: int, rng=None) -> Genome:
        """Directly start a pregnancy (tests / world-driven mating)."""
        child = Genome.child(self.genomes[mum], self.genomes[dad], self.spec, rng or self.rng)
        self.pregnant[mum] = True
        self.preg_left[mum] = self.t.time.pregnancy_days * self.sec_per_day
        self.preg_child[mum] = (child, int(self.agent_id[dad]), max(self.generation[mum], self.generation[dad]) + 1)
        return child

    def _pregnancies(self, dt):
        for mum in np.flatnonzero(self.pregnant & self.alive):
            self.preg_left[mum] -= dt * self.t.time.life_speed
            if self.preg_left[mum] > 0:
                continue
            child, dad_id, gen = self.preg_child[mum]
            self.pregnant[mum] = False
            self.preg_child[mum] = None
            slot = self.free_slot()
            if slot is None:
                self._log("miscarriage", int(mum), reason="population cap")
                continue
            self._place(slot, child, species=int(self.species[mum]), mum=int(self.agent_id[mum]),
                        dad=dad_id, gen=gen)
            self.body.lactating[mum] = 70 * self.sec_per_day
            self._log("birth", slot, mother_slot=int(mum), dad=dad_id, generation=int(gen))

    # ================================================================== inspector
    def _log(self, kind, slot, **extra):
        e = {"t": self.sim_time, "event": kind, "slot": int(slot)}
        if slot >= 0:
            e["agent"] = int(self.agent_id[slot])
        e.update(extra)
        self.log.append(e)

    def inspect(self, slot: int) -> dict:
        """Everything the inspector panel / debug view shows about one agent."""
        g = self.genomes[slot]
        from .body import ORGANS
        from .traits import SKILLS
        return {
            "agent": int(self.agent_id[slot]),
            "alive": bool(self.alive[slot]),
            "sex": "male" if self.ph.male[slot] else "female",
            "species": int(self.species[slot]),
            "generation": int(self.generation[slot]),
            "mum": int(self.mum_id[slot]), "dad": int(self.dad_id[slot]),
            "age_years": float(self.body.age_years()[slot]),
            "looks": g.mendel_phenotype(self.spec) if g else {},
            "dna_mendel_copies": {name: [self.spec.mendelian[name][int(g.mendel[k, j])] for k in (0, 1)]
                                  for j, name in enumerate(self.spec.mendel_names)} if g else {},
            "traits": {t: float(self.ph[t][slot]) for t in self.spec.traits},
            "brain": {"hidden": int(self.ph.hidden_units[slot]), "memory": int(self.ph.memory_units[slot]),
                      "rays": int(self.ph.rays[slot])},
            "organs": {o: float(self.body.health[slot, k]) for k, o in enumerate(ORGANS)},
            "skills": {s: float(self.body.skills[slot, k]) for k, s in enumerate(SKILLS)},
            "feelings": {k: float(v[slot]) for k, v in self.drives.last.items()},
            "asleep": bool(self.drives.asleep[slot]),
            "sleep_pressure": float(self.drives.sleep_pressure[slot]),
            "stomach": float(self.body.stomach[slot]), "fat": float(self.body.fat[slot]),
            "water": float(self.body.water[slot]), "temp": float(self.body.temp[slot]),
            "pregnant": bool(self.pregnant[slot]),
        }

    def species_distances(self) -> np.ndarray:
        """Average genetic distance between living members of each species pair."""
        ids = sorted(set(self.species[self.alive].tolist()))
        out = np.zeros((len(ids), len(ids)))
        for a, sa in enumerate(ids):
            for b, sb in enumerate(ids):
                A = [self.genomes[k] for k in np.flatnonzero(self.alive & (self.species == sa))[:10]]
                B = [self.genomes[k] for k in np.flatnonzero(self.alive & (self.species == sb))[:10]]
                out[a, b] = np.mean([genetic_distance(x, y, self.spec) for x in A for y in B])
        return out
