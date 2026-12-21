"""Diploid DNA: two copies of every gene, one from mum and one from dad.

Three kinds of genes:
  * Mendelian (either/or, dominant/recessive), e.g. eye colour: brown beats green beats blue.
  * Polygenic (sliding), e.g. height: many small loci add up, so kids land between parents.
  * Wiring: the brain the agent is born with (birth weights). Kids get a mix of the
    parents' *genetic* wiring, never what the parents learned.

Making a kid = meiosis in each parent (crossover between the two copies on each
chromosome, then pick one strand) + rare mutations.
"""
from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

# Allele lists are ordered by dominance: index 0 beats everything after it.
MENDELIAN_GENES: dict[str, tuple[str, ...]] = {
    "eye_colour": ("brown", "green", "blue"),
    "fur_tone": ("dark", "light"),
    "patch_colour": ("none", "red"),      # red patches only show with two copies
    "ear_shape": ("round", "pointed"),
}

# Sliding traits. Each gets `polygenic_loci` small loci. Ranges/meaning live in traits.py.
POLYGENIC_TRAITS: tuple[str, ...] = (
    # body
    "strength", "speed", "size", "height", "eyesight", "hearing", "stamina", "metabolism",
    # brain
    "brain_size", "memory_size", "learning_speed", "curiosity", "social_drive",
    "aggression", "empathy", "exploration",
    # senses / reflexes
    "vision_rays", "startle", "pain_sensitivity",
    # feeling volumes
    "food_drive", "thirst_drive", "warmth_drive", "rest_drive", "guilt", "grief", "pride",
    "imitation", "parent_bond", "mating_drive",
    # organs
    "heart", "lungs", "gut", "liver", "bones", "fat", "immune",
    # looks (markings work as a face in the lidar)
    "stripe_count", "stripe_width", "spot_density", "spot_size", "patch_hue",
    "patch_size", "body_shape", "colour_r", "colour_g", "colour_b",
    # taste in looks
    "taste_stripes", "taste_spots", "taste_hue", "taste_symmetry",
    # sleep / body clock
    "chronotype", "wake_time", "sleep_need",
    # talent ceilings for trainable skills
    "talent_navigation", "talent_throwing", "talent_running", "talent_swimming",
    "talent_handcraft", "talent_food_id",
    # reproduction
    "fertility",
)

SEX_X, SEX_Y = 0, 1


@dataclass
class GenomeSpec:
    """Where every gene lives and how chromosomes are cut for crossover."""

    polygenic_loci: int
    neutral_markers: int
    wiring_layout: list[tuple[str, tuple[int, ...]]]
    scalar_chromosomes: int = 8
    scalar_mutation_rate: float = 0.004
    scalar_mutation_sd: float = 0.25
    wiring_mutation_rate: float = 0.002
    wiring_mutation_sd: float = 0.05
    mendelian_mutation_rate: float = 0.0005
    crossovers_per_chromosome: float = 1.0
    traits: tuple[str, ...] = POLYGENIC_TRAITS
    mendelian: dict[str, tuple[str, ...]] = field(default_factory=lambda: dict(MENDELIAN_GENES))

    def __post_init__(self):
        self.n_mendel = len(self.mendelian)
        self.mendel_names = tuple(self.mendelian)
        self.n_alleles = np.array([len(v) for v in self.mendelian.values()], dtype=np.int8)
        self.n_trait_loci = len(self.traits) * self.polygenic_loci
        self.n_scalar = self.n_trait_loci + self.neutral_markers
        self.trait_index = {t: i for i, t in enumerate(self.traits)}
        # scalar chromosomes: contiguous blocks, breakpoints between any two loci
        bounds = np.linspace(0, self.n_scalar, self.scalar_chromosomes + 1).astype(int)
        self.scalar_chroms = [(int(a), int(b - a), 1) for a, b in zip(bounds[:-1], bounds[1:])]
        # wiring chromosomes: one per weight tensor, breakpoints only between neuron rows
        self.wiring_chroms = []
        self.wiring_offsets = {}
        off = 0
        for name, shape in self.wiring_layout:
            size = int(np.prod(shape))
            rows = shape[0] if len(shape) > 1 else size
            row_len = size // rows
            self.wiring_chroms.append((off, rows, row_len))
            self.wiring_offsets[name] = (off, shape)
            off += size
        self.n_wiring = off

    @classmethod
    def from_tuning(cls, tuning, wiring_layout) -> "GenomeSpec":
        g = tuning.genome
        return cls(
            polygenic_loci=g.polygenic_loci,
            neutral_markers=g.neutral_markers,
            wiring_layout=wiring_layout,
            scalar_chromosomes=g.scalar_chromosomes,
            scalar_mutation_rate=g.scalar_mutation_rate,
            scalar_mutation_sd=g.scalar_mutation_sd,
            wiring_mutation_rate=g.wiring_mutation_rate,
            wiring_mutation_sd=g.wiring_mutation_sd,
            mendelian_mutation_rate=g.mendelian_mutation_rate,
            crossovers_per_chromosome=g.crossovers_per_chromosome,
        )


