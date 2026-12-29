import numpy as np

from aiworld.brain import BrainBatch


def tiny(N=3, D=5, H=4, M=3, A=2, dtype=np.float64, seed=0):
    rng = np.random.default_rng(seed)
    b = BrainBatch(N, D, H, M, A, dtype=dtype)
    for i in range(N):
        w = rng.normal(0, 0.5, b.P)
        b.set_agent(i, w, hidden=H - (i % 2), memory=M - (i == 2), input_mask=np.ones(D), lr=0.01)
    return b, rng


def test_backprop_through_time_matches_finite_differences():
    b, rng = tiny()
    N, D, M, A, T = b.N, b.D, b.M, b.A, 4
    X = rng.normal(size=(T + 1, N, D)); Ac = rng.normal(size=(T, N, A)); m0 = rng.normal(size=(N, M))
    reset = np.zeros((T + 1, N)); reset[2, 1] = 1
    gmu, gls = rng.normal(size=(T, N, A)), rng.normal(size=(N, A))
    gv, gp = rng.normal(size=(T + 1, N)), rng.normal(size=(T, N, D))

    def S(p):
        c = b.forward_window(X, Ac, m0, reset, params=p)
        return (sum((gmu[t] * c[t]["mu"]).sum() + (gp[t] * c[t]["pred"]).sum() for t in range(T))
                + sum((gv[t] * c[t]["value"]).sum() for t in range(T + 1)) + (gls * c[0]["logstd"]).sum())

    g = b.backward(b.forward_window(X, Ac, m0, reset), gmu, gls, gv, gp, reset)
    p = b.params.copy()
    num = np.zeros_like(p)
    for n in range(N):
        for k in range(b.P):
            p[n, k] += 1e-6; hi = S(p); p[n, k] -= 2e-6; lo = S(p); p[n, k] += 1e-6
            num[n, k] = (hi - lo) / 2e-6
    a0, b0, _ = b.offsets["R"]
    keep = np.ones(b.P, bool); keep[a0:b0] = False   # instincts aren't trained
    assert np.abs(num[:, keep] - g[:, keep]).max() < 1e-6


def test_agents_are_independent_in_the_batch():
    b, rng = tiny(N=4, dtype=np.float32)
    x = rng.normal(size=(4, b.D)).astype(np.float32)
    out1 = b.step(x, b.memory)["mu"].copy()
    b.params[3] += 1.0       # change only agent 3's brain
    out2 = b.step(x, b.memory)["mu"]
    assert np.allclose(out1[:3], out2[:3])
    assert not np.allclose(out1[3], out2[3])


def test_switched_off_units_do_nothing():
    b, rng = tiny(N=2, H=6, dtype=np.float64)
    b.h_mask[0, 3:] = 0
    x = rng.normal(size=(2, b.D))
    before = b.step(x, b.memory)["mu"][0].copy()
    W1 = b.view("W1")
    W1[0, 3:, :] += 5.0       # rewiring a switched-off neuron changes nothing
    assert np.allclose(before, b.step(x, b.memory)["mu"][0])


def test_memory_carries_information_across_ticks():
    b, rng = tiny(N=1, dtype=np.float64)
    x1, x0 = rng.normal(size=(1, b.D)), np.zeros((1, b.D))
    b.memory[:] = 0
    b.act(x1, rng); a = b.step(x0, b.memory)["mu"].copy()
    b.memory[:] = 0
    b.act(-x1, rng); c = b.step(x0, b.memory)["mu"]
    assert not np.allclose(a, c)   # same input now, different past -> different output


def test_instincts_are_not_learned():
    b, rng = tiny(N=2, dtype=np.float64)
    R0 = b.view("R").copy()
    T = 8
    X = rng.normal(size=(T + 1, 2, b.D)); Ac = rng.normal(size=(T, 2, b.A)); Rw = rng.normal(size=(T, 2))
    for _ in range(5):
        b.learn(X, Ac, Rw, np.zeros((2, b.M)))
    assert np.array_equal(b.view("R"), R0)


