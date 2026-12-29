"""The one AI of the game: saving a life and going on, and the reflexes it is born with."""
import numpy as np
import pytest

from aiworld.interface import (SENSOR_DIM, SensorFrame, WorldEvents, action_index, intero_index,
                               own_index, touch_index)
from aiworld.life import OneLife
from aiworld.population import Population


class QuietWorld:
    """Stands in for GodotLink: nothing to see, a bite now and then."""
    pos = [1.0, 2.0, 3.0]
    time_of_day = 9000.0
    day_fraction = 0.4
    juice = 0.0

    def __init__(self):
        self.n = 0

    def step(self, action, rays, sight, **_):
        self.n += 1
        ev = WorldEvents(ate_kcal=np.zeros(2, np.float32), drank=np.zeros(2, np.float32))
        ev.ate_kcal[0] = 0.02 * (self.n % 10 == 0)
        return SensorFrame.empty(2), ev


def test_a_life_goes_on_where_it_was_saved(tmp_path):
    a, world = OneLife(5, world=7), QuietWorld()
    for _ in range(40):
        a.tick(world)
    a.save(tmp_path / "life.pkl")
    b = OneLife.load(tmp_path / "life.pkl", world=7)
    assert (b.name, b.ticks, b.pos) == (a.name, 40, [1.0, 2.0, 3.0])
    assert b.kcal == a.kcal > 0
    world_b = QuietWorld()
    world_b.n = world.n
    for _ in range(40):
        a.tick(world)
        b.tick(world_b)
    np.testing.assert_array_equal(a.pop.brain.params[0], b.pop.brain.params[0])
    np.testing.assert_array_equal(a.action, b.action)


def test_another_planet_means_a_new_home(tmp_path):
    a = OneLife(1, world=7)
    a.tick(QuietWorld())
    a.save(tmp_path / "life.pkl")
    b = OneLife.load(tmp_path / "life.pkl", world=8)
    assert b.pos is None and b.hello()["needs_home"]


def test_a_broken_save_is_kept_aside(tmp_path):
    (tmp_path / "life.pkl").write_bytes(b"not a life")
    assert OneLife.load(tmp_path / "life.pkl") is None
    assert (tmp_path / "life.old.pkl").read_bytes() == b"not a life"
    assert OneLife.load(tmp_path / "life.pkl") is None     # and a missing one is just a new start


@pytest.fixture(scope="module")
def reflexes():
    pop = Population(seed=0, capacity=1)
    pop.seed(1)
    R = pop.brain.view("R")[0]

    def pull(action, **senses):
        """How much these senses push an action by instinct alone."""
        x = np.zeros(SENSOR_DIM, np.float32)
        for name, v in senses.items():
            kind, _, what = name.partition("__")
            i = {"touch": lambda: touch_index(what, "contact"), "own": lambda: own_index(what),
                 "body": lambda: intero_index(what)}[kind]()
            x[i] = v
        return float(R[action_index(action)] @ pop.nerve.around(x, 0.0))
    return pull


def test_hands_close_on_what_they_touch(reflexes):
    assert reflexes("grab", touch__right_hand=1.0) > 0.5
    assert reflexes("hand_side", touch__right_hand=1.0) > 0 > reflexes("hand_side", touch__left_hand=1.0)


def test_spits_out_what_is_not_food(reflexes):
    assert reflexes("drop", own__taste_bad=1.0) > 0.5
    assert reflexes("eat", own__taste_bad=1.0, body__holding=1.0) < 0
    assert reflexes("drop", own__taste_good=1.0) == 0.0


def test_thirst_keeps_you_awake():
    pop = Population(seed=0, capacity=2)
    pop.seed(2)
    pop.drives.sleep_pressure[:] = 1.0
    pop.drives.asleep[:] = True
    pop.body.water[:] = (0.05, 0.6)
    pop.tick(SensorFrame.empty(2), WorldEvents(), 9000.0)
    assert list(pop.drives.asleep) == [False, True]


def test_keeps_the_big_moments_not_the_last_ones():
    from aiworld.replay import ReplayBuffer, Window
    buf, w = ReplayBuffer(3, 4, 1, 2, 2, 1), Window(4, 1, 2, 2, 1)
    w.active[:] = 1.0
    for felt in (0.01, 0.9, 0.02, -0.8, 0.5, 0.01, 0.02, 0.01):
        w.R[2, 0] = felt
        buf.store(w, np.array([True]))
    assert sorted(buf.R[0, :, 2].tolist()) == pytest.approx([-0.8, 0.5, 0.9])


def test_a_life_from_before_the_new_memories_goes_on(tmp_path):
    a, world = OneLife(5), QuietWorld()
    for _ in range(40):
        a.tick(world)
    w, d = a.pop.window, a.pop.drives      # make it look like an old save
    w.logp = w.logp.sum(axis=2)
    del d.chill, d.swelter, a.pop.t["drives"]["easing"]
    a.pop.t["brain"]["base_lr"] = 0.003
    lr = a.pop.brain.lr[0]
    a.save(tmp_path / "life.pkl")
    b = OneLife.load(tmp_path / "life.pkl")
    assert b.ticks == 40 and b.pop.brain.lr[0] < 0.5 * lr
    np.testing.assert_array_equal(a.pop.brain.params[0], b.pop.brain.params[0])
    for _ in range(40):
        b.tick(world)
    assert np.isfinite(b.pop.brain.params).all()