@dataclass
class Gamete:
    """One copy of everything (egg or sperm)."""

    mendel: np.ndarray
    sex: int
    scalar: np.ndarray
    wiring: np.ndarray
    new_mutations: int


@dataclass
class Genome:
    """Both copies. Row 0 came from mum, row 1 from dad."""

    mendel: np.ndarray   # int8 [2, n_mendel], allele index (0 = most dominant)
    sex: np.ndarray      # int8 [2], SEX_X / SEX_Y
    scalar: np.ndarray   # float32 [2, n_scalar], polygenic loci + neutral markers
    wiring: np.ndarray   # float32 [2, n_wiring], birth brain weights
    mutation_load: float = 0.0

    # ---------------- expression ----------------
    @property
    def is_male(self) -> bool:
        return bool(self.sex.max() == SEX_Y)

    def mendel_phenotype(self, spec: GenomeSpec) -> dict[str, str]:
        """Dominant allele wins: the lower index of the two copies shows."""
        shown = self.mendel.min(axis=0)
        return {name: spec.mendelian[name][int(a)] for name, a in zip(spec.mendel_names, shown)}

    def trait_scores(self, spec: GenomeSpec) -> np.ndarray:
        """Standard score per sliding trait: sum of all small loci on both copies."""
        loci = self.scalar[:, : spec.n_trait_loci].reshape(2, len(spec.traits), spec.polygenic_loci)
        return loci.sum(axis=(0, 2))

    def markers(self, spec: GenomeSpec) -> np.ndarray:
        return self.scalar[:, spec.n_trait_loci :].mean(axis=0)

    def birth_wiring(self) -> np.ndarray:
        """Expressed birth brain: the two copies blend (co-dominant)."""
        return self.wiring.mean(axis=0)

    # ---------------- inheritance ----------------
    def meiosis(self, spec: GenomeSpec, rng: np.random.Generator) -> Gamete:
        scalar_pick = _crossover_mask(spec.scalar_chroms, spec.n_scalar, spec.crossovers_per_chromosome, rng)
        wiring_pick = _crossover_mask(spec.wiring_chroms, spec.n_wiring, spec.crossovers_per_chromosome, rng)
        mendel_pick = rng.integers(0, 2, spec.n_mendel)  # separate chromosomes: independent
        idx = np.arange(spec.n_mendel)
        mendel = self.mendel[mendel_pick, idx].copy()
        scalar = np.where(scalar_pick, self.scalar[1], self.scalar[0]).astype(np.float32)
        wiring = np.where(wiring_pick, self.wiring[1], self.wiring[0]).astype(np.float32)
        sex = int(self.sex[rng.integers(0, 2)])
        n_mut = 0
        # mutations
        m = rng.random(spec.n_scalar) < spec.scalar_mutation_rate
        scalar[m] += rng.normal(0.0, spec.scalar_mutation_sd / np.sqrt(2 * spec.polygenic_loci), m.sum())
        n_mut += int(m.sum())
        m = rng.random(spec.n_mendel) < spec.mendelian_mutation_rate
        if m.any():
            mendel[m] = rng.integers(0, spec.n_alleles[m])
            n_mut += int(m.sum())
        m = rng.random(spec.n_wiring) < spec.wiring_mutation_rate
        wiring[m] += rng.normal(0.0, spec.wiring_mutation_sd, m.sum()).astype(np.float32)
        n_mut += int(m.sum()) // 100  # wiring tweaks are tiny; count them lightly
        return Gamete(mendel, sex, scalar, wiring, n_mut)

    @staticmethod
    def from_gametes(egg: Gamete, sperm: Gamete, mum_load: float = 0.0, dad_load: float = 0.0) -> "Genome":
        return Genome(
            mendel=np.stack([egg.mendel, sperm.mendel]).astype(np.int8),
            sex=np.array([egg.sex, sperm.sex], dtype=np.int8),
            scalar=np.stack([egg.scalar, sperm.scalar]).astype(np.float32),
            wiring=np.stack([egg.wiring, sperm.wiring]).astype(np.float32),
            mutation_load=0.25 * (mum_load + dad_load) + egg.new_mutations + sperm.new_mutations,
        )

    @staticmethod
    def child(mum: "Genome", dad: "Genome", spec: GenomeSpec, rng: np.random.Generator) -> "Genome":
        if mum.is_male or not dad.is_male:
            raise ValueError("a kid needs a mum (XX) and a dad (XY)")
        return Genome.from_gametes(mum.meiosis(spec, rng), dad.meiosis(spec, rng), mum.mutation_load, dad.mutation_load)

    # ---------------- founders ----------------
    @staticmethod
    def founder(
        spec: GenomeSpec,
        rng: np.random.Generator,
        *,
        sex: int,
        trait_means: dict[str, float] | None = None,
        mendel_freqs: dict[str, list[float]] | None = None,
        marker_mean: float = 0.0,
        base_wiring: np.ndarray | None = None,
        wiring_noise: float = 0.02,
        trait_sd: float = 1.0,
    ) -> "Genome":
        """A seed agent from a species profile (trait standard-score means, allele freqs)."""
        n_traits = len(spec.traits)
        means = np.zeros(n_traits, dtype=np.float32)
        for name, v in (trait_means or {}).items():
            means[spec.trait_index[name]] = v
        k = 2 * spec.polygenic_loci
        # each locus ~ N(mean/k, sd/sqrt(k)) so the sum ~ N(mean, sd)
        loci = rng.normal(np.repeat(means / k, spec.polygenic_loci), trait_sd / np.sqrt(k), (2, spec.n_trait_loci))
        markers = rng.normal(marker_mean, 0.3, (2, spec.neutral_markers))
        scalar = np.concatenate([loci, markers], axis=1).astype(np.float32)
        mendel = np.zeros((2, spec.n_mendel), dtype=np.int8)
        for j, name in enumerate(spec.mendel_names):
            n = len(spec.mendelian[name])
            p = (mendel_freqs or {}).get(name) or [1.0 / n] * n
            mendel[:, j] = rng.choice(n, size=2, p=np.asarray(p) / np.sum(p))
        if base_wiring is None:
            base_wiring = np.zeros(spec.n_wiring, dtype=np.float32)
        wiring = (base_wiring[None, :] + rng.normal(0.0, wiring_noise, (2, spec.n_wiring))).astype(np.float32)
        sexes = np.array([SEX_X, sex], dtype=np.int8)
        return Genome(mendel, sexes, scalar, wiring, 0.0)


