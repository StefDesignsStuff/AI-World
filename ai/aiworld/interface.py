"""The plug between the world and the brains.

The world (Godot) fills a SensorFrame every brain tick and reads back an ActionFrame.
Everything is a flat float32 array per agent slot so it can be shipped over a socket
or shared memory later without conversion. Agents get raw signals, never labels.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from . import tuning as _tuning

# ---- vision 1: the corner of the eye. Each entry covers one slice of the whole view and
# reports the thing that stands out most in it: a hint where to aim the dots. ----------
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

# ---- vision 2: lidar dots. Many tiny dots cover the whole view. To focus, the agent borrows
# some of them from all over the view and packs them where it aims; the rest stay put
# (actions aim_side, aim_up, borrow, focus_size). Each dot has fixed places and a fixed turn
# to be borrowed. How many dots is one number in tuning.toml; changing it changes the size
# of the brains, so old brains won't fit. ---------------------------------------------
DOTS = int(_tuning.load().senses.dots)
DOT_FEATURES = ("distance", "r", "g", "b")     # distance 1 = nothing within sight
DOT_DIM = len(DOT_FEATURES)
GAZE_FEATURES = ("aim_side", "aim_up", "borrowed", "focus_size")   # what the eyes do now
GAZE_DIM = len(GAZE_FEATURES)


def dot_places(n: int = DOTS) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Per dot: its place in the wide view and in the focus ([n, 2], right and up, within a
    circle of radius 1), and its turn: it is borrowed when turn < the borrowed share.
    Same formula as native/lidar_core.c and body/lidar_eyes.gd."""
    i = np.arange(n)

    def shaken(step, shake):   # evenly spread, then shaken a little (always the same way)
        return (0.5 + i * step + 0.08 * (np.sin((i + 1) * shake) * 43758.5453 % 1.0)) % 1.0

    def disc(r, turn):
        r, turn = shaken(*r) ** 0.55, shaken(*turn) * 2 * np.pi
        return np.stack([r * np.cos(turn), r * np.sin(turn)], axis=1).astype(np.float32)

    return (disc((0.7548776662466927, 39.425), (0.5698402909980532, 93.989)),
            disc((0.8191725133961645, 12.9898), (0.6710436067037893, 78.233)),
            ((0.5 + i * 0.5497004779019703) % 1.0).astype(np.float32))


# ---- hearing: loudest few sounds ----------------------------------------------------
SOUND_SLOTS = 4
SOUND_FEATURES = ("dir_sin", "dir_cos", "volume", "pitch", "length")
SOUND_DIM = len(SOUND_FEATURES)

# ---- touch: per body part -----------------------------------------------------------
BODY_PARTS = ("head", "torso", "left_hand", "right_hand", "feet")
TOUCH_FEATURES = ("contact", "pressure", "temperature", "pain")
TOUCH_DIM = len(TOUCH_FEATURES)

# ---- room kept for senses that come later. The size of a brain is fixed at birth, so adding
# inputs afterwards would mean converting every old brain. Until a sense works, its name
# stays in NOT_YET and brains don't look at it. ---------------------------------------
SMELL_FEATURES = tuple(f"scent_{k}" for k in "abcdefgh")   # strength of 8 kinds of scent, 0..1 (body/smell.gd)
AIR_FEATURES = ("wind_sin", "wind_cos", "wind_strength", "rain", "wetness")   # wind: where it comes from, relative to the head
INJURY_PARTS = ("head", "torso", "left_arm", "right_arm", "left_leg", "right_leg")   # 0 fine .. 1 useless
MOOD_FEATURES = ("mood_dir_sin", "mood_dir_cos", "mood_good", "mood_excited")   # of the closest other agent
# Feeling your own body: how far the head is tilted (-1 looking down .. 1 up), kneeling, and
# what the last bite tasted like. Without head_tilt a newborn can't know it is staring at the sky.
OWN_FEATURES = ("head_tilt", "kneeling", "taste_good", "taste_bad")
SPARE = 4

