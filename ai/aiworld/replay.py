"""Short-term experience (the current learning window) and the day's memories that are
relived now and then while awake, and during sleep."""
from __future__ import annotations

import numpy as np

from . import fastbrain


class Window:
    """Collects T ticks for everyone, then hands them to the learner."""

    def __init__(self, T: int, capacity: int, D: int, A: int, M: int):
        self.T = T
        self.X = np.zeros((T + 1, capacity, D), np.float32)
        self.A = np.zeros((T, capacity, A), np.float32)
        self.R = np.zeros((T, capacity), np.float32)
        self.reset = np.zeros((T + 1, capacity), np.float32)
        self.active = np.zeros((T, capacity), np.float32)
        self.logp = np.zeros((T, capacity, A), np.float32)     # how likely each part of the move was
        self.m0 = np.zeros((capacity, M), np.float32)
        self.k = 0          # how many actions are stored so far

    def restart(self, memory: np.ndarray):
        """Last observation becomes the first of the next window."""
        self.X[0] = self.X[self.T]
        self.reset[0] = self.reset[self.T]
        self.reset[1:] = 0.0
        self.active[:] = 0.0
        self.R[:] = 0.0
        self.m0[:] = memory
        self.k = 0


class UsualReward:
    """What each agent is used to. Lessons are about better or worse *than usual*.

    Without this, an agent whose life is mostly nice thinks everything it just did was a good
    idea, and drifts into fixed habits. Easy lessons survive that, but subtle ones (like using
    its memory) drown. Taking off the usual level doesn't change which behaviour is best.
    """

    def __init__(self, capacity: int, rate: float):
        self.rate = rate                              # per learning window; 0 = off
        self.level = np.zeros(capacity, np.float32)
        self.seen = np.zeros(capacity, np.int64)

    def born(self, slot: int):
        self.level[slot] = 0.0
        self.seen[slot] = 0

    def subtract(self, R: np.ndarray, active: np.ndarray, reset: np.ndarray, agents: np.ndarray):
        """Update the usual level from one window, then return R [T, N] relative to it."""
        if self.rate <= 0.0:
            return R
        # only awake ticks of the current life: a newborn doesn't inherit the slot's last owner
        later_reset = np.cumsum(reset[:0:-1], axis=0)[::-1]     # resets after tick t
        w = active * (later_reset == 0)
        n = w.sum(axis=0)
        ok = np.asarray(agents, bool) & (n > 0)
        self.seen[ok] += 1
        rate = np.maximum(self.rate, 1.0 / np.maximum(self.seen, 1))    # quick at first
        mean = (R * w).sum(axis=0) / np.maximum(n, 1.0)
        self.level[ok] += (rate * (mean - self.level))[ok]
        return (R - self.level).astype(np.float32)


class ReplayBuffer:
    """Per agent the most eventful windows of its day: the best and the worst moments. A new
    window takes the place of the dullest one, if it is less dull. Older ones slowly fade.

    (It used to keep the last ones. That was only three minutes of a day, mostly of nothing.)"""

    FADE = 0.998      # per window that comes along

    def __init__(self, K: int, T: int, capacity: int, D: int, A: int, M: int):
        self.K, self.T = K, T
        self.X = np.zeros((capacity, K, T + 1, D), np.float16)
        self.A = np.zeros((capacity, K, T, A), np.float16)
        self.R = np.zeros((capacity, K, T), np.float32)
        self.reset = np.zeros((capacity, K, T + 1), np.float32)
        self.active = np.zeros((capacity, K, T), np.float32)
        self.logp = np.zeros((capacity, K, T, A), np.float32)
        self.m0 = np.zeros((capacity, K, M), np.float32)
        self.count = np.zeros(capacity, np.int32)
        self.score = np.zeros((capacity, K), np.float32)    # how eventful: the biggest feeling in it

    def clear(self, slot: int):
        self.count[slot] = 0
        self.score[slot] = 0.0

    def store(self, w: Window, agents: np.ndarray):
        for n in np.flatnonzero(agents):
            self.score[n] *= self.FADE
            felt = np.where(w.active[:, n] > 0, np.abs(w.R[:, n]), 0.0).max()
            if not np.isfinite(felt):
                continue
            p = self.count[n]
            if p == self.K:
                p = int(self.score[n].argmin())
                if felt < self.score[n, p]:
                    continue
            else:
                self.count[n] += 1
            self.score[n, p] = felt
            self.X[n, p] = w.X[:, n]
            self.A[n, p] = w.A[:, n]
            self.R[n, p] = w.R[:, n]
            self.reset[n, p] = w.reset[:, n]
            self.active[n, p] = w.active[:, n]
            self.logp[n, p] = w.logp[:, n]
            self.m0[n, p] = w.m0[n]

    def sample(self, agents: np.ndarray, rng: np.random.Generator):
        """One random stored window per selected agent, batched as [T, N, ...]."""
        N = self.count.shape[0]
        ok = agents & (self.count > 0)
        idx = np.where(ok, (rng.random(N) * np.maximum(self.count, 1)).astype(int), 0)
        ar = np.arange(N)
        X = self.X[ar, idx].astype(np.float32).transpose(1, 0, 2)
        A = self.A[ar, idx].astype(np.float32).transpose(1, 0, 2)
        R = self.R[ar, idx].T
        reset = self.reset[ar, idx].T
        active = self.active[ar, idx].T * ok[None, :]
        logp = self.logp[ar, idx].transpose(1, 0, 2)
        m0 = self.m0[ar, idx]
        return ok, X, A, R, reset, active, logp, m0

    def replay_into(self, brain, agents: np.ndarray, rng: np.random.Generator, **hyper):
        """Each of these agents relives one random stored window and learns from it."""
        if not brain.fast:
            ok, X, A, R, reset, active, logp, m0 = self.sample(agents, rng)
            return brain.learn(X, A, R, m0, reset=reset, active=active, behaviour_logp=logp,
                               agents=ok, **hyper)
        dice = rng.random(self.count.shape[0])       # same dice as sample()
        who = np.flatnonzero(agents & (self.count > 0))
        return fastbrain.learn_replay(brain, self, who, (dice[who] * self.count[who]).astype(np.int64), **hyper)
