"""Tiny blank brains, all agents batched into one set of arrays (CPU).

This file is the readable numpy version. When a C compiler is around, act / learn / tidy
run in fastbrain.c instead: same maths, much quicker (see fastbrain.py).

Per agent:
    senses x --(mask: ray-count gene)--> encoder (tanh, H units, brain-size gene masks some off)
            --> GRU memory (M cells, memory-size gene masks some off)
    features f = [encoder, memory]
    action mean  = Wp f + bp + R x       (R = inborn instinct reflexes, genetic, fixed in life)
    value        = wv f + bv             (how good things look right now)
    prediction   = Wf [f, action] + bf   (guess of the next senses -> curiosity)

Every agent has its *own* weights; batching means one matrix op runs all of them.
Gradients are written out by hand (no autograd lib needed, so no CUDA/torch dependency)
and checked against finite differences in the tests.
"""
from __future__ import annotations

import numpy as np

from . import fastbrain

LOG2PI = float(np.log(2.0 * np.pi))


def _sig(x):
    return 1.0 / (1.0 + np.exp(-np.clip(x, -30, 30)))


def _mv(W, x):
    """Batched matrix-vector: W [N, out, in], x [N, in] -> [N, out]."""
    return np.matmul(W, x[..., None])[..., 0]


def _mtv(W, y):
    """Batched transpose matrix-vector: W [N, out, in], y [N, out] -> [N, in]."""
    return np.matmul(y[:, None, :], W)[:, 0, :]


def brain_layout(D: int, H: int, M: int, A: int) -> list[tuple[str, tuple[int, ...]]]:
    F = H + M
    return [
        ("W1", (H, D)), ("b1", (H,)),
        ("Wz", (M, F)), ("bz", (M,)),
        ("Wr", (M, F)), ("br", (M,)),
        ("Wc", (M, F)), ("bc", (M,)),
        ("Wp", (A, F)), ("bp", (A,)),
        ("wv", (1, F)), ("bv", (1,)),
        ("Wf", (D, F + A)), ("bf", (D,)),
        ("logstd", (A,)),
        ("R", (A, D)),          # instincts: inherited, not changed by lifetime learning
    ]


NOT_LEARNED = ("R",)
SEEING = ("W1", "b1", "Wz", "bz", "Wr", "br", "Wc", "bc")     # the encoder and the memory
SURPRISING_MOVE = 3.0   # an action this many spreads from what the brain wanted isn't its own idea

# How big a lesson is, is measured against the biggest ones of this agent's last hour or so.
# (It used to be measured against the same eight seconds of all agents together. For an agent
# living alone that turned every dull moment into a big lesson about nothing: its habits
# wandered off at random and it forgot how to eat.)
STAKES_FADE = 0.003     # how fast big moments are forgotten, per lesson
QUIET = 0.02            # smaller differences than this never count as a full lesson
ENOUGH = 0.2            # a memory has nothing left to teach about a part of a move once that part has
                        # become this much likelier (if it went well) or less likely (if it went badly).
                        # (Without this every memory was drummed in dozens of times, with all the
                        # chance twitches of that moment, until the agent stopped trying anything new.)
REACH = 1.0             # pull back on wishes beyond -1..1: muscles can't do more, so nothing
                        # else would ever stop them from growing


