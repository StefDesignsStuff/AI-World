"""The tribe without Godot: a pretend world answers its messages."""
import numpy as np

from aiworld.interface import ACTION_DIM, WORLD_DIM
from aiworld.tribe import OWN_DIM, Tribe, name_of, neighbours


class PretendWorld:
    def __init__(self):
        self.said = []

    def send(self, msg, blob=None):
        assert blob is None or len(blob) == len(msg["ids"]) * ACTION_DIM * 4
        self.said.append(msg)

    def answer(self):
        n = len(self.said[-1]["ids"])
        e = {"ate_kcal": 0.1, "drank": 0.0, "juice": 0.0, "hurt": 0.0, "ambient_temp": 25.0, "body_temp": 37.0,
             "damage": {}, "light": 1.0, "effort": 0.0, "holding": 0.0, "day_fraction": 0.4}
        pos = [[24000.0 + 2 * k, 0.0, 0.0] for k in range(n)]
        return {"events": [e] * n, "pos": pos, "watch": 0}, np.zeros((n, WORLD_DIM + OWN_DIM), np.float32)


def test_lives_dies_and_goes_on(tmp_path):
    t, w = Tribe(1, agents=4, capacity=6), PretendWorld()
    assert len(t.hello()["people"]) == 4 and t.hello()["needs_home"]
    for _ in range(20):
        t.tick(w)
    assert (t.kcal[:4] > 1000).all() and (t.kcal[4:] == 0).all()
    assert w.said[-1]["show"]["alive"] == 4
    t.pop.kill(2)
    t.news.append({"slot": 2, "cause": "test"})
    t.tick(w)
    assert w.said[-1]["ids"] == [0, 1, 3] and w.said[-1]["deaths"][0]["slot"] == 2
    t.save(tmp_path / "t.pkl")
    again = Tribe.load(tmp_path / "t.pkl")
    assert again.alive == 3 and not again.hello()["needs_home"]
    assert np.array_equal(again.pop.brain.params, t.pop.brain.params)


def test_a_birth_reaches_the_world():
    t, w = Tribe(1, agents=4, capacity=6), PretendWorld()
    t.tick(w)
    t.pop.conceive(0, 1)
    t.pop.preg_left[0] = 0.1
    t.tick(w)
    t.tick(w)
    baby = w.said[-1]["births"][0]
    assert baby["mum"] == 0 and baby["slot"] in w.said[-1]["ids"] and t.births == 1


def test_only_learners_change():
    t, w = Tribe(1, agents=4), PretendWorld()
    t.pop.learns[:2] = False
    before = t.pop.brain.params.copy()
    for _ in range(40):
        t.tick(w)
    changed = (t.pop.brain.params != before).any(axis=1)
    assert changed[:4].tolist() == [False, False, True, True]


def test_neighbours_and_names():
    near = neighbours(np.array([[0.0, 0, 0], [1, 0, 0], [50, 0, 0]]), np.array([3, 5, 7]))
    assert sorted(map(tuple, near[:, :2].astype(int))) == [(3, 5), (5, 3)] and np.allclose(near[:, 2], 0.8)
    assert len({name_of(k) for k in range(300)}) == 300
