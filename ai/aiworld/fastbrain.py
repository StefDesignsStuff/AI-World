"""Builds and calls fastbrain.c, the quick version of brain.py.

The first run compiles it for this exact CPU (a few seconds, needs gcc) and keeps
the result in aiworld/_build. No compiler: brains fall back to numpy, just slower.

    AIWORLD_THREADS=8   how many CPU cores the brains use (default: all real cores)
    AIWORLD_FAST=0      force the numpy version
"""
from __future__ import annotations

import ctypes as C
import hashlib
import os
import platform
import shutil
import subprocess
import tempfile
import threading
import warnings
from pathlib import Path

import numpy as np

SOURCE = Path(__file__).with_name("fastbrain.c")
BUILD_DIR = Path(__file__).with_name("_build")
FLAGS = ["-O3", "-march=native", "-fopenmp", "-fPIC", "-shared", "-std=gnu11", "-fno-math-errno",
         "-fno-trapping-math", "-ffp-contract=fast", "-fassociative-math", "-fno-signed-zeros"]
if platform.machine() in ("x86_64", "AMD64"):
    FLAGS.append("-mprefer-vector-width=512")   # no effect on CPUs without 512-bit maths
T_MAX = 128   # longest learning window the C code takes

_lib = None
_reason = ""
_tried = False
_learning = threading.Lock()   # the C side has one shared scratch space


class _Brain(C.Structure):
    _fields_ = ([(n, C.c_int64) for n in ("N", "D", "H", "M", "A", "P")]
                + [("min_log_std", C.c_float), ("max_log_std", C.c_float)]
                + [(n, C.c_void_p) for n in ("params", "adam_m", "adam_v", "birth", "adam_t",
                                             "in_mask", "h_mask", "m_mask", "surprise", "stakes")])


class _Exp(C.Structure):
    _fields_ = ([(n, C.c_void_p) for n in ("X", "Acts", "R", "reset", "active", "logp", "m0")]
                + [(n, C.c_int64) for n in ("X_t", "X_n", "A_t", "A_n", "s_t", "r_n", "reset_n",
                                            "m0_n", "half", "use_logp")])


class _Hyper(C.Structure):
    _fields_ = [(n, C.c_float) for n in ("gamma", "lam", "value_coef", "forward_coef",
                                         "entropy_coef", "grad_clip", "surprising_move",
                                         "quiet", "stakes_fade", "reach", "seeing_rate", "enough")]


# ---------------------------------------------------------------------- building
def _cpu() -> str:
    """What the build is tied to: -march=native code may crash on another CPU."""
    try:
        text = Path("/proc/cpuinfo").read_text()
        keep = [line for line in text.splitlines() if line.startswith(("model name", "flags"))][:2]
        return "\n".join(keep)
    except OSError:
        return platform.processor()


def _build() -> Path:
    compiler = next((c for c in (os.environ.get("CC"), "gcc", "cc") if c and shutil.which(c)), None)
    if compiler is None:
        raise RuntimeError("no C compiler found (on Kubuntu: sudo apt install gcc)")
    key = hashlib.sha256("\n".join([SOURCE.read_text(), " ".join(FLAGS), compiler, _cpu(),
                                    platform.machine()]).encode()).hexdigest()[:16]
    out = BUILD_DIR / f"fastbrain-{key}.so"
    if out.exists():
        return out
    BUILD_DIR.mkdir(exist_ok=True)
    for old in BUILD_DIR.glob("fastbrain-*.so"):
        old.unlink(missing_ok=True)
    fd, tmp = tempfile.mkstemp(suffix=".tmp", dir=BUILD_DIR)   # so two runs can't clash
    os.close(fd)
    try:
        done = subprocess.run([compiler, *FLAGS, str(SOURCE), "-o", tmp, "-lm"], capture_output=True, text=True)
        if done.returncode:
            raise RuntimeError(f"{compiler} failed:\n{done.stderr[-2000:]}")
        os.replace(tmp, out)
    finally:
        Path(tmp).unlink(missing_ok=True)
    return out


