"""Turns genomes into bodies: one array per trait, batched over agent slots."""
from __future__ import annotations

import numpy as np

from .genome import Genome, GenomeSpec, POLYGENIC_TRAITS
from .interface import MAX_RAYS

# (low, high) for every sliding trait. A score of 0 lands in the middle.
TRAIT_RANGES: dict[str, tuple[float, float]] = {
    "strength": (0.5, 1.5), "speed": (0.7, 1.3), "size": (0.8, 1.2), "height": (0.8, 1.2),
    "eyesight": (0.5, 1.5), "hearing": (0.5, 1.5), "stamina": (0.6, 1.4), "metabolism": (0.8, 1.2),
    "brain_size": (0.0, 1.0), "memory_size": (0.0, 1.0),   # mapped to unit counts below
    "learning_speed": (0.3, 2.0), "curiosity": (0.2, 2.0), "social_drive": (0.2, 2.0),
    "aggression": (0.0, 1.0), "empathy": (0.0, 2.0), "exploration": (0.3, 1.5),
    "vision_rays": (0.0, 1.0), "startle": (0.0, 1.5), "pain_sensitivity": (0.5, 1.5),
    "food_drive": (0.5, 1.5), "thirst_drive": (0.5, 1.5), "warmth_drive": (0.5, 1.5),
    "rest_drive": (0.5, 1.5), "guilt": (0.0, 2.0), "grief": (0.0, 2.0), "pride": (0.0, 2.0),
    "imitation": (0.2, 2.0), "parent_bond": (0.2, 2.0), "mating_drive": (0.2, 2.0),
    "heart": (0.6, 1.4), "lungs": (0.6, 1.4), "gut": (0.6, 1.4), "liver": (0.6, 1.4),
    "bones": (0.6, 1.4), "fat": (0.6, 1.4), "immune": (0.6, 1.4),
    "stripe_count": (0.0, 1.0), "stripe_width": (0.0, 1.0), "spot_density": (0.0, 1.0),
    "spot_size": (0.0, 1.0), "patch_hue": (0.0, 1.0), "patch_size": (0.0, 1.0),
    "body_shape": (0.0, 1.0), "colour_r": (0.0, 1.0), "colour_g": (0.0, 1.0), "colour_b": (0.0, 1.0),
    "taste_stripes": (-1.0, 1.0), "taste_spots": (-1.0, 1.0), "taste_hue": (0.0, 1.0),
    "taste_symmetry": (0.0, 1.0),
    "chronotype": (-1.0, 1.0),       # -1 early bird .. +1 night owl (sim hours of clock shift)
    "wake_time": (0.0, 100.0),       # sim minutes into the wake window
    "sleep_need": (0.7, 1.3),
    "talent_navigation": (0.3, 1.0), "talent_throwing": (0.3, 1.0), "talent_running": (0.3, 1.0),
    "talent_swimming": (0.3, 1.0), "talent_handcraft": (0.3, 1.0), "talent_food_id": (0.3, 1.0),
    "fertility": (0.5, 1.5),
}
assert set(TRAIT_RANGES) == set(POLYGENIC_TRAITS), set(POLYGENIC_TRAITS) ^ set(TRAIT_RANGES)

SKILLS = ("navigation", "throwing", "running", "swimming", "handcraft", "food_id")
MIN_RAYS = 6


def _sigmoid(x):
    return 1.0 / (1.0 + np.exp(-x))


