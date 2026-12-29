"""The eye nerve: squeezes the lidar dots into a few hundred numbers before the brain sees them.

Real eyes do this too: far fewer wires leave an eye than there are light cells in it. Here it
keeps brains fast, because every number a brain gets needs its own wires, and learning has to
update all of them. Every dot still counts, the nerve only passes on a summary.

The view is cut into small patches of neighbouring dots, one set for the wide view and one for
the focus. A dot that is borrowed for the focus counts in a focus patch, else in a wide one.
Each patch tells: how near and what colour on average, and the one dot that stands out most from
the rest of its patch: where in the patch it is, and how it differs from the patch. Without
that last part a red berry in a green bush would be averaged away.

Like a real eye it passes on differences, not brightness: a patch where nothing stands out says
0, and a difference is made louder. That matters a lot. In a test where newborn brains had to
learn which side a berry was on, they learned nothing in 2 hours from the raw dots, nor from
the plain numbers of the odd dot, and got to about 90% (75% among bushes) with differences.

The nerve is fixed: the same for everyone, not learned, no names for things. It sits between the
senses the world sends (SENSOR_DIM long) and the brain (NERVE.dim long), so the world doesn't
know about it. The C version in fastbrain.c does the same (tests/test_eyenerve.py).
"""
from __future__ import annotations

import numpy as np

from . import fastbrain
from . import tuning as _tuning
from .interface import DOT_DIM, DOTS, DOTS_SLICE, SENSOR_DIM, dot_places, gaze_index, surprise_weight

PATCH_FEATURES = ("near", "r", "g", "b",      # the patch on average: 0 = nothing within sight .. 1 = touching;
                                              # colours minus GREY (0 if there is nothing)
                  "odd_side", "odd_up",       # where its odd one out is, about -1..1
                  "odd_distance", "odd_r", "odd_g", "odd_b")   # and how it differs from the patch, times LOUDER
PATCH_DIM = len(PATCH_FEATURES)
DISTANCE_COUNTS = 0.25      # for "stands out": colour matters most, distance a bit
GREY = 0.35
LOUDER = 4.0
QUIET, CLEAR = 0.2, 0.4     # a difference below QUIET is just texture, above CLEAR it counts fully
MOST_BORROWED = 0.8         # as most_borrowed in tuning.cfg [senses]


def patch_centres(n: int) -> np.ndarray:
    """n spots spread over a circle of radius 1, packed like the dots: denser in the middle."""
    k = np.arange(n)
    r, turn = ((k + 0.5) / max(1, n)) ** 0.55, k * np.pi * (3.0 - np.sqrt(5.0))
    return np.stack([r * np.cos(turn), r * np.sin(turn)], axis=1).astype(np.float32)