def _load():
    global _lib, _reason, _tried
    if _tried:
        return _lib
    _tried = True
    if os.environ.get("AIWORLD_FAST") == "0":
        _reason = "switched off by AIWORLD_FAST=0"
        return None
    try:
        lib = C.CDLL(str(_build()))
    except (OSError, RuntimeError) as exc:
        _reason = str(exc)
        warnings.warn(f"Brains run in slow mode: {_reason}", RuntimeWarning, stacklevel=3)
        return None
    p, i = C.c_void_p, C.c_int64
    lib.fb_act.argtypes = [p, i, p, p, p, p, p, p, p, p, p, p, p, p, C.c_int]
    lib.fb_act.restype = None
    lib.fb_learn.argtypes = [p, i, p, p, p, i, p, p, p, C.c_int]
    lib.fb_learn.restype = C.c_int
    lib.fb_tidy.argtypes = [p, i, p, C.c_float, C.c_int]
    lib.fb_tidy.restype = i
    lib.fb_squeeze.argtypes = [i, p, i, i, p, p, p, p, i, p, p, i, *[C.c_float] * 5, C.c_int]
    lib.fb_squeeze.restype = None
    _lib = lib
    return lib


def available() -> bool:
    return _load() is not None


def why_not() -> str:
    return _reason


def _default_threads() -> int:
    if os.environ.get("AIWORLD_THREADS"):
        return max(1, int(os.environ["AIWORLD_THREADS"]))
    allowed = os.sched_getaffinity(0) if hasattr(os, "sched_getaffinity") else range(os.cpu_count() or 1)
    cores = set()     # two threads on one core only get in each other's way here
    for cpu in allowed:
        try:
            cores.add(Path(f"/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list").read_text())
        except OSError:
            cores.add(cpu)
    return max(1, len(cores))


threads = _default_threads()


# ---------------------------------------------------------------------- calling
def _f32(a) -> np.ndarray:
    return np.ascontiguousarray(a, dtype=np.float32)


def _brain(b) -> _Brain:
    # The arrays may be swapped for new ones (loading a save), so look them up every call.
    for name in ("params", "adam_m", "adam_v", "birth"):
        a = getattr(b, name)
        if a.dtype != np.float32 or a.shape != (b.N, b.P) or not a.flags.c_contiguous:
            setattr(b, name, _f32(a).reshape(b.N, b.P))
    for name in ("in_mask", "h_mask", "m_mask", "surprise", "stakes"):
        setattr(b, name, _f32(getattr(b, name)))
    b.adam_t = np.ascontiguousarray(b.adam_t, dtype=np.int64)
    return _Brain(b.N, b.D, b.H, b.M, b.A, b.P, b.min_log_std, b.max_log_std,
                  *(getattr(b, n).ctypes.data for n in ("params", "adam_m", "adam_v", "birth", "adam_t",
                                                        "in_mask", "h_mask", "m_mask", "surprise", "stakes")))


def act(b, x, rng, noise_scale=None, override=None, override_mask=None, who=None):
    N, A = b.N, b.A
    who = np.arange(N) if who is None else np.flatnonzero(who)
    x = _f32(x)
    assert x.shape == (N, b.D)
    noise = rng.standard_normal((N, A)).astype(np.float32)   # same dice as the numpy version
    scale = np.ones(N, np.float32) if noise_scale is None else _f32(noise_scale)
    forced = np.zeros(N, np.float32) if override_mask is None else _f32(override_mask)
    instead = noise if override is None else _f32(override)     # only read where forced
    assert instead.shape == (N, A) and forced.shape == (N,)
    memory = np.zeros((N, b.M), np.float32)
    memory[who] = b.memory[who]
    a, mu = np.zeros((N, A), np.float32), np.zeros((N, A), np.float32)
    logp, value = np.zeros((N, A), np.float32), np.zeros(N, np.float32)
    pred = np.zeros((N, b.D), np.float32)
    B = _brain(b)
    _lib.fb_act(C.byref(B), who.size, who.ctypes.data, x.ctypes.data, noise.ctypes.data, scale.ctypes.data,
                instead.ctypes.data, forced.ctypes.data, memory.ctypes.data, a.ctypes.data, mu.ctypes.data, logp.ctypes.data, value.ctypes.data,
                pred.ctypes.data, threads)
    b.memory = memory
    return a, {"logp": logp, "value": value, "pred": pred, "mu": mu}


