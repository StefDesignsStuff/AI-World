"""Feelings: the rewards that teach the brain what is good and bad.

All rewards come from body and world state, never from something an agent can trigger
directly (anti reward hacking). Genes set how loud each feeling is.
Also handles sleep pressure / body clock, the startle reflex and social memory
(who knows whom, which feeds grief, guilt and learned taste in looks).
"""
from __future__ import annotations

import numpy as np

from .interface import SOUND_SLOTS, action_index, intero_index, sound_index

FEELINGS = (
    "food", "drink", "hunger", "thirst", "pain", "cold", "heat", "rest", "exhaustion",
    "curiosity", "boredom", "social", "loneliness", "empathy", "guilt", "grief", "pride",
    "imitation", "parent_bond", "baby_comfort", "mating", "sleep_deprivation",
)

COLLAPSE = 1.6   # this sleepy = you drop where you stand


class Drives:
    def __init__(self, capacity: int, tuning):
        self.capacity = n = capacity
        self.t = tuning
        f = lambda v=0.0: np.full(n, v, np.float32)
        # sleep
        self.sleep_pressure = f(0.2)
        self.sleep_debt = f()
        self.asleep = np.zeros(n, bool)
        self.lying = np.zeros(n, bool)
        self.rest_fresh = f(1.0)
        self.wake_timer = f(-1.0)       # seconds until gene-set wake-up once rested
        self.chill = f(np.nan)          # how cold and how hot it was a tick ago (nan = just born)
        self.swelter = f(np.nan)
        # curiosity
        self.err_fast = f()
        self.err_slow = f()
        self.boredom = f()
        # social
        self.loneliness = f()
        # float64: these change by tiny amounts per tick and must not get lost in rounding
        self.guilt = np.zeros(n, np.float64)
        self.grief = np.zeros(n, np.float64)
        self.familiarity = np.zeros((n, n), np.float64)   # how well i knows j (0..1)
        self.learned_look = np.full((n, 3), 0.5, np.float32)
        self.distress = f()
        # startle
        self.prev_volume = np.zeros((n, SOUND_SLOTS), np.float32)
        self.habituation = f()
        self.startle_watch = f()        # seconds left to see if a startle was "real"
        self.last = {k: f() for k in FEELINGS}

    def born(self, slot: int, look_seed: np.ndarray):
        for arr in (self.sleep_debt, self.boredom, self.loneliness, self.guilt, self.grief,
                    self.err_fast, self.err_slow, self.habituation, self.startle_watch, self.distress):
            arr[slot] = 0.0
        self.sleep_pressure[slot] = 0.2
        self.asleep[slot] = False
        self.lying[slot] = False
        self.rest_fresh[slot] = 1.0
        self.chill[slot] = self.swelter[slot] = np.nan
        self.wake_timer[slot] = -1.0
        self.familiarity[slot, :] = 0.0
        self.familiarity[:, slot] = 0.0
        self.learned_look[slot] = look_seed
        self.prev_volume[slot] = 0.0

    # ------------------------------------------------------------------ body clock
    def darkness_drive(self, time_of_day: float, chronotype: np.ndarray) -> np.ndarray:
        """0 at midday, 1 deep night, shifted per agent by the early-bird / night-owl gene."""
        day_s = self.t.time.day_hours * 3600.0
        phase = ((time_of_day + chronotype * 3600.0) % day_s) / day_s   # 0 = sunrise
        # light half is phase 0..0.5, darkest at 0.75
        return np.clip(0.5 - 0.5 * np.cos(2 * np.pi * (phase - 0.25)), 0.0, 1.0)

    def sleepiness(self, time_of_day, ph) -> np.ndarray:
        return self.sleep_pressure + self.t.drives.dark_sleepiness * self.darkness_drive(time_of_day, ph.chronotype)

    # ------------------------------------------------------------------ startle reflex
    def startle(self, x: np.ndarray, ph, alive) -> np.ndarray:
        """Sudden loud high-pitched sound -> inborn flinch. Gene-set strength, can be learned past."""
        d = self.t.drives
        vol = np.stack([x[:, sound_index(s, "volume")] for s in range(SOUND_SLOTS)], axis=1)
        pitch = np.stack([x[:, sound_index(s, "pitch")] for s in range(SOUND_SLOTS)], axis=1)
        jump = vol - self.prev_volume
        self.prev_volume = vol.astype(np.float32)
        trig = ((jump > d.startle_volume_jump) & (pitch > d.startle_pitch)).any(axis=1)
        strength = ph.startle * (1.0 - self.habituation) * trig * alive
        fired = strength > 0.3
        self.startle_watch[fired] = 10.0
        return np.where(fired, strength, 0.0).astype(np.float32)

    def settle_startle(self, dt, pain):
        """If a startle wasn't followed by pain, it was harmless: get used to it a bit.
        If it was, get jumpier again."""
        h = self.t.drives.startle_habituation
        watching = self.startle_watch > 0
        hurt = watching & (pain > 0.1)
        self.habituation[hurt] *= 0.5
        self.startle_watch[hurt] = 0.0
        self.startle_watch[watching & ~hurt] -= dt
        done = watching & ~hurt & (self.startle_watch <= 0)
        self.habituation[done] += h * (1.0 - self.habituation[done])

    # ------------------------------------------------------------------ sleep
    def update_sleep(self, dt, time_of_day, ph, alive, want_sleep, startled, pain, temp,
                     water=None, starving=None):
        d = self.t.drives
        sleepy = self.sleepiness(time_of_day, ph)
        # nearly cold or hot enough to get hurt: nobody chooses to sleep through that
        danger = (temp < d.cold_damage_temp + d.wake_temp_margin) | (temp > d.hot_damage_temp - d.wake_temp_margin)
        # nor through being parched or starved
        if water is not None:
            danger |= water < d.wake_water
        if starving is not None:
            danger |= starving
        awake = alive & ~self.asleep
        self.sleep_pressure += (awake * d.sleep_pressure_per_sec * ph.sleep_need * dt).astype(np.float32)
        self.sleep_pressure -= (self.asleep * d.sleep_recovery_per_sec * dt).astype(np.float32)
        self.sleep_pressure = np.clip(self.sleep_pressure, 0.0, 2.0)
        # lying down is a choice; falling asleep needs tiredness (or total collapse)
        self.lying = alive & (want_sleep | self.asleep)
        fall = awake & ((want_sleep & ~danger & (sleepy > d.sleepy_threshold)) | (sleepy > COLLAPSE))
        self.asleep |= fall
        self.wake_timer[fall] = -1.0
        # waking: rested and it's getting light -> gene-set wake time inside a 100 sim-min window
        dark = self.darkness_drive(time_of_day, ph.chronotype)
        rested = self.asleep & (self.sleep_pressure < d.wake_threshold) & (dark < 0.6)
        start = rested & (self.wake_timer < 0)
        self.wake_timer[start] = ph.wake_time[start] * 60.0
        counting = self.asleep & (self.wake_timer >= 0)
        self.wake_timer[counting] -= dt
        wake = (counting & (self.wake_timer <= 0)) | (self.asleep & ((startled > 0) | (pain > 0.3)))
        wake |= self.asleep & (self.sleep_pressure <= 0.0) & (dark < 0.9)
        wake |= self.asleep & danger & (sleepy < COLLAPSE)     # someone who collapsed stays out a bit longer
        self.asleep &= ~wake
        self.wake_timer[wake] = -1.0
        # sleep debt: staying up past tired
        over = np.maximum(0.0, sleepy - d.sleepy_threshold - 0.2) * awake
        self.sleep_debt = np.clip(self.sleep_debt + over * dt * 1e-4 - self.asleep * dt * 5e-5, 0.0, 1.0)
        # rest only feels nice for a while (lying around all day stops paying)
        self.rest_fresh = np.where(self.lying & ~self.asleep, self.rest_fresh - d.rest_fade_per_sec * dt,
                                   np.minimum(1.0, self.rest_fresh + d.rest_fade_per_sec * 0.2 * dt))
        self.rest_fresh = np.clip(self.rest_fresh, 0.0, 1.0)
        return sleepy

    def wake(self, who: np.ndarray):
        self.asleep &= ~who
        self.wake_timer[who] = -1.0

    def deprivation_effects(self):
        """Too little sleep: worse learning and sloppier movement."""
        lr_scale = 1.0 - 0.7 * self.sleep_debt
        noise = 1.0 + 1.0 * self.sleep_debt
        return lr_scale.astype(np.float32), noise.astype(np.float32)

    # ------------------------------------------------------------------ curiosity
    def curiosity(self, pred_err, alive):
        """Curiosity pays for *getting better at predicting* (learning progress) plus a small,
        capped surprise. Stuff you can already predict, or pure noise you never can, stops paying."""
        d = self.t.drives
        # capped: being hopelessly wrong is no more interesting than being plain wrong
        e = np.where(alive, np.minimum(pred_err, 1.0), 0.0)
        self.err_fast += d.curiosity_fast * (e - self.err_fast)
        self.err_slow += d.curiosity_slow * (e - self.err_slow)
        progress = np.maximum(0.0, self.err_slow - self.err_fast)
        novelty = np.minimum(e, 1.0) * d.curiosity_novelty * np.exp(-5.0 * np.maximum(0.0, self.err_slow - 0.05))
        return (10.0 * progress + novelty).astype(np.float32)

    # ------------------------------------------------------------------ social memory
    def meet(self, neighbors, ph, dt):
        """Closeness pairs (i, j, c): build familiarity and learned taste in looks."""
        n = self.capacity
        close = np.zeros(n, np.float32)
        if neighbors is None or len(neighbors) == 0:
            self.familiarity *= (1.0 - 1e-7 * dt)
            return close, np.zeros((0,), int), np.zeros((0,), int), np.zeros((0,), np.float32)
        nb = np.asarray(neighbors, np.float32)
        i, j, c = nb[:, 0].astype(int), nb[:, 1].astype(int), np.clip(nb[:, 2], 0, 1)
        np.add.at(close, i, c)
        self.familiarity[i, j] = np.minimum(1.0, self.familiarity[i, j] + c * dt * 2e-5)
        self.familiarity *= (1.0 - 1e-7 * dt)
        # taste is also learned from what's common around you
        rate = (c * dt * 1e-4)[:, None]
        np.add.at(self.learned_look, i, rate * (ph.look[j] - self.learned_look[i]))
        return close, i, j, c

    # ------------------------------------------------------------------ the big one
    def rewards(self, dt, *, ev, body, ph, alive, sleepy, pred_err, close, pairs,
                kin_of, kids_of, babies, mother_near, matings) -> np.ndarray:
        """Total reward per agent for the last tick, plus `self.last` (for the debug view)."""
        w, d = self.t.drives.weights, self.t.drives
        n = self.capacity
        z = np.zeros(n, np.float32)
        g = lambda name: z if getattr(ev, name, None) is None else np.asarray(getattr(ev, name), np.float32)
        k = dt * 0.1   # per-second feelings -> per tick
        awake = alive & ~self.asleep
        hunger = np.clip(1.0 - body.stomach + 0.5 * (body.fat < 0.1), 0.0, 1.5)
        thirst = 1.0 - body.water
        cold = np.clip((37.0 - body.temp) / 3.0, 0.0, 1.0)
        heat = np.clip((body.temp - 37.5) / 3.0, 0.0, 1.0)
        F = {}
        F["food"] = w.food * ph.food_drive * g("ate_kcal") * 20.0 * hunger
        F["drink"] = w.drink * ph.thirst_drive * g("drank") * 20.0 * thirst
        F["hunger"] = -w.hunger * ph.food_drive * hunger**2 * k
        F["thirst"] = -w.thirst * ph.thirst_drive * thirst**2 * k
        F["pain"] = -w.pain * body.pain
        # Being cold is unpleasant, but the body takes an hour to warm up: by then nobody knows what
        # helped. So, like a hot bath on a cold day, *getting* warmer feels good at once when you are
        # cold, getting colder feels bad, and the same for heat.
        easing = d.easing * w.cold * ph.warmth_drive
        F["cold"] = -w.cold * ph.warmth_drive * cold * k * 5 + easing * np.nan_to_num(self.chill - cold)
        F["heat"] = -w.cold * ph.warmth_drive * heat * k * 5 + easing * np.nan_to_num(self.swelter - heat)
        self.chill, self.swelter = cold.astype(np.float32), heat.astype(np.float32)
        tired = np.clip(sleepy - d.sleepy_threshold, 0.0, None)
        F["rest"] = w.rest * ph.rest_drive * (self.lying & awake) * tired * self.rest_fresh * k * 10
        F["rest"] += w.rest * ph.rest_drive * self.asleep * np.minimum(sleepy, 1.0) * k * 2
        F["exhaustion"] = -w.exhaustion * awake * tired**2 * k * 10
        cur = self.curiosity(pred_err, awake)
        F["curiosity"] = w.curiosity * ph.curiosity * cur * k
        # boredom grows when nothing new happens (so freezing in place eventually hurts more)
        self.boredom = np.clip(self.boredom + awake * (d.boredom_rate * dt - cur * 0.05), 0.0, 1.0)
        F["boredom"] = -w.boredom * ph.curiosity * self.boredom * k
        # social: capped so cuddle piles can't beat eating
        F["social"] = w.social * ph.social_drive * np.minimum(close, 1.0) * d.social_cap * k
        self.loneliness = np.clip(self.loneliness + awake * np.where(close < 0.1, d.loneliness_rate * dt,
                                                                     -close * d.loneliness_rate * 5 * dt), 0, 1)
        F["loneliness"] = -w.loneliness * ph.social_drive * self.loneliness * k
        # empathy: feel a share of nearby agents' suffering
        # only real suffering shows (ordinary peckishness doesn't)
        distress = np.clip(0.8 * np.maximum(0.0, hunger - 0.4) + 0.8 * np.maximum(0.0, thirst - 0.4)
                           + body.pain + cold + 0.5 * self.grief, 0, 1) * alive
        emp = np.zeros(n, np.float32)
        if len(pairs[0]):
            i, j, c = pairs
            np.add.at(emp, i, c * (0.5 + self.familiarity[i, j]) * self.distress[j])
        F["empathy"] = -w.empathy * ph.empathy * np.minimum(emp, 2.0) * k
        self.distress = distress.astype(np.float32)
        # guilt & grief: lasting, slow to fade
        self.guilt = np.maximum(0.0, self.guilt - d.guilt_decay_per_sec * dt)
        self.grief = np.maximum(0.0, self.grief - d.grief_decay_per_sec * dt)
        F["guilt"] = -w.guilt * self.guilt * k
        F["grief"] = -w.grief * self.grief * k
        # imitation and pride (parents feel good when their kid copies them)
        F["imitation"] = z.copy()
        F["pride"] = z.copy()
        if ev is not None and ev.imitations is not None and len(ev.imitations):
            im = np.asarray(ev.imitations, np.float32)
            ci, mi, s = im[:, 0].astype(int), im[:, 1].astype(int), np.clip(im[:, 2], 0, 1)
            np.add.at(F["imitation"], ci, w.imitation * ph.imitation[ci] * s)
            is_kid = kids_of(mi, ci)
            np.add.at(F["pride"], mi, w.pride * ph.pride[mi] * s * is_kid)
        # parent bond: feeding your baby / being near your kid feels good
        F["parent_bond"] = z.copy()
        if ev is not None and ev.nursing is not None and len(ev.nursing):
            nu = np.asarray(ev.nursing, np.float32)
            np.add.at(F["parent_bond"], nu[:, 0].astype(int), w.parent_bond * ph.parent_bond[nu[:, 0].astype(int)] * nu[:, 2] * 5)
        if len(pairs[0]):
            i, j, c = pairs
            np.add.at(F["parent_bond"], i, w.parent_bond * ph.parent_bond[i] * c * kids_of(i, j) * babies[j] * k)
        # babies: near mum = comfort, away = distress (they cry for help)
        F["baby_comfort"] = (babies * np.where(mother_near, 0.5, -1.0) * k).astype(np.float32)
        F["mating"] = (w.parent_bond * ph.mating_drive * matings).astype(np.float32)
        F["sleep_deprivation"] = -w.sleep_deprivation * self.sleep_debt * k
        total = np.zeros(n, np.float32)
        for name, v in F.items():
            v = np.where(alive, v, 0.0).astype(np.float32)
            self.last[name] = v
            total += v
        return total

    # ------------------------------------------------------------------ events
    def on_kill(self, killer: int, victim: int, ph, same_species: bool):
        """Killing your own kind: guilt scaled by empathy and how well you knew them."""
        kin = 1.0 if same_species else 0.5
        self.guilt[killer] += ph.guilt[killer] * ph.empathy[killer] * kin * (0.3 + self.familiarity[killer, victim])

    def on_death(self, victim: int, ph):
        """Everyone who knew them grieves, more if they knew them well."""
        knew = self.familiarity[:, victim]
        self.grief += ph.grief * knew
        self.familiarity[:, victim] = 0.0
        self.familiarity[victim, :] = 0.0

    def fill_intero(self, x, body, ph, time_light, sleepy, holding, pregnant, baby_cling):
        x[:, intero_index("hunger")] = np.clip(1.0 - body.stomach, 0, 1)
        x[:, intero_index("thirst")] = 1.0 - body.water
        x[:, intero_index("sleepiness")] = np.clip(sleepy, 0, 2)
        x[:, intero_index("cold")] = np.clip((37.0 - body.temp) / 3.0, 0, 1)
        x[:, intero_index("heat")] = np.clip((body.temp - 37.5) / 3.0, 0, 1)
        x[:, intero_index("pain")] = body.pain
        x[:, intero_index("health")] = body.vital_health()
        x[:, intero_index("light")] = time_light
        x[:, intero_index("holding")] = holding
        x[:, intero_index("lying_down")] = self.lying
        x[:, intero_index("pregnant")] = pregnant
        x[:, intero_index("baby_cling")] = baby_cling


SLEEP_ACTION = action_index("sleep")