class EyeNerve:
    def __init__(self, wide: int, focus: int):
        """`wide` / `focus` = how many patches. Both 0 = no nerve, every dot goes straight in."""
        self.on = wide > 0 and focus > 0
        self.wide = wide
        self.patches = wide + focus if self.on else 0
        self.dots_dim = self.patches * PATCH_DIM if self.on else DOTS * DOT_DIM
        self.dots = slice(DOTS_SLICE.start, DOTS_SLICE.start + self.dots_dim)   # in brain inputs
        self.shift = self.dots_dim - DOTS * DOT_DIM
        self.dim = SENSOR_DIM + self.shift
        wide_at, focus_at, self.turn = dot_places()
        if self.on:
            self.home = np.zeros((DOTS, 2), np.int32)          # patch of each dot: when wide, when borrowed
            self.place = np.zeros((DOTS, 2, 2), np.float32)    # where in that patch, about -1..1
            for k, (at, n, first) in enumerate(((wide_at, wide, 0), (focus_at, focus, wide))):
                c = patch_centres(n)
                near = np.linalg.norm(at[:, None] - c[None], axis=2).argmin(axis=1)
                self.home[:, k] = first + near
                self.place[:, k] = (at - c[near]) * np.sqrt(n) / 2.0

    # ------------------------------------------------------------------ names of inputs
    def index(self, sensor_index: int) -> int:
        """Where a sense that isn't a dot (say intero_index("hunger")) sits in the brain's inputs."""
        assert not DOTS_SLICE.start <= sensor_index < DOTS_SLICE.stop, "dots have no input of their own"
        return sensor_index if sensor_index < DOTS_SLICE.start else sensor_index + self.shift

    def part(self, s: slice) -> slice:
        """The same for a whole block of senses."""
        return slice(self.index(s.start), self.index(s.stop - 1) + 1)

    def patch_index(self, patch: int, feature: str) -> int:
        return self.dots.start + patch * PATCH_DIM + PATCH_FEATURES.index(feature)

    def around(self, per_sense: np.ndarray, dots: float) -> np.ndarray:
        """Turn [..., SENSOR_DIM] settings into [..., dim] ones, with `dots` for everything from the dots."""
        middle = np.full(per_sense.shape[:-1] + (self.dots_dim,), dots, per_sense.dtype)
        return np.concatenate([per_sense[..., :DOTS_SLICE.start], middle, per_sense[..., DOTS_SLICE.stop:]], axis=-1)

    def surprise_weight(self) -> np.ndarray:
        """As interface.surprise_weight: everything from the dots together weighs as much as before."""
        w = surprise_weight()
        w = self.around(w, float(w[DOTS_SLICE].sum()) / self.dots_dim)
        if self.on:      # louder for the brain, but not more surprising
            w[self.dots].reshape(-1, PATCH_DIM)[:, 6:] /= LOUDER ** 2
        return w

    # ------------------------------------------------------------------ squeezing
    def squeeze(self, x: np.ndarray, who: np.ndarray | None = None, fast: bool | None = None) -> np.ndarray:
        """What everyone's brain gets to see: senses [N, SENSOR_DIM] -> [N, dim]."""
        if not self.on:
            return x
        out = np.zeros((x.shape[0], self.dim), np.float32)
        out[:, :DOTS_SLICE.start] = x[:, :DOTS_SLICE.start]
        out[:, self.dots.stop:] = x[:, DOTS_SLICE.stop:]
        who = np.arange(x.shape[0]) if who is None else np.flatnonzero(who)
        share = x[:, gaze_index("borrowed")] * MOST_BORROWED
        if fast is not False and fastbrain.available():
            fastbrain.squeeze(self, x, share, who, out)
        else:
            for n in who:
                out[n, self.dots] = self._patches(x[n, DOTS_SLICE].reshape(DOTS, DOT_DIM), share[n]).ravel()
        return out

    def _patches(self, dots: np.ndarray, share: float) -> np.ndarray:
        lent = (self.turn < share).astype(int)
        i = np.arange(DOTS)
        home, place = self.home[i, lent], self.place[i, lent]
        out = np.zeros((self.patches, PATCH_DIM), np.float32)
        for p in range(self.patches):
            mine = np.flatnonzero(home == p)
            if mine.size == 0:
                continue
            d = dots[mine]
            seen = d[:, 0] < 1.0
            if seen.any():
                mean = d.mean(axis=0)
                out[p, 0], out[p, 1:4] = 1.0 - mean[0], mean[1:] - GREY
                odd = ((d - mean) ** 2 * np.array([DISTANCE_COUNTS, 1, 1, 1], np.float32)).sum(axis=1)
                k = int(np.where(seen, odd, -1.0).argmax())
                clear = np.clip((np.sqrt(odd[k]) - QUIET) / (CLEAR - QUIET), 0.0, 1.0)
                out[p, 4:6], out[p, 6:] = clear * place[mine[k]], clear * LOUDER * (d[k] - mean)
        return out


def from_tuning(t=None) -> EyeNerve:
    s = (t or _tuning.load()).senses
    return EyeNerve(int(s.nerve_wide), int(s.nerve_focus))
