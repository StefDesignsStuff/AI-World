"""Bodies as numbers: stomach, fat, water, body heat, organs (health that takes damage,
wears with age and heals), metabolism (bigger brains and organs cost food) and skills."""
from __future__ import annotations

import numpy as np

from .traits import SKILLS

ORGANS = ("brain", "heart", "lungs", "gut", "liver", "muscles", "bones", "skin_fat", "immune")
VITAL = ("brain", "heart", "lungs", "liver")
# organ -> trait that sets its size/strength (and food upkeep)
ORGAN_TRAIT = {
    "heart": "heart", "lungs": "lungs", "gut": "gut", "liver": "liver", "muscles": "strength",
    "bones": "bones", "skin_fat": "fat", "immune": "immune",
}
ORGAN_UPKEEP = 0.15   # extra burn per unit of organ size above 1.0 (fraction of base)


class Bodies:
    def __init__(self, capacity: int, tuning):
        self.capacity = capacity
        self.t = tuning
        n = capacity
        self.stomach = np.zeros(n, np.float32)     # 0 empty .. 1 full
        self.fat = np.zeros(n, np.float32)         # reserves 0..1
        self.water = np.zeros(n, np.float32)       # hydration 0..1
        self.protein = np.zeros(n, np.float32)     # 0..1, needed to heal and grow
        self.vitamins = np.zeros(n, np.float32)    # 0..1, boosts immune
        self.temp = np.full(n, 37.0, np.float32)
        self.health = np.ones((n, len(ORGANS)), np.float32)
        self.wear = np.zeros((n, len(ORGANS)), np.float64)   # aging: lowers max health, can't heal
        self.age = np.zeros(n, np.float64)         # seconds of life: run life_speed times faster than the clock
        self.life_speed = float(tuning.time.life_speed)
        self.injury = np.zeros(n, np.float32)      # lasting scars, read by looks (symmetry)
        self.pain = np.zeros(n, np.float32)        # felt this tick
        self.milk = np.zeros(n, np.float32)        # mothers after birth
        self.lactating = np.zeros(n, np.float64)   # seconds of milk left (life seconds, as age)
        self.skills = np.zeros((n, len(SKILLS)), np.float64)  # float64: slow fading needs precision
        self.skill_ceiling = np.ones((n, len(SKILLS)), np.float32)
        self.cause = [""] * n
        sec_per_year = tuning.time.year_days * tuning.time.day_hours * 3600.0
        self.sec_per_year = sec_per_year
        b = tuning.body
        span = (tuning.time.max_age_years - b.aging_start_years) * sec_per_year
        self.aging_k = 2.0 / (span * span)          # wear(t) = k t^2 / 2 reaches 1 at max age
        self.aging_start = b.aging_start_years * sec_per_year

    def born(self, slot: int, ph, *, adult: bool = False, rng=None):
        self.stomach[slot] = 0.8
        self.fat[slot] = 0.5 if adult else 0.3
        self.water[slot] = 0.9
        self.protein[slot] = 0.6
        self.vitamins[slot] = 0.6
        self.temp[slot] = 37.0
        self.health[slot] = 1.0
        self.wear[slot] = 0.0
        self.injury[slot] = 0.0
        self.pain[slot] = 0.0
        self.milk[slot] = 0.0
        self.lactating[slot] = 0.0
        years = 0.0
        if adult:
            lo = self.t.time.adult_years
            years = lo + (rng.uniform(0, 8) if rng is not None else 2.0)
        self.age[slot] = years * self.sec_per_year
        talents = np.array([ph[f"talent_{s}"][slot] for s in SKILLS], np.float32)
        self.skill_ceiling[slot] = talents
        self.skills[slot] = talents * (0.5 if adult else 0.1)
        self.cause[slot] = ""

    def age_years(self) -> np.ndarray:
        return self.age / self.sec_per_year

    def burn_rate(self, ph, hidden_units, memory_units) -> np.ndarray:
        """Food burned per second at rest (fraction of a full stomach)."""
        t = self.t
        upkeep = np.zeros(self.capacity, np.float32)
        for organ, trait in ORGAN_TRAIT.items():
            upkeep += ORGAN_UPKEEP * np.maximum(0.0, ph[trait] - 1.0)
        base = t.drives.hunger_per_sec * t.body.base_metabolism * ph.metabolism * ph["size"] * (1.0 + upkeep)
        brain = t.brain.cost.per_hidden * hidden_units + t.brain.cost.per_memory * memory_units
        return base + brain

    def tick(self, dt: float, alive: np.ndarray, ph, hidden_units, memory_units, ev, asleep) -> list[int]:
        """Advance everyone's body by dt sim seconds. Returns slots that died."""
        t, n = self.t, self.capacity
        z = np.zeros(n, np.float32)
        g = lambda name: z if getattr(ev, name, None) is None else np.asarray(getattr(ev, name), np.float32)
        effort = g("effort") * (~asleep)
        # ---- eating: gut size vs cooked food (the cooking loop)
        cooked = g("ate_cooked")
        raw_eff = np.clip(ph.gut - 0.4, 0.2, 1.0)
        eff = cooked + (1.0 - cooked) * raw_eff
        self.stomach += g("ate_kcal") * eff
        self.protein = np.clip(self.protein + 2.0 * g("ate_protein") - 2e-6 * dt, 0, 1)
        self.vitamins = np.clip(self.vitamins + 2.0 * g("ate_vitamins") - 2e-6 * dt, 0, 1)
        self.fat += 0.5 * g("ate_fat") * eff
        # ---- burning food
        burn = self.burn_rate(ph, hidden_units, memory_units) * (1.0 + 2.0 * effort / ph.stamina) * dt
        burn *= np.where(asleep, 0.7, 1.0)
        from_stomach = np.minimum(self.stomach, burn)
        self.stomach -= from_stomach
        self.fat -= (burn - from_stomach) * 0.5     # fat is denser energy
        surplus = np.maximum(0.0, self.stomach - 0.8)
        store = surplus * t.drives.fat_store_rate * dt * 0.01
        self.stomach -= store
        self.fat += store
        starving = self.fat < 0.0
        self.fat = np.clip(self.fat, 0.0, 1.0)
        self.stomach = np.clip(self.stomach, 0.0, 1.2)
        # ---- water
        heat = np.maximum(0.0, self.temp - 37.0)
        self.water -= t.drives.thirst_per_sec * (1.0 + effort + 0.5 * heat) * dt
        self.water += g("drank")
        dry = self.water < 0.0
        self.water = np.clip(self.water, 0.0, 1.0)
        # ---- body heat: ambient pull, fat insulation, effort warms
        if ev is not None and ev.ambient_temp is not None:
            amb = np.asarray(ev.ambient_temp, np.float32)
        else:
            amb = np.full(n, 20.0, np.float32)
        insulation = np.clip(0.3 * ph.fat + 0.5 * self.fat, 0.0, 0.95)
        target = 37.0 + (amb - 20.0) * 0.12 * (1.0 - insulation) + 1.5 * effort - 0.4 * (1 - insulation) * (amb < 20.0)
        self.temp += (target - self.temp) * min(1.0, dt * 0.002)
        # The Godot body keeps its own body heat (body/body_condition.gd). Use that when the
        # world sends it, so there is only one truth. NaN = not known for this agent.
        given = ev.body_temp if ev is not None else None
        if given is not None:
            given = np.asarray(given, np.float32)
            self.temp = np.where(np.isfinite(given), given, self.temp).astype(np.float32)
        # ---- damage, poison
        dmg = np.zeros_like(self.health)
        if ev is not None and ev.damage is not None:
            d = np.asarray(ev.damage, np.float32)
            dmg[:, : d.shape[1]] += d
            bones = ORGANS.index("bones")
            dmg[:, bones] /= ph.bones
        poison = g("ate_poison")
        dmg[:, ORGANS.index("liver")] += poison / ph.liver
        b = t.body
        starve_d = (starving | ((self.fat <= 0) & (self.stomach <= 0))) * b.starve_damage_per_sec * dt
        dmg[:, ORGANS.index("heart")] += starve_d
        dmg[:, ORGANS.index("brain")] += starve_d
        dmg[:, ORGANS.index("brain")] += dry * b.thirst_damage_per_sec * dt
        dmg[:, ORGANS.index("heart")] += dry * b.thirst_damage_per_sec * dt
        cold = np.maximum(0.0, t.drives.cold_damage_temp - self.temp)
        hot = np.maximum(0.0, self.temp - t.drives.hot_damage_temp)
        dmg[:, ORGANS.index("heart")] += (cold + hot) * b.temp_damage_per_sec * dt
        # ---- aging: wear grows with age past the start, strong organs wear slower
        over = np.maximum(0.0, self.age - self.aging_start)
        wear = self.aging_k * over * dt * self.life_speed
        for organ in ORGANS:
            s = ph[ORGAN_TRAIT[organ]] if organ in ORGAN_TRAIT else 1.0
            self.wear[:, ORGANS.index(organ)] += wear / s
        # ---- healing needs food in the belly and protein
        fed = (self.stomach > 0.1) | (self.fat > 0.1)
        heal = b.heal_per_sec * dt * fed * (0.3 + self.protein) * np.where(asleep, 2.0, 1.0)
        imm = ORGANS.index("immune")
        heal_imm = heal * (0.5 + self.vitamins)
        self.health -= dmg
        self.health += heal[:, None]
        self.health[:, imm] += heal_imm - heal
        # aging is not healable: worn organs have a lower ceiling
        self.health = np.clip(self.health, -1.0, 1.0 - self.wear).astype(np.float32)
        hit = dmg.sum(axis=1)
        self.pain = np.clip(hit * 50.0 * ph.pain_sensitivity, 0.0, 1.0).astype(np.float32)
        self.injury = np.clip(self.injury + 0.2 * np.maximum(0.0, hit - 0.05), 0.0, 1.0)
        # ---- milk
        self.lactating = np.maximum(0.0, self.lactating - dt * self.life_speed)
        self.milk = np.where(self.lactating > 0, np.minimum(1.0, self.milk + 1e-4 * dt * (self.fat > 0.1)), 0.0)
        # ---- skills fade slowly when unused
        floor = 0.2 * self.skill_ceiling
        self.skills -= t.skills.decay_per_sec * dt * np.maximum(0.0, self.skills - floor)
        self.age += dt * self.life_speed
        # ---- death
        vital = [ORGANS.index(o) for o in VITAL]
        dead = alive & ((self.health[:, vital] <= 0.0).any(axis=1)
                        | (self.age > 1.15 * t.time.max_age_years * self.sec_per_year))
        out = []
        for i in np.flatnonzero(dead):
            organ = VITAL[int(np.argmin(self.health[i, vital]))]
            if self.age[i] > t.time.max_age_years * self.sec_per_year * 0.85:
                cause = "old age"
            elif starving[i]:
                cause = "starvation"
            elif dry[i]:
                cause = "thirst"
            elif cold[i] > 0:
                cause = "cold"
            elif hot[i] > 0:
                cause = "heat"
            elif poison[i] > 0:
                cause = "poison"
            else:
                cause = f"{organ} failure"
            self.cause[i] = cause
            out.append(int(i))
        return out

    def practice(self, slot: int, skill: int, amount: float):
        """Practice moves a skill toward its talent ceiling."""
        gain = self.t.skills.practice_gain * amount
        c = self.skill_ceiling[slot, skill]
        self.skills[slot, skill] += gain * (c - self.skills[slot, skill])

    def nurse(self, mother: int, baby: int, amount: float) -> float:
        give = float(min(amount, self.milk[mother]))
        self.milk[mother] -= give
        self.stomach[baby] = min(1.2, self.stomach[baby] + give)
        self.protein[baby] = min(1.0, self.protein[baby] + 0.5 * give)
        self.fat[mother] = max(0.0, self.fat[mother] - 0.3 * give)
        return give

    def vital_health(self) -> np.ndarray:
        vital = [ORGANS.index(o) for o in VITAL]
        return self.health[:, vital].min(axis=1)
