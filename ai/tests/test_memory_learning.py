"""Can a brain learn to use its memory? Reward for telling which side it saw one tick ago."""
import numpy as np

from aiworld.brain import BrainBatch
from aiworld.replay import UsualReward

N, D, H, M, A, T = 24, 40, 24, 12, 4, 16


def recall_score(rate: float, windows: int = 700, seed: int = 1) -> float:
    rng = np.random.default_rng(seed)
    b = BrainBatch(N, D, H, M, A)
    for i in range(N):
        b.set_agent(i, b.random_wiring(rng), hidden=H, memory=M, input_mask=np.ones(D), lr=0.003)
    usual = UsualReward(N, rate)
    flip = lambda: rng.choice([-1.0, 1.0], N)

    def see(side):
        x = rng.normal(0, 0.2, (N, D)).astype(np.float32)
        x[:, :6] += 0.5 * side[:, None]
        return x

    before, side = flip(), flip()
    X = np.zeros((T + 1, N, D), np.float32)
    X[0] = see(side)
    scores = []
    for _ in range(windows):
        m0 = b.memory.copy()
        acts, R = np.zeros((T, N, A), np.float32), np.zeros((T, N), np.float32)
        for t in range(T):
            acts[t], _ = b.act(X[t], rng)
            right = np.sign(acts[t][:, 1]) == before
            R[t] = 0.5 * (np.sign(acts[t][:, 0]) == side) + 0.5 * right
            scores.append(right.mean())
            before, side = side, flip()
            X[t + 1] = see(side)
        R = usual.subtract(R, np.ones((T, N)), np.zeros((T + 1, N)), np.ones(N, bool))
        b.learn(X, acts, R, m0)
        X[0] = X[T]
    return float(np.mean(scores[-50 * T:]))


def test_brains_learn_to_remember():
    assert recall_score(0.01) > 0.8


def test_usual_reward_ignores_sleep_and_the_slots_last_owner():
    u = UsualReward(3, 0.01)
    R = np.array([[9.0, 2.0, 5.0], [9.0, 2.0, 5.0], [1.0, 8.0, 5.0], [1.0, 8.0, 5.0]], np.float32)
    active = np.ones((4, 3), np.float32)
    active[2:, 1] = 0            # agent 1 slept through the last two ticks
    active[:, 2] = 0             # agent 2 slept all along
    reset = np.zeros((5, 3), np.float32)
    reset[2, 0] = 1              # slot 0 got a newborn at tick 2
    out = u.subtract(R, active, reset, active.any(axis=0))
    assert u.level.tolist() == [1.0, 2.0, 0.0]
    assert np.allclose(out, R - u.level)
