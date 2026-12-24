"""The plug between the world and the brains.

The world (Godot) fills a SensorFrame every brain tick and reads back an ActionFrame.
Everything is a flat float32 array per agent slot so it can be shipped over a socket
or shared memory later without conversion. Agents get raw signals, never labels.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

# ---- vision: lidar-like rays, each covering one slice of the view --------------------------------------------------------
MAX_RAYS = 24
RAY_FEATURES = (
    "hit",        # 1 if the ray hit something within eyesight range
    "distance",   # 0 = touching, 1 = at max range (or nothing)
    "r", "g", "b",
    "size",       # rough size of what was hit, 0..1
    "kin",        # inborn kin sense: 1 if it is one of my own kind
    "mark_a", "mark_b", "mark_c",  # face/markings signature of an individual (0 if not a person)
    "height",     # -1 = far below the gaze, 0 = level with it, 1 = far above
)
RAY_DIM = len(RAY_FEATURES)

# ---- hearing: loudest few sounds ----------------------------------------------------
SOUND_SLOTS = 4
SOUND_FEATURES = ("dir_sin", "dir_cos", "volume", "pitch", "length")
SOUND_DIM = len(SOUND_FEATURES)

# ---- touch: per body part -----------------------------------------------------------
BODY_PARTS = ("head", "torso", "left_hand", "right_hand", "feet")
TOUCH_FEATURES = ("contact", "pressure", "temperature", "pain")
TOUCH_DIM = len(TOUCH_FEATURES)

# ---- interoception: filled by the AI core itself (drives/body), not the world --------
INTERO_FEATURES = (
    "hunger", "thirst", "sleepiness", "cold", "heat", "pain", "health",
    "light", "holding", "lying_down", "pregnant", "baby_cling",
)
INTERO_DIM = len(INTERO_FEATURES)

VISION_SLICE = slice(0, MAX_RAYS * RAY_DIM)
HEARING_SLICE = slice(VISION_SLICE.stop, VISION_SLICE.stop + SOUND_SLOTS * SOUND_DIM)
TOUCH_SLICE = slice(HEARING_SLICE.stop, HEARING_SLICE.stop + len(BODY_PARTS) * TOUCH_DIM)
INTERO_SLICE = slice(TOUCH_SLICE.stop, TOUCH_SLICE.stop + INTERO_DIM)
SENSOR_DIM = INTERO_SLICE.stop


def intero_index(name: str) -> int:
    return INTERO_SLICE.start + INTERO_FEATURES.index(name)


def ray_index(ray: int, feature: str) -> int:
    return ray * RAY_DIM + RAY_FEATURES.index(feature)


def sound_index(slot: int, feature: str) -> int:
    return HEARING_SLICE.start + slot * SOUND_DIM + SOUND_FEATURES.index(feature)


def touch_index(part: str, feature: str) -> int:
    return TOUCH_SLICE.start + BODY_PARTS.index(part) * TOUCH_DIM + TOUCH_FEATURES.index(feature)


# ---- actions: generic body controls, all in [-1, 1] ---------------------------------
# Triggers (jump, grab, eat...) fire when the value is above 0.5. No "make spear" button.
ACTIONS = (
    "move",        # forward / back
    "strafe",
    "turn",
    "look",        # up / down
    "jump",
    "swim",
    "grab",
    "drop",
    "push",
    "throw",
    "eat",         # also drinks when the mouth is at fresh water
    "hit",
    "voice_volume",  # > 0 means make a sound
    "voice_pitch",
    "voice_length",
    "gesture_a",
    "gesture_b",
    "attach",      # combine / tie the held object onto another
    "sleep",       # lie down; falls asleep only if tired enough
    "mate",
    # Fine body control, used by the Godot body (body/brain_link.gd).
    "run",
    "crouch",      # kneel, to reach the ground
    "press",       # press the held thing down
    "hand_side",   # which hand grab/drop/throw/push/hit/eat uses: < 0 left, >= 0 right
    "left_x", "left_y", "left_z",     # where each hand goes, relative to its rest pose:
    "right_x", "right_y", "right_z",  # x right, y up, z back (so -z reaches forward)
)
ACTION_DIM = len(ACTIONS)
TRIGGER_THRESHOLD = 0.5


def action_index(name: str) -> int:
    return ACTIONS.index(name)


@dataclass
class SensorFrame:
    """What the world hands over each tick. `values` is [capacity, SENSOR_DIM];
    the interoception block is overwritten by the AI core."""

    values: np.ndarray

    @classmethod
    def empty(cls, capacity: int) -> "SensorFrame":
        return cls(np.zeros((capacity, SENSOR_DIM), dtype=np.float32))


@dataclass
class ActionFrame:
    """What the brains hand back. `values` is [capacity, ACTION_DIM], clipped to [-1, 1].
    `asleep` agents have all-zero actions; `startled` agents had a reflex override."""

    values: np.ndarray
    asleep: np.ndarray
    startled: np.ndarray

    def triggered(self, name: str) -> np.ndarray:
        return self.values[:, action_index(name)] > TRIGGER_THRESHOLD


@dataclass
class WorldEvents:
    """Things that happened to agents since the last tick (all optional).

    Arrays are length `capacity`; pair lists are int arrays of shape [k, 2] (+ value columns).
    """

    ate_kcal: np.ndarray | None = None       # 0..1 of a full stomach
    ate_protein: np.ndarray | None = None
    ate_fat: np.ndarray | None = None
    ate_vitamins: np.ndarray | None = None
    ate_poison: np.ndarray | None = None
    ate_cooked: np.ndarray | None = None      # 0/1, small guts digest cooked food well
    drank: np.ndarray | None = None           # fresh water, 0..1 of full
    damage: np.ndarray | None = None          # [capacity, n_organs] health lost this tick
    ambient_temp: np.ndarray | None = None    # deg C felt by the body (after wind, wet, fire)
    light: np.ndarray | None = None           # 0 dark .. 1 bright
    effort: np.ndarray | None = None          # 0 idle .. 1 sprinting/swimming hard
    holding: np.ndarray | None = None         # 0/1
    # pairs: (i, j, closeness 0..1) for agents near each other
    neighbors: np.ndarray | None = None
    # pairs: (killer, victim)
    kills: np.ndarray | None = None
    # pairs: (copier, model, success 0..1): copier imitated model
    imitations: np.ndarray | None = None
    # pairs: (mother, baby, amount) milk feeding
    nursing: np.ndarray | None = None
    # pairs: (agent, skill_index, amount) practice
    practice: np.ndarray | None = None
