import numpy as np
import pytest

from aiworld import tuning
from aiworld.brain import brain_layout
from aiworld.genome import SEX_X, SEX_Y, Genome, GenomeSpec, fertility_between, genetic_distance

T = tuning.load()


def small_spec(**kw):
    layout = brain_layout(5, 4, 3, 2)
    return GenomeSpec(polygenic_loci=6, neutral_markers=8, wiring_layout=layout, **kw)


def make(spec, rng, sex, **kw):
    return Genome.founder(spec, rng, sex=sex, **kw)


def set_eye(g, spec, a, b):
    j = spec.mendel_names.index("eye_colour")
    g.mendel[0, j], g.mendel[1, j] = a, b


def test_dominant_beats_recessive():
    spec = small_spec(mendelian_mutation_rate=0.0)
    rng = np.random.default_rng(0)
    mum, dad = make(spec, rng, SEX_X), make(spec, rng, SEX_Y)
    set_eye(mum, spec, 0, 0)  # brown/brown
    set_eye(dad, spec, 2, 2)  # blue/blue
    kids = [Genome.child(mum, dad, spec, rng) for _ in range(50)]
    assert all(k.mendel_phenotype(spec)["eye_colour"] == "brown" for k in kids)
    # ...but they all secretly carry blue
    j = spec.mendel_names.index("eye_colour")
    assert all(2 in k.mendel[:, j] for k in kids)


def test_hidden_recessive_shows_up_a_quarter_of_the_time():
    spec = small_spec(mendelian_mutation_rate=0.0)
    rng = np.random.default_rng(1)
    mum, dad = make(spec, rng, SEX_X), make(spec, rng, SEX_Y)
    set_eye(mum, spec, 0, 2)  # brown, carries blue
    set_eye(dad, spec, 0, 2)
    assert mum.mendel_phenotype(spec)["eye_colour"] == "brown"
    blue = sum(Genome.child(mum, dad, spec, rng).mendel_phenotype(spec)["eye_colour"] == "blue" for _ in range(2000))
    assert 0.21 < blue / 2000 < 0.29


def test_polygenic_kids_land_between_parents():
    spec = small_spec(scalar_mutation_rate=0.0)
    rng = np.random.default_rng(2)
    h = spec.trait_index["height"]
    mum = make(spec, rng, SEX_X, trait_means={"height": 2.0}, trait_sd=0.1)
    dad = make(spec, rng, SEX_Y, trait_means={"height": -2.0}, trait_sd=0.1)
    kids = np.array([Genome.child(mum, dad, spec, rng).trait_scores(spec)[h] for _ in range(300)])
    mid = 0.5 * (mum.trait_scores(spec)[h] + dad.trait_scores(spec)[h])
    assert abs(kids.mean() - mid) < 0.15
    assert kids.std() > 0.0                       # some spread
    assert kids.max() < mum.trait_scores(spec)[h]  # tall x short -> mostly medium
    assert kids.min() > dad.trait_scores(spec)[h]


def test_sex_ratio_and_parent_check():
    spec = small_spec()
    rng = np.random.default_rng(3)
    mum, dad = make(spec, rng, SEX_X), make(spec, rng, SEX_Y)
    boys = sum(Genome.child(mum, dad, spec, rng).is_male for _ in range(1000))
    assert 420 < boys < 580
    with pytest.raises(ValueError):
        Genome.child(dad, mum, spec, rng)


def test_crossover_mixes_copies_on_a_chromosome():
    spec = small_spec(scalar_mutation_rate=0.0, crossovers_per_chromosome=2.0)
    rng = np.random.default_rng(4)
    g = make(spec, rng, SEX_X)
    g.scalar[0] = 0.0
    g.scalar[1] = 1.0
    mixed = 0
    for _ in range(50):
        gam = g.meiosis(spec, rng)
        start, rows, _ = spec.scalar_chroms[0]
        chunk = gam.scalar[start:start + rows]
        mixed += (chunk.min() == 0.0) and (chunk.max() == 1.0)
    assert mixed > 20  # recombinant chromosomes are common


def test_wiring_crossover_only_between_neuron_rows():
    spec = small_spec(wiring_mutation_rate=0.0, crossovers_per_chromosome=3.0)
    rng = np.random.default_rng(5)
    g = make(spec, rng, SEX_X)
    g.wiring[0] = 0.0
    g.wiring[1] = 1.0
    off, (rows, cols) = spec.wiring_offsets["W1"][0], spec.wiring_offsets["W1"][1]
    for _ in range(20):
        w = g.meiosis(spec, rng).wiring[off: off + rows * cols].reshape(rows, cols)
        assert np.all((w.min(axis=1) == w.max(axis=1)))  # each neuron comes whole from one copy


def test_mutations_happen_at_about_the_set_rate():
    spec = small_spec(scalar_mutation_rate=0.05, wiring_mutation_rate=0.0, mendelian_mutation_rate=0.0)
    rng = np.random.default_rng(6)
    g = make(spec, rng, SEX_X)
    g.scalar[1] = g.scalar[0]  # homozygous everywhere -> any change is a mutation
    changed = []
    for _ in range(200):
        gam = g.meiosis(spec, rng)
        changed.append(np.mean(gam.scalar != g.scalar[0]))
    assert 0.035 < np.mean(changed) < 0.065


def test_species_distance_and_fertility():
    spec = small_spec()
    rng = np.random.default_rng(7)
    a1, a2 = make(spec, rng, SEX_X, marker_mean=0.0), make(spec, rng, SEX_Y, marker_mean=0.0)
    far = make(spec, rng, SEX_Y, marker_mean=3.0, trait_means={"size": 3, "speed": -3})
    assert genetic_distance(a1, a2, spec) < genetic_distance(a1, far, spec)
    assert fertility_between(a1, a2, spec, 0.6) > fertility_between(a1, far, spec, 0.6)