class Phenotypes:
    """Expressed traits for every slot. Read like `ph.empathy[i]` or `ph["empathy"]`."""

    def __init__(self, capacity: int, spec: GenomeSpec, tuning):
        self.capacity = capacity
        self.spec = spec
        self.tuning = tuning
        # empty slots hold mid-range values so batched math never divides by zero
        self.values = {t: np.full(capacity, sum(TRAIT_RANGES[t]) / 2, dtype=np.float32) for t in spec.traits}
        self.scores = np.zeros((capacity, len(spec.traits)), dtype=np.float32)
        self.mendel = np.zeros((capacity, spec.n_mendel), dtype=np.int8)
        self.male = np.zeros(capacity, dtype=bool)
        self.hidden_units = np.zeros(capacity, dtype=np.int32)
        self.memory_units = np.zeros(capacity, dtype=np.int32)
        self.rays = np.zeros(capacity, dtype=np.int32)
        self.dev_noise = np.zeros(capacity, dtype=np.float32)
        self.mutation_load = np.zeros(capacity, dtype=np.float32)
        self.look = np.zeros((capacity, 3), dtype=np.float32)    # face signature for lidar
        self.colour = np.zeros((capacity, 3), dtype=np.float32)

    def __getattr__(self, name):
        values = self.__dict__.get("values")
        if values is not None and name in values:
            return values[name]
        raise AttributeError(name)

    def __getitem__(self, name):
        return self.values[name]

    def express(self, slot: int, genome: Genome, rng: np.random.Generator):
        spec, b = self.spec, self.tuning.brain
        s = genome.trait_scores(spec)
        self.scores[slot] = s
        for i, t in enumerate(spec.traits):
            lo, hi = TRAIT_RANGES[t]
            self.values[t][slot] = lo + (hi - lo) * _sigmoid(s[i])
        self.mendel[slot] = genome.mendel.min(axis=0)
        self.male[slot] = genome.is_male
        self.hidden_units[slot] = int(round(b.min_hidden + (b.max_hidden - b.min_hidden) * self.values["brain_size"][slot]))
        self.memory_units[slot] = int(round(b.min_memory + (b.max_memory - b.min_memory) * self.values["memory_size"][slot]))
        self.rays[slot] = int(round(MIN_RAYS + (MAX_RAYS - MIN_RAYS) * self.values["vision_rays"][slot]))
        self.dev_noise[slot] = abs(rng.normal(0.0, 0.05))
        self.mutation_load[slot] = genome.mutation_load
        v = self.values
        self.look[slot] = (
            0.6 * v["stripe_count"][slot] + 0.4 * v["stripe_width"][slot],
            0.6 * v["spot_density"][slot] + 0.4 * v["spot_size"][slot],
            v["patch_hue"][slot] * v["patch_size"][slot] + 0.2 * v["body_shape"][slot],
        )
        tone = 0.6 if self.mendel_name(slot, "fur_tone") == "dark" else 1.0
        self.colour[slot] = tone * np.array([v["colour_r"][slot], v["colour_g"][slot], v["colour_b"][slot]])

    def mendel_name(self, slot: int, gene: str) -> str:
        j = self.spec.mendel_names.index(gene)
        return self.spec.mendelian[gene][int(self.mendel[slot, j])]

    def asymmetry(self, injury: np.ndarray | None = None) -> np.ndarray:
        """Mutations, rough development and injuries make bodies less even."""
        a = self.dev_noise + 0.01 * np.minimum(self.mutation_load, 30.0)
        if injury is not None:
            a = a + 0.5 * injury
        return np.clip(a, 0.0, 1.0)

    def attractiveness(self, viewer: int, others: np.ndarray, health: np.ndarray,
                       learned_look: np.ndarray, injury: np.ndarray | None = None) -> np.ndarray:
        """How nice `others` look to `viewer` (>0 attractive, <0 creepy).

        Real signals: symmetry, health/condition, personal taste genes, and taste learned
        from what's common around you (unfamiliar looks read as creepy)."""
        v = self.values
        sym = 1.0 - self.asymmetry(injury)[others]
        taste = (
            v["taste_symmetry"][viewer] * (sym - 0.85) * 4.0
            + v["taste_stripes"][viewer] * (self.look[others, 0] - 0.5)
            + v["taste_spots"][viewer] * (self.look[others, 1] - 0.5)
            - np.abs(v["taste_hue"][viewer] - v["patch_hue"][others])
        )
        condition = health[others] - 0.7
        unfamiliar = np.linalg.norm(self.look[others] - learned_look[viewer], axis=1)
        return (taste + condition - 1.5 * np.maximum(0.0, unfamiliar - 0.25)).astype(np.float32)