def _crossover_mask(chroms, total, rate, rng) -> np.ndarray:
    """True where the gamete takes copy 1. Per chromosome: random start strand, then
    switch strands at a few random breakpoints (crossover)."""
    mask = np.empty(total, dtype=bool)
    for start, rows, row_len in chroms:
        strand = np.zeros(rows, dtype=np.int8)
        n_cross = rng.poisson(rate) if rows > 1 else 0
        if n_cross:
            points = rng.integers(1, rows, n_cross)
            np.add.at(strand, points, 1)
        pick = (np.cumsum(strand) + rng.integers(0, 2)) % 2
        mask[start : start + rows * row_len] = np.repeat(pick.astype(bool), row_len)
    return mask


def genetic_distance(a: Genome, b: Genome, spec: GenomeSpec) -> float:
    """How far apart two agents are, using sliding traits + neutral drift markers.
    Used to tell species apart and for how well they can breed."""
    ta, tb = a.trait_scores(spec), b.trait_scores(spec)
    ma, mb = a.markers(spec), b.markers(spec)
    return float(0.5 * np.mean(np.abs(ta - tb)) + np.mean(np.abs(ma - mb)))


def fertility_between(a: Genome, b: Genome, spec: GenomeSpec, scale: float) -> float:
    """1.0 for the same species, falling toward 0 as genomes drift apart."""
    d = genetic_distance(a, b, spec)
    return float(np.exp(-max(0.0, d - 0.5) / scale))
