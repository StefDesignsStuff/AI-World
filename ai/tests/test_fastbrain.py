"""The C brains must do exactly what the readable numpy brains do (up to float rounding)."""
import numpy as np
import pytest

from aiworld import fastbrain
from aiworld.brain import BrainBatch
from aiworld.replay import ReplayBuffer, Window

pytestmark = pytest.mark.skipif(not fastbrain.available(), reason=f"no fast brains: {fastbrain.why_not()}")

N, D, H, M, A, T = 7, 83, 20, 10, 9, 16


def pair(seed=0):
    """The same agents twice: numpy and C. Mixed brain sizes, some inputs switched off."""
    rng = np.random.default_rng(seed)
    both = [BrainBatch(N, D, H, M, A, fast=False, seeing_rate=0.3),
            BrainBatch(N, D, H, M, A, fast=True, seeing_rate=0.3)]
    for i in range(N):
        w = both[0].random_wiring(rng)
        a, b_, _ = both[0].offsets["R"]
        w[a:b_] = rng.normal(0, 0.2, b_ - a) * (rng.random(b_ - a) < 0.1)
        mask = np.ones(D)
        mask[20 + 5 * i: 60] = 0
        for b in both:
            b.set_agent(i, w, hidden=H - 2 * i, memory=M - i, input_mask=mask, lr=0.003 * (1 + i % 3))
            b.surprise[:] = 1.0 + 0.5 * (np.arange(D) % 3)
    return both, rng


def window(rng):
    X = rng.normal(size=(T + 1, N, D)).astype(np.float32)
    Acts = rng.normal(size=(T, N, A)).astype(np.float32)
    Acts[:, 6] *= 5         # agent 6 does things its brain never would (possession)
    R = rng.normal(size=(T, N)).astype(np.float32)
    reset = np.zeros((T + 1, N), np.float32)
    reset[0, 2] = reset[6, 1] = reset[T, 3] = 1
    active = (rng.random((T, N)) < 0.8).astype(np.float32)
    return X, Acts, R, reset, active


def exact_copy(b):
    """The numpy brains again, with 64-bit numbers: the closest thing to the true answer."""
    e = BrainBatch(N, D, H, M, A, dtype=np.float64, seeing_rate=b.seeing_rate)
    for k in ("params", "birth", "lr", "in_mask", "h_mask", "m_mask", "surprise", "stakes"):
        setattr(e, k, getattr(b, k).astype(np.float64))
    return e


def same_brains(slow, fast, tol):
    # Adam turns rounding noise into visible steps where a gradient is almost exactly 0,
    # so a single weight may be off by more than the rest.
    for name, _ in slow.layout:
        for arr in ("params", "adam_m", "adam_v"):
            s, f = slow.view(name, getattr(slow, arr)), fast.view(name, getattr(fast, arr))
            gap = np.abs(s - f)
            assert gap.mean() < tol / 10 and gap.max() < tol * 10, (name, arr, gap.mean(), gap.max())
    assert np.array_equal(slow.adam_t, fast.adam_t)


def test_thinking_matches():
    (slow, fast), rng = pair()
    noise = 1 + rng.random(N).astype(np.float32)
    for t in range(12):
        x = rng.normal(size=(N, D)).astype(np.float32)
        forced, mask = rng.normal(size=(N, A)).astype(np.float32), rng.random(N) < 0.3     # possessed
        (a1, i1), (a2, i2) = (b.act(x, np.random.default_rng(t), noise, forced, mask) for b in (slow, fast))
        assert np.allclose(a2[mask], forced[mask])
        assert np.allclose(a1, a2, atol=1e-5)
        assert np.allclose(slow.memory, fast.memory, atol=1e-6)
        for k in ("value", "mu"):
            assert np.allclose(i1[k], i2[k], atol=1e-5), k
        assert np.allclose(i1["logp"], i2["logp"], atol=1e-3)
        assert np.allclose(i1["pred"] * slow.in_mask, i2["pred"], atol=1e-5)


def test_dead_agents_are_skipped():
    (_, fast), rng = pair()
    fast.memory[:] = 0.3
    who = np.arange(N) != 4
    x = rng.normal(size=(N, D)).astype(np.float32)
    a, _ = fast.act(x, rng, who=who)
    assert not a[4].any() and not fast.memory[4].any() and a[who].any(axis=1).all()


