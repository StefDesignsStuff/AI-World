"""The eye nerve squeezes 1,000 lidar dots into patches without losing small things."""
import numpy as np
import pytest

from aiworld import fastbrain
from aiworld.eyenerve import LOUDER, PATCH_DIM, EyeNerve
from aiworld.interface import DOTS, DOTS_SLICE, SENSOR_DIM, dot_places, gaze_index, intero_index, ray_index

NERVE = EyeNerve(32, 32)


def grass(rng, n=1):
    x = np.zeros((n, SENSOR_DIM), np.float32)
    d = x[:, DOTS_SLICE].reshape(n, DOTS, 4)
    d[:] = (0.5, 0.3, 0.5, 0.2)
    d += rng.normal(0, 0.03, d.shape)
    return x, d


def test_other_senses_pass_through_untouched():
    x = np.random.default_rng(0).random((3, SENSOR_DIM)).astype(np.float32)
    y = NERVE.squeeze(x)
    assert y.shape == (3, NERVE.dim) and NERVE.dim < 1100
    for i in (ray_index(3, "g"), gaze_index("aim_up"), intero_index("hunger"), SENSOR_DIM - 1):
        assert np.array_equal(y[:, NERVE.index(i)], x[:, i])


def test_one_dot_on_a_berry_is_not_averaged_away():
    rng = np.random.default_rng(1)
    for dot in rng.integers(0, DOTS, 50):
        x, d = grass(rng)
        d[0, dot] = (0.3, 0.9, 0.1, 0.2)
        patches = NERVE.squeeze(x)[0, NERVE.dots].reshape(-1, PATCH_DIM)
        p = NERVE.home[dot, 0]
        assert np.allclose(patches[p, 6:] / LOUDER, (-0.2, 0.6, -0.4, 0.0), atol=0.12)
        assert not np.delete(patches, p, axis=0)[:, 4:].any()       # plain grass: nothing stands out
        assert np.allclose(patches[p, 4:6], NERVE.place[dot, 0])


def test_borrowed_dots_move_to_the_focus_patches():
    x, _ = grass(np.random.default_rng(2))
    for borrowed in (0.0, 1.0):
        x[:, gaze_index("borrowed")] = borrowed
        patches = NERVE.squeeze(x)[0, NERVE.dots].reshape(-1, PATCH_DIM)
        assert (patches[32:, 0] > 0.0).all() == (borrowed == 1.0)      # focus patches see something
        assert (patches[:32, 0] > 0.0).mean() > 0.9                    # the wide view stays


def test_every_patch_has_enough_dots():
    for k in (0, 1):
        assert np.bincount(NERVE.home[:, k] - 32 * k, minlength=32).min() >= 10
    assert np.abs(NERVE.place).max() < 2.0


@pytest.mark.skipif(not fastbrain.available(), reason="no fast brains")
def test_c_version_matches():
    rng = np.random.default_rng(3)
    x = rng.random((9, SENSOR_DIM)).astype(np.float32)
    x[:, DOTS_SLICE.start::12] = 1.0       # some dots see nothing
    x[4, DOTS_SLICE.start:DOTS_SLICE.stop:4] = 1.0       # agent 4 sees nothing at all
    who = np.arange(9) != 7
    a, b = NERVE.squeeze(x, who, fast=False), NERVE.squeeze(x, who)
    pa, pb = (v[:, NERVE.dots].reshape(9, -1, PATCH_DIM) for v in (a, b))
    same = np.isclose(pa, pb, atol=1e-5).all(axis=2)
    assert np.allclose(pa[..., :4], pb[..., :4], atol=1e-5)
    assert same.mean() > 0.97       # two dots that stand out equally: either may win
    assert not b[7, NERVE.dots].any()


def test_nerve_can_be_switched_off():
    x = np.random.default_rng(4).random((2, SENSOR_DIM)).astype(np.float32)
    off = EyeNerve(0, 0)
    assert off.dim == SENSOR_DIM and np.array_equal(off.squeeze(x), x)
    assert off.index(intero_index("hunger")) == intero_index("hunger")