# ---- interoception: filled by the AI core itself (drives/body), not the world --------
INTERO_FEATURES = (
    "hunger", "thirst", "sleepiness", "cold", "heat", "pain", "health",
    "light", "holding", "lying_down", "pregnant", "baby_cling",
    "ill", "fever",
)
INTERO_DIM = len(INTERO_FEATURES)

VISION_SLICE = slice(0, MAX_RAYS * RAY_DIM)
DOTS_SLICE = slice(VISION_SLICE.stop, VISION_SLICE.stop + DOTS * DOT_DIM)
GAZE_SLICE = slice(DOTS_SLICE.stop, DOTS_SLICE.stop + GAZE_DIM)
HEARING_SLICE = slice(GAZE_SLICE.stop, GAZE_SLICE.stop + SOUND_SLOTS * SOUND_DIM)
TOUCH_SLICE = slice(HEARING_SLICE.stop, HEARING_SLICE.stop + len(BODY_PARTS) * TOUCH_DIM)
SMELL_SLICE = slice(TOUCH_SLICE.stop, TOUCH_SLICE.stop + len(SMELL_FEATURES))
AIR_SLICE = slice(SMELL_SLICE.stop, SMELL_SLICE.stop + len(AIR_FEATURES))
INJURY_SLICE = slice(AIR_SLICE.stop, AIR_SLICE.stop + len(INJURY_PARTS))
MOOD_SLICE = slice(INJURY_SLICE.stop, INJURY_SLICE.stop + len(MOOD_FEATURES))
OWN_SLICE = slice(MOOD_SLICE.stop, MOOD_SLICE.stop + len(OWN_FEATURES))
SPARE_SLICE = slice(OWN_SLICE.stop, OWN_SLICE.stop + SPARE)
INTERO_SLICE = slice(SPARE_SLICE.stop, SPARE_SLICE.stop + INTERO_DIM)
SENSOR_DIM = INTERO_SLICE.stop
WORLD_DIM = INJURY_SLICE.stop    # what the world sends today: vision, gaze, hearing, touch, smell, air, injuries
                                 # (and OWN_SLICE, apart, because mood sits in between)

NOT_YET = (MOOD_SLICE, SPARE_SLICE,
           slice(INTERO_SLICE.start + INTERO_FEATURES.index("ill"), INTERO_SLICE.stop))


def input_mask(rays: int) -> np.ndarray:
    """Which inputs a newborn with this many slices is wired to."""
    m = np.ones(SENSOR_DIM, np.float32)
    m[VISION_SLICE.start + rays * RAY_DIM: VISION_SLICE.stop] = 0.0
    for part in NOT_YET:
        m[part] = 0.0
    return m


def surprise_weight() -> np.ndarray:
    """How much a wrong guess of each input counts as a surprise. All dots together weigh as
    much as one row of slices. Otherwise wiggling the eyes would be the best toy there is and
    real discoveries would drown in it."""
    w = np.ones(SENSOR_DIM, np.float32)
    w[DOTS_SLICE] = MAX_RAYS * RAY_DIM / max(1, DOTS * DOT_DIM)
    return w


def intero_index(name: str) -> int:
    return INTERO_SLICE.start + INTERO_FEATURES.index(name)


def ray_index(ray: int, feature: str) -> int:
    return ray * RAY_DIM + RAY_FEATURES.index(feature)


def own_index(name: str) -> int:
    return OWN_SLICE.start + OWN_FEATURES.index(name)


def dot_index(dot: int, feature: str) -> int:
    return DOTS_SLICE.start + dot * DOT_DIM + DOT_FEATURES.index(feature)


def gaze_index(name: str) -> int:
    return GAZE_SLICE.start + GAZE_FEATURES.index(name)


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
    # The lidar dots. aim: a full step is half the size of the focus, so a tight focus moves in
    # small steps. borrow: > 0 takes more dots from the wide view for the focus, < 0 gives
    # them back. focus_size: > 0 makes the focus bigger, < 0 smaller.
    "aim_side", "aim_up", "borrow", "focus_size",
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
    body_temp: np.ndarray | None = None       # deg C inside the body, NaN = not known (the AI core works it out)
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
