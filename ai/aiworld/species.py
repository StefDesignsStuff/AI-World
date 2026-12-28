"""Seed species and the few hand-picked starter instincts generation one is born with.

Instincts live in the inherited reflex wiring R (action += R @ senses). They are genes:
they get mixed and mutated like everything else and evolution can keep, tune or lose them.
Learning can override them but never edits them.
"""
from __future__ import annotations

import numpy as np

from .eyenerve import patch_centres
from .interface import (ACTION_DIM, BODY_PARTS, MAX_RAYS, SENSOR_DIM, action_index, gaze_index,
                        intero_index, own_index, ray_index, touch_index)

SEED_SPECIES = [
    {   # big, strong, cold-hardy, stripy
        "name": "ridge folk",
        "traits": {"size": 0.8, "strength": 0.8, "fat": 0.8, "speed": -0.5, "curiosity": -0.3,
                   "stripe_count": 1.5, "stripe_width": 1.0, "spot_density": -1.5,
                   "colour_r": 0.5, "colour_g": 0.2, "colour_b": -0.8, "brain_size": -0.2},
        "mendel": {"eye_colour": [0.7, 0.2, 0.1], "fur_tone": [0.8, 0.2]},
        "markers": 0.0,
    },
    {   # small, curious, social, spotty
        "name": "reed folk",
        "traits": {"size": -0.6, "curiosity": 0.8, "social_drive": 0.6, "brain_size": 0.4,
                   "spot_density": 1.5, "spot_size": 0.8, "stripe_count": -1.5,
                   "colour_r": -0.6, "colour_g": 0.8, "colour_b": 0.2, "gut": -0.3},
        "mendel": {"eye_colour": [0.3, 0.5, 0.2], "fur_tone": [0.3, 0.7]},
        "markers": 1.0,
    },
    {   # fast, empathetic, heat-tolerant, patchy
        "name": "dune folk",
        "traits": {"speed": 0.8, "empathy": 0.6, "fat": -0.7, "stamina": 0.5,
                   "patch_size": 1.5, "patch_hue": 0.8, "stripe_count": -0.5, "spot_density": -0.5,
                   "colour_r": 0.9, "colour_g": 0.6, "colour_b": -0.2},
        "mendel": {"eye_colour": [0.5, 0.2, 0.3], "patch_colour": [0.6, 0.4]},
        "markers": -1.0,
    },
]


def starter_instincts(n_rays: int, fov_degrees: float = 160.0) -> np.ndarray:
    """R [ACTION_DIM, SENSOR_DIM]: put things in your mouth when hungry, drink when thirsty,
    flee pain, stay near others, lie down when tired, babies cling, rest the
    eyes straight ahead, close the hand on what touches it, spit out what isn't food."""
    R = np.zeros((ACTION_DIM, SENSOR_DIM), np.float32)
    eat, grab, move, turn = (action_index(a) for a in ("eat", "grab", "move", "turn"))
    hunger, thirst = intero_index("hunger"), intero_index("thirst")
    R[eat, hunger] = 1.2
    R[grab, hunger] = 0.8
    R[move, hunger] = 0.4
    R[eat, thirst] = 1.0
    R[move, thirst] = 0.4
    # flee pain: back off from what hurts
    R[move, intero_index("pain")] = -1.5
    for part in BODY_PARTS:
        R[move, touch_index(part, "pain")] = -0.8
    # stay near others: turn toward and approach kin seen in the rays
    for k in range(min(n_rays, MAX_RAYS)):
        angle = -fov_degrees / 2 + fov_degrees * (k + 0.5) / n_rays
        R[turn, ray_index(k, "kin")] = 0.6 * np.sign(angle) * min(1.0, abs(angle) / 30.0)
        R[move, ray_index(k, "kin")] = 0.15
    R[action_index("sleep"), intero_index("sleepiness")] = 0.8
    # eyes like to rest straight ahead (a random newborn brain would stare into a corner)
    R[action_index("aim_side"), gaze_index("aim_side")] = -1.0
    R[action_index("aim_up"), gaze_index("aim_up")] = -1.0
    R[grab, intero_index("baby_cling")] = 1.5
    # the grasp reflex every baby has: the hand that touches something closes on it, and
    # what a hand holds goes to the mouth. What isn't food tastes bad and is let go.
    side, drop = action_index("hand_side"), action_index("drop")
    for part, which in (("left_hand", -1.0), ("right_hand", 1.0)):
        R[grab, touch_index(part, "contact")] = 0.8
        R[side, touch_index(part, "contact")] = which
        R[move, touch_index(part, "contact")] = -0.4
    R[eat, intero_index("holding")] = 0.5
    R[drop, own_index("taste_bad")] = 1.5
    R[eat, own_index("taste_bad")] = -1.0
    # a wet mouth swallows
    R[eat, touch_index("head", "contact")] = 0.8
    # the head sinks back to nearly level
    R[action_index("look"), own_index("head_tilt")] = -2.0
    # turn toward red among the green, as fruit eaters do
    for k in range(min(n_rays, MAX_RAYS)):
        angle = -fov_degrees / 2 + fov_degrees * (k + 0.5) / n_rays
        for colour, pull in (("r", RED_PULL), ("g", -RED_PULL)):
            R[turn, ray_index(k, colour)] = pull * np.radians(angle)
    return R


RED_PULL = 0.5      # how strongly newborn eyes are drawn to red. 0 = not at all


def eye_instincts(nerve) -> np.ndarray:
    """The same pull for the head and body, from the patches of the eye nerve: tilt and turn
    until the odd red thing is straight ahead. [ACTION_DIM, nerve.dim]"""
    R = np.zeros((ACTION_DIM, nerve.dim), np.float32)
    if not nerve.on:
        return R
    for p, (side, up) in enumerate(patch_centres(nerve.wide)):
        for colour, pull in (("odd_r", RED_PULL), ("odd_g", -RED_PULL)):
            R[action_index("turn"), nerve.patch_index(p, colour)] = 0.5 * pull * side
            R[action_index("look"), nerve.patch_index(p, colour)] = 0.5 * pull * up
    return R


def birth_habits() -> dict[str, np.ndarray]:
    """What a newborn does when nothing is going on, and how wildly it tries things out. Unlike
    the instincts these are ordinary wires: a life of learning can change them completely."""
    usual = np.zeros(ACTION_DIM, np.float32)
    wild = np.full(ACTION_DIM, -0.5, np.float32)      # log of the spread
    for name, value in (("move", 0.3), ("hand_side", 0.4),
                        ("sleep", -0.8), ("drop", -0.8), ("throw", -0.8), ("hit", -0.8), ("jump", -0.6),
                        ("run", -0.6), ("attach", -0.8), ("crouch", -0.2),
                        # hands held out in front of the eyes, like a toddler
                        ("left_x", 0.19), ("left_y", 0.35), ("left_z", -0.3),
                        ("right_x", -0.19), ("right_y", 0.35), ("right_z", -0.3)):
        usual[action_index(name)] = value
    for name in ("left_x", "left_y", "left_z", "right_x", "right_y", "right_z"):
        wild[action_index(name)] = -1.5
    return {"bp": usual, "logstd": wild}
