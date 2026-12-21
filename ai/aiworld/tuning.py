"""Loads the one tuning file into a dot-accessible tree."""
from __future__ import annotations

import copy
import tomllib
from pathlib import Path

DEFAULT_PATH = Path(__file__).resolve().parent.parent / "tuning.toml"


class Tuning(dict):
    """A dict you can also read with dots: tuning.brain.window."""

    def __getattr__(self, key):
        try:
            value = self[key]
        except KeyError as exc:
            raise AttributeError(key) from exc
        return Tuning(value) if isinstance(value, dict) and not isinstance(value, Tuning) else value

    def __setattr__(self, key, value):
        self[key] = value

    def override(self, **sections) -> "Tuning":
        """Copy with some values replaced: t.override(brain={"window": 8})."""
        out = Tuning(copy.deepcopy(dict(self)))
        for section, values in sections.items():
            node = out.setdefault(section, {})
            for k, v in values.items():
                if isinstance(v, dict):
                    node.setdefault(k, {}).update(v)
                else:
                    node[k] = v
        return _wrap(out)


def _wrap(d):
    if isinstance(d, dict):
        return Tuning({k: _wrap(v) for k, v in d.items()})
    return d


def load(path: str | Path | None = None) -> Tuning:
    with open(path or DEFAULT_PATH, "rb") as f:
        return _wrap(tomllib.load(f))