class BrainBatch:
    def __init__(self, capacity: int, D: int, H: int, M: int, A: int, *, dtype=np.float32,
                 min_log_std: float = -2.5, max_log_std: float = 0.5, fast: bool | None = None,
                 seeing_rate: float = 1.0):
        self.N, self.D, self.H, self.M, self.A = capacity, D, H, M, A
        self.F = H + M
        self.dtype = dtype
        self.min_log_std, self.max_log_std = min_log_std, max_log_std
        # The encoder and memory may learn slower than the rest (1 = as fast). When they change
        # quickly, everything the agent already knew how to do was learned for a brain that
        # doesn't see that way any more, and it forgets faster than it learns.
        self.seeing_rate = seeing_rate
        self.layout = brain_layout(D, H, M, A)
        self.offsets = {}
        off = 0
        for name, shape in self.layout:
            size = int(np.prod(shape))
            self.offsets[name] = (off, off + size, shape)
            off += size
        self.P = off
        self.params = np.zeros((capacity, self.P), dtype=dtype)
        self.birth = np.zeros((capacity, self.P), dtype=dtype)   # genetic birth wiring (for repair)
        self.adam_m = np.zeros_like(self.params)
        self.adam_v = np.zeros_like(self.params)
        self.adam_t = np.zeros(capacity, dtype=np.int64)
        self.lr = np.zeros(capacity, dtype=dtype)
        self.in_mask = np.ones((capacity, D), dtype=dtype)
        self.h_mask = np.ones((capacity, H), dtype=dtype)
        self.m_mask = np.ones((capacity, M), dtype=dtype)
        self.memory = np.zeros((capacity, M), dtype=dtype)
        self.stakes = np.zeros(capacity, dtype=dtype)    # how big this agent's lessons usually are, squared
        self.surprise = np.ones(D, dtype=dtype)    # how much a wrong guess of each input counts
        self.learnable = np.ones(self.P, dtype=dtype)
        for name in NOT_LEARNED:
            a, b, _ = self.offsets[name]
            self.learnable[a:b] = 0.0
        self.see_end = self.offsets[SEEING[-1]][1]     # (they come first in the layout)
        # fast=None: use C if it works here. The C code is float32 only.
        self.fast = dtype == np.float32 and fast is not False and fastbrain.available()
        if fast and not self.fast:
            raise RuntimeError(f"no fast brains: {fastbrain.why_not() or 'they need float32'}")

    # ------------------------------------------------------------------ params
    def view(self, name: str, params: np.ndarray | None = None) -> np.ndarray:
        a, b, shape = self.offsets[name]
        p = self.params if params is None else params
        return p[:, a:b].reshape(p.shape[0], *shape)

    def views(self, params: np.ndarray | None = None) -> dict[str, np.ndarray]:
        return {name: self.view(name, params) for name, _ in self.layout}

    def set_agent(self, slot: int, wiring: np.ndarray, *, hidden: int, memory: int,
                  input_mask: np.ndarray, lr: float):
        """A newborn: birth wiring from genes, empty memory, fresh learning state."""
        self.params[slot] = wiring
        self.birth[slot] = wiring
        self.adam_m[slot] = 0.0
        self.adam_v[slot] = 0.0
        self.adam_t[slot] = 0
        self.lr[slot] = lr
        self.stakes[slot] = 0.0
        self.h_mask[slot] = 0.0
        self.h_mask[slot, :hidden] = 1.0
        self.m_mask[slot] = 0.0
        self.m_mask[slot, :memory] = 1.0
        self.in_mask[slot] = input_mask
        self.memory[slot] = 0.0

    def random_wiring(self, rng: np.random.Generator, scale: float = 1.0) -> np.ndarray:
        """Blank-but-random birth brain (seed agents). No knowledge, just noise."""
        w = np.zeros(self.P, dtype=np.float32)
        for name, shape in self.layout:
            a, b, _ = self.offsets[name]
            if len(shape) == 2 and name not in NOT_LEARNED:
                fan_in = shape[1]
                w[a:b] = rng.normal(0.0, scale / np.sqrt(fan_in), b - a)
        a, b, _ = self.offsets["logstd"]
        w[a:b] = -0.5
        return w

    # ------------------------------------------------------------------ forward
    def _masks(self, sel):
        if sel is None:
            return self.in_mask, self.h_mask, self.m_mask
        return self.in_mask[sel], self.h_mask[sel], self.m_mask[sel]

    def step(self, x, m, params=None, a=None, keep=False, sel=None):
        """One tick for everyone (or the `sel` rows, with `params` = those rows' weights).
        Returns dict with mu, logstd, value, new memory (and pred if an action is given)."""
        P = self.views(params)
        in_mask, h_mask, m_mask = self._masks(sel)
        xm = x * in_mask
        e_raw = np.tanh(_mv(P["W1"], xm) + P["b1"])
        e = e_raw * h_mask
        hcat = np.concatenate([e, m], axis=1)
        z = _sig(_mv(P["Wz"], hcat) + P["bz"])
        r = _sig(_mv(P["Wr"], hcat) + P["br"])
        rm = r * m
        hc2 = np.concatenate([e, rm], axis=1)
        c = np.tanh(_mv(P["Wc"], hc2) + P["bc"])
        m_new = ((1.0 - z) * m + z * c) * m_mask
        f = np.concatenate([e, m_new], axis=1)
        mu = _mv(P["Wp"], f) + P["bp"] + _mv(P["R"], xm)
        v = _mv(P["wv"], f)[:, 0] + P["bv"][:, 0]
        logstd = np.clip(P["logstd"], self.min_log_std, self.max_log_std)
        out = {"mu": mu, "logstd": logstd, "value": v, "memory": m_new, "f": f}
        if a is not None:
            g = np.concatenate([f, a], axis=1)
            out["pred"] = _mv(P["Wf"], g) + P["bf"]
            out["g"] = g
        if keep:
            out.update(xm=xm, e_raw=e_raw, e=e, m=m, hcat=hcat, z=z, r=r, hc2=hc2, c=c)
        return out

    def act(self, x, rng, noise_scale=None, override=None, override_mask=None, who=None):
        """Pick actions for everyone and advance memory. Returns (actions, info).

        `override` [N, A] with `override_mask` [N]: these agents do this instead of what they
        picked (possession, sleep). The guess of the next senses is then made for the action
        that really happens. Guessing for the unused one made every possessed moment look
        like a huge surprise.
        `who` (bool [N]) = who is alive. The C version skips the rest (their rows are 0)."""
        if self.fast:
            return fastbrain.act(self, x, rng, noise_scale, override, override_mask, who)
        out = self.step(x, self.memory)
        std = np.exp(out["logstd"])
        if noise_scale is not None:
            std = std * noise_scale[:, None]
        a = out["mu"] + std * rng.standard_normal(out["mu"].shape).astype(self.dtype)
        if override_mask is not None:
            a = np.where(override_mask[:, None], override, a)
        # behaviour log-prob (under the noise actually used)
        logp = -0.5 * (((a - out["mu"]) / std) ** 2 + 2 * np.log(std) + LOG2PI)      # [N, A]
        P = self.views()
        pred = _mv(P["Wf"], np.concatenate([out["f"], a], axis=1)) + P["bf"]
        self.memory = out["memory"]
        return a.astype(self.dtype), {"logp": logp, "value": out["value"], "pred": pred, "mu": out["mu"]}

    def forward_window(self, X, Acts, m0, reset, params=None, sel=None):
        """X [T+1,N,D], Acts [T,N,A], m0 [N,M], reset [T+1,N] (memory wiped before step t)."""
        T = Acts.shape[0]
        caches = []
        m = m0
        for t in range(T + 1):
            if reset is not None:
                m = m * (1.0 - reset[t])[:, None]
            out = self.step(X[t], m, params, a=Acts[t] if t < T else None, keep=True, sel=sel)
            caches.append(out)
            m = out["memory"]
        return caches

    # ------------------------------------------------------------------ backward
    def backward(self, caches, dmu, dlogstd, dv, dpred, reset=None, params=None, sel=None):
        """Backprop through time. dmu [T,N,A], dlogstd [N,A], dv [T+1,N], dpred [T,N,D].
        Per-step deltas are collected first, then weight grads come from a few big batched
        matmuls (much faster than summing outer products step by step). Returns grads [N, P]."""
        P = self.views(params)
        _, h_mask, m_mask = self._masks(sel)
        p_full = self.params if params is None else params
        grads = np.zeros_like(p_full)
        G = self.views(grads)
        H, M = self.H, self.M
        T = len(caches) - 1
        N = p_full.shape[0]
        dm_carry = np.zeros((N, M), dtype=grads.dtype)
        DA1, DAZ, DAR, DAC = [], [], [], []
        WpT = P["Wp"]
        Wf_f = P["Wf"][:, :, : self.F]
        wv = P["wv"][:, 0, :]
        for t in range(T, -1, -1):
            cch = caches[t]
            df = dv[t][:, None] * wv
            if t < T:
                df = df + _mtv(WpT, dmu[t]) + _mtv(Wf_f, dpred[t])
            de = df[:, :H]
            dm_new = (df[:, H:] + dm_carry) * m_mask
            z, c, m, r = cch["z"], cch["c"], cch["m"], cch["r"]
            dz = dm_new * (c - m)
            dm = dm_new * (1.0 - z)
            dac = dm_new * z * (1.0 - c * c)
            dhc2 = _mtv(P["Wc"], dac)
            de = de + dhc2[:, :H]
            drm = dhc2[:, H:]
            dm = dm + drm * r
            dar = drm * m * r * (1.0 - r)
            daz = dz * z * (1.0 - z)
            dhcat = _mtv(P["Wz"], daz) + _mtv(P["Wr"], dar)
            de = de + dhcat[:, :H]
            dm = dm + dhcat[:, H:]
            da1 = de * h_mask * (1.0 - cch["e_raw"] ** 2)
            if reset is not None:
                dm = dm * (1.0 - reset[t])[:, None]
            dm_carry = dm
            DA1.append(da1); DAZ.append(daz); DAR.append(dar); DAC.append(dac)
        # lists are in reverse time order; flip to t = 0..T
        stack = lambda L: np.stack(L[::-1], axis=1)            # [N, T+1, k]
        cat = lambda key: np.stack([c[key] for c in caches], axis=1)
        mm = lambda dy, x: np.matmul(dy.transpose(0, 2, 1), x)  # [N,k,T]@[N,T,j] -> [N,k,j]
        DA1, DAZ, DAR, DAC = stack(DA1), stack(DAZ), stack(DAR), stack(DAC)
        F_all = cat("f")
        HCAT = cat("hcat")
        G["W1"][:] = mm(DA1, cat("xm")); G["b1"][:] = DA1.sum(1)
        G["Wz"][:] = mm(DAZ, HCAT); G["bz"][:] = DAZ.sum(1)
        G["Wr"][:] = mm(DAR, HCAT); G["br"][:] = DAR.sum(1)
        G["Wc"][:] = mm(DAC, cat("hc2")); G["bc"][:] = DAC.sum(1)
        DV = dv.T[:, :, None]                                   # [N, T+1, 1]
        G["wv"][:] = mm(DV, F_all); G["bv"][:] = DV.sum(1)
        DMU = dmu.transpose(1, 0, 2)                            # [N, T, A]
        G["Wp"][:] = mm(DMU, F_all[:, :T]); G["bp"][:] = DMU.sum(1)
        DP = dpred.transpose(1, 0, 2)
        G["Wf"][:] = mm(DP, np.stack([c["g"] for c in caches[:T]], axis=1)); G["bf"][:] = DP.sum(1)
        raw = P["logstd"]
        inside = (raw >= self.min_log_std) & (raw <= self.max_log_std)
        G["logstd"][:] = dlogstd * inside
        return grads

    # ------------------------------------------------------------------ learning
    def learn(self, X, Acts, R, m0, *, reset=None, active=None, behaviour_logp=None,
              gamma=0.97, lam=0.9, value_coef=0.5, forward_coef=1.0, entropy_coef=0.002,
              grad_clip=1.0, lr_scale=None, agents=None):
        """Actor-critic update on one window of experience for every agent at once.

        `behaviour_logp` given = replayed memories (sleep): the policy part is weighted
        by a clipped importance ratio so old memories can't push the brain too far.
        `agents` (bool [N]) limits who gets updated; only those rows are computed.
        Returns per-agent stats for the updated rows.
        """
        if self.fast:
            return fastbrain.learn(
                self, X, Acts, R, m0, reset=reset, active=active, behaviour_logp=behaviour_logp,
                gamma=gamma, lam=lam, value_coef=value_coef, forward_coef=forward_coef,
                entropy_coef=entropy_coef, grad_clip=grad_clip, lr_scale=lr_scale, agents=agents)
        dt = self.dtype
        T = Acts.shape[0]
        sel = np.arange(self.N) if agents is None else np.flatnonzero(agents)
        if sel.size == 0:
            return None
        X, Acts, R = X[:, sel], Acts[:, sel], R[:, sel]
        n = sel.size
        reset = np.zeros((T + 1, n), dtype=dt) if reset is None else reset[:, sel]
        active = np.ones((T, n), dtype=dt) if active is None else active[:, sel]
        if behaviour_logp is not None:
            behaviour_logp = behaviour_logp[:, sel]
        params = self.params[sel]
        in_mask = self.in_mask[sel]
        caches = self.forward_window(X, Acts, m0[sel], reset, params=params, sel=sel)
        V = np.stack([c["value"] for c in caches])              # [T+1, n]
        MU = np.stack([c["mu"] for c in caches[:T]])            # [T, n, A]
        logstd = caches[0]["logstd"]                            # [n, A]
        std = np.exp(logstd)
        diff = Acts - MU
        logp = -0.5 * ((diff / std) ** 2 + 2 * logstd + LOG2PI)      # [T, n, A]
        # advantages (GAE); a reset at t+1 means that life ended / a new one started
        adv = np.zeros((T, n), dtype=dt)
        last = np.zeros(n, dtype=dt)
        for t in range(T - 1, -1, -1):
            cont = 1.0 - reset[t + 1]
            delta = R[t] + gamma * cont * V[t + 1] - V[t]
            last = delta + gamma * lam * cont * last
            adv[t] = last
        ret = adv + V[:T]
        rho = np.ones((T, n, 1), dtype=dt)
        if behaviour_logp is not None:
            likelier = np.exp(np.clip(logp - behaviour_logp, -20, 20))
            learned = np.where(adv[..., None] > 0, likelier > 1.0 + ENOUGH, likelier < 1.0 - ENOUGH)
            rho = np.where(learned, 0.0, np.minimum(1.0, likelier))
        seen = (active > 0).sum(axis=0)
        now = np.where(active > 0, adv * adv, 0.0).sum(axis=0) / np.maximum(seen, 1)
        fine = np.isfinite(now)
        now = np.where(fine, now, 0.0)
        usual = self.stakes[sel]
        if behaviour_logp is None:
            faded = np.maximum(usual + STAKES_FADE * (now - usual), now)
            usual = np.where(fine & (seen > 0), faded, usual)
            self.stakes[sel] = usual
        a_norm = adv / np.sqrt(np.maximum(np.maximum(usual, now), QUIET ** 2))
        w = (rho * (a_norm * active)[..., None]).astype(dt)      # [T, n, A or 1]
        n_act = np.maximum(active.sum(axis=0), 1.0)              # [n]
        # Possession makes moves the brain would (almost) never pick itself. If one went well,
        # pull towards it at a limited speed. If it went badly there is nothing to unlearn:
        # pushing away from it anyway sent the brain's own wishes off to infinity.
        z = diff / std[None]
        odd = np.abs(z) > SURPRISING_MOVE
        w_mu = np.where(odd, np.maximum(w, 0.0), w)
        dmu = (-w_mu * np.clip(z, -SURPRISING_MOVE, SURPRISING_MOVE) / std[None]
               + REACH * (MU - np.clip(MU, -1.0, 1.0)) * active[..., None]) / n_act[None, :, None]
        dlogstd = (-(np.where(odd, 0.0, w) * (z ** 2 - 1.0)).sum(axis=0)
                   - entropy_coef * active.sum(axis=0)[:, None]) / n_act[:, None]
        dv = np.zeros((T + 1, n), dtype=dt)
        dv[:T] = value_coef * (V[:T] - ret) / T
        preds = np.stack([c["pred"] for c in caches[:T]])       # [T, n, D]
        valid = (1.0 - reset[1:])[..., None]
        d_eff = np.maximum((in_mask * self.surprise).sum(axis=1), 1.0)            # [n]
        err = (preds - X[1:] * in_mask[None]) * in_mask[None] * valid
        dpred = forward_coef * err * self.surprise / (d_eff[None, :, None] * T)
        grads = self.backward(caches, dmu.astype(dt), dlogstd.astype(dt), dv, dpred.astype(dt), reset,
                              params=params, sel=sel)
        grads *= self.learnable[None, :]
        np.nan_to_num(grads, copy=False, nan=0.0, posinf=0.0, neginf=0.0)
        norm = np.sqrt(np.einsum("np,np->n", grads, grads, dtype=np.float64))
        grads *= np.minimum(1.0, grad_clip / (norm + 1e-8)).astype(dt)[:, None]
        lr = self.lr[sel] * (1.0 if lr_scale is None else lr_scale[sel])
        self._adam(sel, grads, lr)
        return {
            "agents": sel,
            "value_loss": (0.5 * (V[:T] - ret) ** 2).mean(axis=0),
            "forward_loss": 0.5 * (err**2 * self.surprise).sum(axis=2).mean(axis=0) / d_eff,
            "mean_adv": adv.mean(axis=0),
            "grad_norm": norm,
        }

    def _adam(self, sel, grads, lr, b1=0.9, b2=0.999, eps=1e-8):
        self.adam_t[sel] += 1
        t = self.adam_t[sel]
        m = b1 * self.adam_m[sel] + (1 - b1) * grads
        v = b2 * self.adam_v[sel] + (1 - b2) * (grads * grads)
        self.adam_m[sel] = m
        self.adam_v[sel] = v
        c1 = (lr / (1 - b1**t)).astype(self.dtype)[:, None]
        c2 = (1.0 / (1 - b2**t)).astype(self.dtype)[:, None]
        step = c1 * m / (np.sqrt(v * c2) + eps)
        step *= self.learnable[None, :]
        step[:, : self.see_end] *= self.seeing_rate
        self.params[sel] -= step

    # ------------------------------------------------------------------ sleep tidy-up
    def tidy(self, agents: np.ndarray, decay: float):
        """Part of sleep: repair broken (NaN/huge) wiring from the birth copy and gently
        shrink learned weights so noise doesn't pile up. The agent's own process."""
        idx = np.flatnonzero(agents)
        if idx.size == 0:
            return 0
        if self.fast:
            return fastbrain.tidy(self, idx, decay)
        p = self.params[idx]
        bad = ~np.isfinite(p) | (np.abs(p) > 50.0)
        n_bad = int(bad.sum())
        if n_bad:
            p[bad] = self.birth[idx][bad]
        p -= decay * p * self.learnable[None, :]
        self.params[idx] = p
        return n_bad