def _run_learn(b, who, row, exp, T, hyper, lr_scale):
    lr = _f32(b.lr[who] * (1.0 if lr_scale is None else np.asarray(lr_scale)[who]))
    stats = np.zeros((who.size, 4), np.float32)
    from .brain import ENOUGH, QUIET, REACH, STAKES_FADE, SURPRISING_MOVE
    B, H = _brain(b), _Hyper(*hyper, SURPRISING_MOVE, QUIET, STAKES_FADE, REACH, b.seeing_rate, ENOUGH)
    row = np.ascontiguousarray(row, dtype=np.int64)
    with _learning:
        err = _lib.fb_learn(C.byref(B), who.size, who.ctypes.data, row.ctypes.data, C.byref(exp), T, C.byref(H),
                            lr.ctypes.data, stats.ctypes.data, threads)
    if err:
        raise MemoryError("fast brains ran out of memory" if err == 1 else f"learning window over {T_MAX} ticks")
    return {"agents": who, "value_loss": stats[:, 0], "forward_loss": stats[:, 1],
            "mean_adv": stats[:, 2], "grad_norm": stats[:, 3]}


def learn(b, X, Acts, R, m0, *, reset, active, behaviour_logp, gamma, lam, value_coef, forward_coef,
          entropy_coef, grad_clip, lr_scale, agents):
    """Learn from one shared window: X [T+1, N, D], Acts [T, N, A], the rest [T, N]."""
    T, N = Acts.shape[:2]
    who = np.arange(N) if agents is None else np.flatnonzero(agents)
    if who.size == 0:
        return None
    X, Acts, R, m0 = _f32(X), _f32(Acts), _f32(R), _f32(m0)
    reset = np.zeros((T + 1, N), np.float32) if reset is None else _f32(reset)
    active = np.ones((T, N), np.float32) if active is None else _f32(active)
    logp = Acts if behaviour_logp is None else _f32(behaviour_logp)   # `Acts` = placeholder
    assert X.shape == (T + 1, N, b.D) and Acts.shape == (T, N, b.A) and m0.shape == (N, b.M)
    assert R.shape == active.shape == (T, N) and logp.shape == Acts.shape and reset.shape == (T + 1, N)
    exp = _Exp(X.ctypes.data, Acts.ctypes.data, R.ctypes.data, reset.ctypes.data, active.ctypes.data,
               logp.ctypes.data, m0.ctypes.data, N * b.D, b.D, N * b.A, b.A, N, 1, 1, b.M,
               0, behaviour_logp is not None)
    return _run_learn(b, who, who, exp, T, (gamma, lam, value_coef, forward_coef, entropy_coef, grad_clip), lr_scale)


def learn_replay(b, buf, who, idx, *, gamma, lam, value_coef, forward_coef, entropy_coef, grad_clip, lr_scale=None):
    """Sleep: agent who[q] relives its stored window idx[q], read straight from the ReplayBuffer."""
    if who.size == 0:
        return None
    T, K = buf.T, buf.K
    exp = _Exp(*(getattr(buf, n).ctypes.data for n in ("X", "A", "R", "reset", "active", "logp", "m0")),
               b.D, (T + 1) * b.D, b.A, T * b.A, 1, T, T + 1, b.M, 1, 1)
    return _run_learn(b, who, who * K + idx, exp, T,
                      (gamma, lam, value_coef, forward_coef, entropy_coef, grad_clip), lr_scale)


def tidy(b, idx, decay) -> int:
    B = _brain(b)
    return int(_lib.fb_tidy(C.byref(B), idx.size, idx.ctypes.data, decay, threads))


def squeeze(nerve, x, share, who, out):
    """The eye nerve (eyenerve.py): fills the patches of `out` for the agents in `who`."""
    from .eyenerve import CLEAR, DISTANCE_COUNTS, GREY, LOUDER, QUIET
    x, share = _f32(x), _f32(share)
    skip = nerve.dots.start * 4     # the dots start here in x and the patches in out (bytes)
    _lib.fb_squeeze(who.size, who.ctypes.data, nerve.home.shape[0], nerve.patches, nerve.home.ctypes.data,
                    nerve.place.ctypes.data, nerve.turn.ctypes.data, x.ctypes.data + skip, x.shape[1],
                    share.ctypes.data, out.ctypes.data + skip, out.shape[1],
                    DISTANCE_COUNTS, GREY, LOUDER, QUIET, CLEAR, threads)