def test_learning_improves_a_simple_choice():
    """Contextual choice: sense says left or right, reward if the action sign matches."""
    rng = np.random.default_rng(1)
    N, D, H, M, A, T = 16, 4, 8, 4, 1, 16
    b = BrainBatch(N, D, H, M, A, dtype=np.float32)
    for i in range(N):
        w = b.random_wiring(rng)
        b.set_agent(i, w, hidden=H, memory=M, input_mask=np.ones(D), lr=0.01)

    def run(train):
        total = 0.0
        X = np.zeros((T + 1, N, D), np.float32); Ac = np.zeros((T, N, A), np.float32); Rw = np.zeros((T, N), np.float32)
        m0 = b.memory.copy()
        side = rng.choice([-1.0, 1.0], size=(T + 1, N))
        X[..., 0] = side
        for t in range(T):
            a, _ = b.act(X[t], rng)
            Ac[t] = a
            Rw[t] = np.sign(a[:, 0]) == side[t]
        total = Rw.mean()
        if train:
            b.learn(X, Ac, Rw, m0, entropy_coef=0.0)
        return total

    before = np.mean([run(False) for _ in range(20)])
    for _ in range(400):
        run(True)
    after = np.mean([run(False) for _ in range(20)])
    assert before < 0.65
    assert after > 0.8, (before, after)


def test_a_dull_life_teaches_little_and_wishes_stay_in_reach():
    """One agent alone with rewards that mean nothing: after something big has happened once,
    small random ups and downs must not push its habits around (they used to: a lone agent's
    dull moments counted as much as its best ones)."""
    rng = np.random.default_rng(0)
    b = BrainBatch(1, 30, 12, 6, 5)
    b.set_agent(0, b.random_wiring(rng), hidden=12, memory=6, input_mask=np.ones(30), lr=0.003)
    X = rng.normal(0, 0.5, (17, 1, 30)).astype(np.float32)
    before = b.step(X[0], np.zeros((1, 6), np.float32))["mu"].copy()
    for n in range(400):
        acts = np.zeros((16, 1, 5), np.float32)
        for t in range(16):
            acts[t], _ = b.act(X[t], rng)
        R = rng.normal(0, 0.001, (16, 1)).astype(np.float32)
        if n == 0:
            R[8] = 1.0
        b.learn(X, acts, R, np.zeros((1, 6), np.float32))
    after = b.step(X[0], np.zeros((1, 6), np.float32))["mu"]
    assert np.abs(after - before).max() < 0.5
    # and a wish far out of reach is pulled back
    b.view("bp")[0, 0] += 4.0
    for _ in range(400):
        for t in range(16):
            acts[t], _ = b.act(X[t], rng)
        b.learn(X, acts, np.zeros((16, 1), np.float32), np.zeros((1, 6), np.float32))
    assert b.step(X[0], np.zeros((1, 6), np.float32))["mu"][0, 0] < 2.0


def test_a_memory_is_not_drummed_in_forever():
    """Reliving one good moment again and again teaches it once: the moves get likelier, but the
    agent keeps trying things. It used to end up certain about every chance twitch of that moment."""
    from aiworld.brain import ENOUGH
    b = BrainBatch(1, 5, 6, 3, 2)
    rng = np.random.default_rng(0)
    b.set_agent(0, b.random_wiring(rng), hidden=6, memory=3, input_mask=np.ones(5, np.float32), lr=0.003)
    T, X = 8, rng.normal(size=(9, 1, 5)).astype(np.float32)
    acts, logp = np.zeros((T, 1, 2), np.float32), np.zeros((T, 1, 2), np.float32)
    for t in range(T):
        acts[t], info = b.act(X[t], rng)
        logp[t] = info["logp"]
    spread = b.view("logstd").copy()
    R = np.zeros((T, 1), np.float32)
    R[-1] = 0.4
    for _ in range(1000):
        b.learn(X, acts, R, np.zeros((1, 3), np.float32), behaviour_logp=logp, entropy_coef=0.0)
    assert (b.view("logstd") - spread > -0.35).all()
    assert ENOUGH < 1