@pytest.mark.parametrize("asleep", [False, True])
@pytest.mark.parametrize("clip", [1.0, 0.01, 1e9])
def test_learning_matches(asleep, clip):
    """asleep = replayed memories, with old log-probs. clip = how hard big lessons are toned down."""
    (slow, fast), rng = pair()
    agents = np.array([1, 1, 1, 1, 0, 1, 1], bool)
    for _ in range(10):
        X, Acts, R, reset, active = window(rng)
        m0 = (rng.normal(0, 0.3, (N, M)) * slow.m_mask).astype(np.float32)
        logp = rng.normal(-1, 0.5, (T, N, A)).astype(np.float32) if asleep else None
        lr_scale = rng.random(N).astype(np.float32)
        s, f = (b.learn(X, Acts, R, m0, reset=reset, active=active, behaviour_logp=logp, grad_clip=clip,
                        lr_scale=lr_scale, agents=agents) for b in (slow, fast))
        for k in s:
            assert np.allclose(s[k], f[k], rtol=1e-3, atol=1e-5), k
    same_brains(slow, fast, 1e-4)


def test_long_learning_drifts_no_more_than_numpy():
    """After 100 lessons, awake and asleep mixed, C is as close to the true answer as numpy."""
    (slow, fast), rng = pair()
    exact = exact_copy(slow)
    for n in range(100):
        X, Acts, R, reset, active = window(rng)
        m0 = (rng.normal(0, 0.3, (N, M)) * slow.m_mask).astype(np.float32)
        logp = rng.normal(-1, 0.5, (T, N, A)).astype(np.float32) if n % 2 else None
        for b in (slow, fast, exact):
            b.learn(X, Acts, R, m0, reset=reset, active=active, behaviour_logp=logp)
    off_slow, off_fast = (np.abs(b.params - exact.params).mean() for b in (slow, fast))
    learned = np.abs(exact.params - exact.birth).mean()
    assert off_fast < 2 * off_slow and off_fast < 1e-4 * learned


def test_broken_numbers_are_handled_the_same():
    (slow, fast), rng = pair()
    X, Acts, R, reset, active = window(rng)
    R[3, 0] = np.nan      # breaks agent 0's action and value lessons, not its predictions
    active[:, 0] = 0
    active[3, 1:] = 1
    for b in (slow, fast):
        b.learn(X, Acts, R, np.zeros((N, M), np.float32), reset=reset, active=active)
        assert np.isfinite(b.params).all()
    same_brains(slow, fast, 1e-4)


def test_sleep_replay_matches():
    (slow, fast), rng = pair()
    buf = ReplayBuffer(3, T, N, D, A, M)
    w = Window(T, N, D, A, M)
    for _ in range(4):
        w.X, w.A, w.R, w.reset, w.active = window(rng)
        w.logp = rng.normal(-1, 0.5, (T, N, A)).astype(np.float32)
        w.m0 = (rng.normal(0, 0.3, (N, M)) * slow.m_mask).astype(np.float32)
        buf.store(w, np.arange(N) != 5)
    sleepers = np.array([1, 0, 1, 1, 1, 1, 1], bool)     # agent 5 has no memories to relive
    for _ in range(5):
        for b in (slow, fast):
            buf.replay_into(b, sleepers, np.random.default_rng(1), gamma=0.97, lam=0.9, value_coef=0.5,
                            forward_coef=1.0, entropy_coef=0.002, grad_clip=1.0)
    assert slow.adam_t.tolist() == [5, 0, 5, 5, 5, 0, 5]
    same_brains(slow, fast, 1e-4)


def test_tidy_matches():
    (slow, fast), _ = pair()
    for b in (slow, fast):
        b.params[2, 5], b.params[2, 6], b.params[3, 7] = np.nan, np.inf, -99.0
        assert b.tidy(np.arange(N) < 5, 0.01) == 3
    same_brains(slow, fast, 1e-6)


def test_number_of_cores_changes_nothing(monkeypatch):
    results = []
    for n in (1, 3):
        monkeypatch.setattr(fastbrain, "threads", n)
        (_, fast), rng = pair()
        for _ in range(3):
            X, Acts, R, reset, active = window(rng)
            fast.learn(X, Acts, R, np.zeros((N, M), np.float32), reset=reset, active=active)
        results.append(fast.params.copy())
    assert np.allclose(*results, atol=1e-6)
