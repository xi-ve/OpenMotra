"""
Parametric 3D Biomechanical Catalog Compiler: compiles ALL 701 OpenMotra Exercises + 8 Hard Negatives.

Uses a clean declarative `PATTERN_DISPATCH` table (no giant monolithic closure!), right-handed
world coordinates (+X = Left, -X = Right, +Y = Up, +Z = Forward), memoized loading via
`@functools.lru_cache(maxsize=1)`, and accurate unilateral/alternating `active_arms` routing.
"""

from __future__ import annotations

import functools
import json
import types
from pathlib import Path
from typing import Any, Callable, Dict, List, Mapping

import numpy as np

from .exercises import (
    EXERCISE_SPECS,
    _gen_machine_chest_press_impl,
)
from .kinematics import HumanizationConfig
from .rig import (
    ExerciseSpec,
    _add_path_jitter,
    _assemble_seated_base,
    _assemble_standing_base,
    _assemble_supine_base,
    _body_dims,
    _finish_hands_and_microsway,
    _sagittal_dorsal,
    _torso_phase,
    apply_arm_ik_and_hands,
)

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
CATALOG_JSON = REPO_ROOT / "Packages" / "OpenMotraKit" / "Sources" / "OpenMotraDomain" / "Resources" / "exercises.json"

PATTERN_TO_REAL: Dict[str, str | None] = {
    "horizontalPush": "barbell_bench_press",
    "verticalPush": "overhead_press",
    "horizontalPull": "barbell_row",
    "verticalPull": "lat_pulldown",
    "isolationCurl": "dumbbell_bicep_curl",
    "isolationExtension": "overhead_tricep_extension",
    "lateralRaise": "lateral_raise",
    "squat": "barbell_back_squat",
    "lunge": "bodyweight_lunge",
    "hinge": "kettlebell_swing",
    "core": "sit_up",
    "carry": None,
}


def _detect_modifiers(ex_id: str, name: str, equipment: str, pattern: str, muscles: List[str]) -> Dict[str, Any]:
    txt = f"{ex_id} {name}".lower()

    if any(k in txt for k in ("alternating", "alt_", "alt ")):
        active_arms = "alternating"
    elif any(k in txt for k in ("single_arm", "single-arm", "one_arm", "one-arm", "unilateral", "concentration", "suitcase")):
        active_arms = "left" if "left" in txt else "right"
    else:
        active_arms = "both"

    if any(k in txt for k in ("hammer", "neutral", "v_grip", "v-grip", "v_handle", "v-handle", "rope", "parallel")) or equipment == "trapBar":
        grip_deg = 0.0
    elif any(k in txt for k in ("reverse_grip", "reverse-grip", "reverse_curl", "reverse_forearm", "overhand", "pronated")):
        grip_deg = 82.0
    elif any(k in txt for k in ("supinated", "underhand", "chin_up", "chin-up", "bicep", "preacher", "ez_bar", "ez-bar", "curl")):
        grip_deg = -62.0
    else:
        grip_deg = 74.0

    if any(k in txt for k in ("wide", "snatch")):
        width_scale = 1.35
    elif any(k in txt for k in ("close", "narrow", "diamond", "v_grip", "v-grip", "v_handle", "v-handle", "inner")):
        width_scale = 0.45
    else:
        width_scale = 1.0

    if "incline" in txt:
        posture = "incline"
    elif "decline" in txt:
        posture = "decline"
    elif any(k in txt for k in ("lying", "supine", "flat_bench", "bench_press", "floor_press", "skull", "pullover")):
        posture = "supine"
    elif "preacher" in txt:
        posture = "preacher"
    elif any(k in txt for k in ("chest_supported", "chest-supported", "seal_row")):
        posture = "chest_supported"
    elif any(k in txt for k in ("seated", "machine", "pec_deck", "pulldown", "leg_press", "leg_extension", "leg_curl")):
        posture = "seated"
    elif any(k in txt for k in ("bent_over", "bent-over", "pendlay", "t_bar", "t-bar", "kickback", "rear_delt", "good_morning", "rdl", "romanian")):
        posture = "hinged"
    else:
        posture = "standing"

    return {
        "txt": txt,
        "equipment": equipment,
        "pattern": pattern,
        "muscles": set(muscles),
        "active_arms": active_arms,
        "grip_deg": grip_deg,
        "width_scale": width_scale,
        "posture": posture,
    }


def _is_wrist_forearm_isolation(txt: str, muscles: set[str]) -> bool:
    """Only route to wrist/forearm curls for true wrist/forearm isolation (NEVER hammer/bicep curls!)."""
    return ("wrist" in txt) or ("forearm" in txt) or (muscles == {"forearms"})


# ---------------------------------------------------------------------------
# Modular Per-Pattern Parametric Generators (Right-Handed: +X Left, -X Right)
# ---------------------------------------------------------------------------

def _gen_pattern_core(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    p_avg = _torso_phase(tl)
    txt, eq = mods["txt"], mods["equipment"]

    if any(k in txt for k in ("woodchop", "chop", "pallof", "cable_twist", "side_bend")):
        yaw = np.deg2rad(-35.0 + 70.0 * p_avg) if "pallof" not in txt else np.zeros(n)
        j = _assemble_standing_base(n, d, torso_pitch=np.full(n, 0.10), pelvis_drop=np.zeros(n), torso_yaw=yaw)
        hi_lo = ("high" in txt) or ("chop" in txt)
        y_off = (0.28 - 0.58 * p_avg) if hi_lo else (-0.28 + 0.58 * p_avg)
        x_off = (0.26 - 0.52 * p_avg) if "pallof" not in txt else np.zeros(n)
        z_off = np.full(n, 0.42) if "pallof" not in txt else (0.18 + 0.32 * p_avg)
        wl = j[:, 2, :] + np.stack([(x_off + 0.04) * s, y_off * s, z_off * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        wr = j[:, 2, :] + np.stack([(x_off - 0.04) * s, y_off * s, z_off * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.5, -0.7, -0.4], [-0.5, -0.7, -0.4], np.deg2rad(15.0), ref_up=[0.0, 1.0, 0.0])
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "cable_single", "pulley": [0.95 * s, 1.45 * s if hi_lo else 0.45 * s, 0.35 * s], "handle_l": j[:, 8, :], "handle_r": j[:, 12, :]}}

    if "twist" in txt:
        j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.48), seat_y=0.14)
        yaw = np.deg2rad(-48.0 + 96.0 * p_avg)
        wl = j[:, 2, :] + np.stack([0.36 * np.sin(yaw) * s + 0.06 * s, -0.06 * s * np.ones(n), 0.34 * np.cos(yaw) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        wr = j[:, 2, :] + np.stack([0.36 * np.sin(yaw) * s - 0.06 * s, -0.06 * s * np.ones(n), 0.34 * np.cos(yaw) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.5, -0.7, -0.4], [-0.5, -0.7, -0.4], np.deg2rad(10.0), ref_up=[0.0, 1.0, 0.0])
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "floor_mat"}}

    pitch = np.deg2rad(-72.0 + 68.0 * p_avg) if eq != "cable" else np.deg2rad(10.0 + 55.0 * p_avg)
    j = _assemble_seated_base(n, d, torso_pitch=pitch, seat_y=0.14 if eq != "cable" else 0.44)
    wl = j[:, 4, :] + np.array([0.14 * s, -0.02 * s, 0.06 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = j[:, 4, :] + np.array([-0.14 * s, -0.02 * s, 0.06 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.6, -0.2, 0.75], [-0.6, -0.2, 0.75], np.deg2rad(35.0), ref_up=[0.0, 1.0, 0.0])
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "floor_mat"}}


def _gen_pattern_horizontal_push(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    p_avg = _torso_phase(tl)
    txt, eq, posture, w_scale = mods["txt"], mods["equipment"], mods["posture"], mods["width_scale"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    if "dip" in txt or eq == "dipBars":
        bar_y = 1.12 * s
        j = _assemble_standing_base(n, d, torso_pitch=np.full(n, 0.24), pelvis_drop=(0.30 * (1.0 - p_avg)) * s, torso_yaw=np.zeros(n))
        wl = np.broadcast_to([0.28 * s, bar_y, 0.08 * s], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
        wr = np.broadcast_to([-0.28 * s, bar_y, 0.08 * s], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.35, 0.35, -0.85], [-0.35, 0.35, -0.85], np.deg2rad(10.0), ref_up=[0.0, 0.0, 1.0])
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}

    if any(k in txt for k in ("fly", "pec_deck", "crossover")):
        if posture == "supine" or eq == "dumbbell":
            j = _assemble_supine_base(n, d)
            reach = (d["upper_arm"] + d["forearm"]) * 0.88
            ang_l, ang_r = np.deg2rad(12.0 + 72.0 * pl), np.deg2rad(12.0 + 72.0 * pr)
            wl = j[:, 5, :] + np.stack([reach * np.cos(ang_l), reach * np.sin(ang_l), np.zeros(n)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
            wr = j[:, 9, :] + np.stack([-reach * np.cos(ang_r), reach * np.sin(ang_r), np.zeros(n)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
            dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.4, -0.85, 0.3], [-0.4, -0.85, 0.3], np.deg2rad(-15.0), ref_up=[0.0, 0.0, -1.0])
            return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}
        return EXERCISE_SPECS["cable_chest_fly"].generator(tl, cfg, rng)

    if eq == "bodyweight":
        return EXERCISE_SPECS["push_up"].generator(tl, cfg, rng)

    # Machine chest press checked BEFORE incline so `incline_machine_chest_press` stays machine press!
    if eq == "machine":
        lift = 0.14 if posture == "incline" else 0.0
        return _gen_machine_chest_press_impl(tl, cfg, rng, incline_lift_m=lift)

    if posture == "incline":
        return EXERCISE_SPECS["incline_dumbbell_press"].generator(tl, cfg, rng)

    if posture == "seated":
        return EXERCISE_SPECS["machine_chest_press"].generator(tl, cfg, rng)

    # Flat / Decline / Smith / Close-Grip Bench Press (supine, head -Z)
    j = _assemble_supine_base(n, d)
    hw = 0.34 * w_scale * s
    y_base = j[:, 2, 1] + 0.14 * s
    wl = np.stack([np.full(n, hw), y_base + 0.40 * s * pl, j[:, 2, 2] + 0.10 * s - 0.08 * s * pl], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = np.stack([np.full(n, -hw), y_base + 0.40 * s * pr, j[:, 2, 2] + 0.10 * s - 0.08 * s * pr], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.65, -0.55, 0.50], [-0.65, -0.55, 0.50], roll_base, ref_up=[0.0, 0.0, -1.0])
    eq_type = "bench_barbell" if eq in ("barbell", "smithMachine") else "dumbbells"
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": eq_type, "bench_y": 0.46, "bar_l": j[:, 8, :], "bar_r": j[:, 12, :], "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_pattern_vertical_push(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    p_avg = _torso_phase(tl)
    txt, eq, posture, w_scale = mods["txt"], mods["equipment"], mods["posture"], mods["width_scale"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    is_seated = (posture == "seated" or eq == "machine")
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.06)) if is_seated else _assemble_standing_base(n, d, torso_pitch=-0.04 * p_avg, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
    sh_y = j[:, 5, 1]
    landmine = "landmine" in txt
    wl = np.stack([(0.30 * w_scale - 0.09 * pl) * s, sh_y + (0.06 + (0.36 if landmine else 0.46) * pl) * s, (0.12 + (0.30 if landmine else -0.05) * pl) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    wr = np.stack([-(0.30 * w_scale - 0.09 * pr) * s, sh_y + (0.06 + (0.36 if landmine else 0.46) * pr) * s, (0.12 + (0.30 if landmine else -0.05) * pr) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    rl = np.deg2rad(-75.0 + 145.0 * pl) if "arnold" in txt else roll_base
    rr = np.deg2rad(-75.0 + 145.0 * pr) if "arnold" in txt else roll_base
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.62, -0.72, 0.30], [-0.62, -0.72, 0.30], rl, rr, ref_up=[0.0, 0.0, -1.0])
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_pattern_horizontal_pull(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    p_avg = _torso_phase(tl)
    txt, eq, posture, w_scale = mods["txt"], mods["equipment"], mods["posture"], mods["width_scale"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    if "face_pull" in txt:
        return EXERCISE_SPECS["face_pull"].generator(tl, cfg, rng)
    if "fly" in txt or "rear_delt" in txt:
        return EXERCISE_SPECS["rear_delt_fly"].generator(tl, cfg, rng)
    if posture == "chest_supported":
        return EXERCISE_SPECS["chest_supported_row"].generator(tl, cfg, rng)

    if posture == "seated" or eq in ("cable", "machine"):
        j = _assemble_seated_base(n, d, torso_pitch=np.deg2rad(10.0 - 14.0 * p_avg), seat_y=0.45)
        hw = 0.20 * w_scale * s
        wl = np.stack([np.full(n, hw), (0.78 + 0.03 * pl) * s, (0.56 - 0.36 * pl) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        wr = np.stack([np.full(n, -hw), (0.78 + 0.03 * pr) * s, (0.56 - 0.36 * pr) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.45, -0.40, -0.80], [-0.45, -0.40, -0.80], roll_base, ref_up=[0.0, 1.0, 0.0])
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "cable_single", "seat": [0.0, 0.42, 0.0], "pulley": [0.0, 0.78 * s, 1.25 * s], "handle_l": j[:, 8, :], "handle_r": j[:, 12, :]}}

    j = _assemble_standing_base(n, d, torso_pitch=np.deg2rad(45.0 - 5.0 * p_avg), pelvis_drop=np.full(n, 0.08 * s), torso_yaw=np.zeros(n))
    hw = 0.06 * w_scale * s
    wl = j[:, 5, :] + np.stack([np.full(n, hw), (-0.54 + 0.34 * pl) * s, (0.06 - 0.14 * pl) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    wr = j[:, 9, :] + np.stack([np.full(n, -hw), (-0.54 + 0.34 * pr) * s, (0.06 - 0.14 * pr) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.28, 0.68, -0.68], [-0.28, 0.68, -0.68], roll_base, ref_up=[0.0, 0.0, 1.0])
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_pattern_vertical_pull(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    p_avg = _torso_phase(tl)
    txt, eq, w_scale = mods["txt"], mods["equipment"], mods["width_scale"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    if eq == "pullUpBar" or any(k in txt for k in ("pull_up", "pull-up", "chin_up", "chin-up", "muscle_up")):
        return EXERCISE_SPECS["pull_up"].generator(tl, cfg, rng)

    if "upright" in txt:
        return _gen_pattern_lateral_raise(mods, tl, cfg, rng)

    if "straight_arm" in txt or "pullover" in txt:
        j = _assemble_standing_base(n, d, torso_pitch=np.full(n, 0.25), pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
        reach = (d["upper_arm"] + d["forearm"]) * 0.94
        ang_l, ang_r = np.deg2rad(35.0 - 115.0 * pl), np.deg2rad(35.0 - 115.0 * pr)
        wl = j[:, 5, :] + reach * np.stack([np.full(n, 0.05), np.sin(ang_l), np.cos(ang_l)], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
        wr = j[:, 9, :] + reach * np.stack([np.full(n, -0.05), np.sin(ang_r), np.cos(ang_r)], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.25, -0.7, -0.6], [-0.25, -0.7, -0.6], np.deg2rad(78.0))
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "cable_bar", "pulley": [0.0, 2.05 * s, 0.95 * s], "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]}}

    j = _assemble_seated_base(n, d, torso_pitch=np.deg2rad(-11.0 * (0.4 + 0.6 * p_avg)), seat_y=0.45)
    hw = 0.28 * w_scale * s
    sh_y = j[:, 5, 1]
    wl = np.stack([hw * (1.0 + 0.06 * pl), sh_y + (0.50 - 0.54 * pl) * s, (0.12 + 0.08 * pl) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    wr = np.stack([-hw * (1.0 + 0.06 * pr), sh_y + (0.50 - 0.54 * pr) * s, (0.12 + 0.08 * pr) * s], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.75, -0.55, 0.25], [-0.75, -0.55, 0.25], roll_base, ref_up=[0.0, 0.0, -1.0])
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "cable_bar", "seat": [0.0, 0.44, 0.0], "pulley": [0.0, float(sh_y[0] + 0.92 * s), 0.14 * s], "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]}}


def _gen_pattern_isolation_curl(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    p_avg = _torso_phase(tl)
    txt, muscles, posture = mods["txt"], mods["muscles"], mods["posture"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    # Fix #1: NEVER route hammer/bicep curls to wrist curls just because "forearms" is a secondary primaryMuscle!
    if _is_wrist_forearm_isolation(txt, muscles):
        target = "dumbbell_reverse_forearm_curl" if "reverse" in txt else "dumbbell_forearm_curl"
        return EXERCISE_SPECS[target].generator(tl, cfg, rng)

    if "hamstrings" in muscles or "leg_curl" in txt:
        j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.06), seat_y=0.48)
        wl = j[:, 13, :] + np.array([0.14 * s, 0.02 * s, 0.08 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        wr = j[:, 16, :] + np.array([-0.14 * s, 0.02 * s, 0.08 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.3, -0.4, -0.85], [-0.3, -0.4, -0.85], np.deg2rad(15.0), ref_up=[0.0, 0.0, 1.0])
        ang = np.deg2rad(-5.0 - 82.0 * p_avg)
        j[:, 15, :] = j[:, 14, :] + d["shin"] * np.stack([np.zeros(n), -np.cos(ang), np.sin(ang)], axis=-1)
        j[:, 18, :] = j[:, 17, :] + d["shin"] * np.stack([np.zeros(n), -np.cos(ang), np.sin(ang)], axis=-1)
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none", "seat": [0.0, 0.46, 0.0]}}

    if posture == "preacher":
        return EXERCISE_SPECS["preacher_curl"].generator(tl, cfg, rng)

    is_inc = posture == "incline"
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.52 if is_inc else 0.04)) if posture in ("incline", "seated") else _assemble_standing_base(n, d, torso_pitch=-0.04 * eff * p_avg, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
    sh_back = -0.22 if is_inc else 0.05
    el = j[:, 5, :] + d["upper_arm"] * np.stack([np.full(n, 0.05), np.full(n, -0.96), sh_back + 0.14 * pl], axis=-1)
    er = j[:, 9, :] + d["upper_arm"] * np.stack([np.full(n, -0.05), np.full(n, -0.96), sh_back + 0.14 * pr], axis=-1)
    fa_l, fa_r = np.deg2rad(-80.0 + 132.0 * pl), np.deg2rad(-80.0 + 132.0 * pr)
    inward = -0.28 if "cross_body" in txt else -0.03
    x_l = (inward * pl) if "cross_body" in txt else np.full(n, inward)
    x_r = (-inward * pr) if "cross_body" in txt else np.full(n, -inward)
    wl = el + d["forearm"] * np.stack([x_l, np.sin(fa_l), np.cos(fa_l)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    wr = er + d["forearm"] * np.stack([x_r, np.sin(fa_r), np.cos(fa_r)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
    j[:, 6, :], j[:, 7, :], j[:, 10, :], j[:, 11, :] = el, wl, er, wr
    rl = np.deg2rad(-68.0 * pl + 78.0 * (1.0 - pl)) if "zottman" in txt else roll_base
    rr = np.deg2rad(-68.0 * pr + 78.0 * (1.0 - pr)) if "zottman" in txt else roll_base
    dl = _sagittal_dorsal(el, wl, rl, is_right=False)
    dr = _sagittal_dorsal(er, wr, rr, is_right=True)
    _finish_hands_and_microsway(j, d)
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_pattern_isolation_extension(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    p_avg = _torso_phase(tl)
    txt, eq, muscles, posture = mods["txt"], mods["equipment"], mods["muscles"], mods["posture"]

    # Fix #2: Handle wrist/forearm extension inside isolationExtension (e.g. reverse_dumbbell_wrist_curl)!
    if _is_wrist_forearm_isolation(txt, muscles):
        return EXERCISE_SPECS["dumbbell_reverse_forearm_curl"].generator(tl, cfg, rng)

    if "quads" in muscles or "leg_extension" in txt:
        j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.08), seat_y=0.52)
        wl = j[:, 13, :] + np.array([0.14 * s, 0.02 * s, 0.08 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        wr = j[:, 16, :] + np.array([-0.14 * s, 0.02 * s, 0.08 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.3, -0.4, -0.85], [-0.3, -0.4, -0.85], np.deg2rad(15.0), ref_up=[0.0, 0.0, 1.0])
        ang = np.deg2rad(85.0 * p_avg)
        j[:, 15, :] = j[:, 14, :] + d["shin"] * np.stack([np.zeros(n), -np.cos(ang), np.sin(ang)], axis=-1)
        j[:, 18, :] = j[:, 17, :] + d["shin"] * np.stack([np.zeros(n), -np.cos(ang), np.sin(ang)], axis=-1)
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none", "seat": [0.0, 0.50, 0.0]}}

    if "calves" in muscles or "calf" in txt:
        j = _assemble_standing_base(n, d, torso_pitch=np.zeros(n), pelvis_drop=-0.08 * s * p_avg, torso_yaw=np.zeros(n))
        wl = j[:, 5, :] + np.array([0.06 * s, -0.52 * s, 0.04 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        wr = j[:, 9, :] + np.array([-0.06 * s, -0.52 * s, 0.04 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.2, -0.2, -0.9], [-0.2, -0.2, -0.9], np.deg2rad(5.0))
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}

    if "kickback" in txt:
        return EXERCISE_SPECS["dumbbell_tricep_kickback"].generator(tl, cfg, rng)
    if "skull" in txt or posture == "supine":
        return EXERCISE_SPECS["skull_crusher"].generator(tl, cfg, rng)
    if "overhead" in txt or "french" in txt:
        return EXERCISE_SPECS["overhead_tricep_extension"].generator(tl, cfg, rng)
    if eq == "machine" or "dip" in txt:
        return EXERCISE_SPECS["machine_tricep_press"].generator(tl, cfg, rng)
    return EXERCISE_SPECS["tricep_pushdown"].generator(tl, cfg, rng)


def _gen_pattern_lateral_raise(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s = tl["n"], cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    p_avg = _torso_phase(tl)
    txt = mods["txt"]
    roll_base = np.deg2rad(mods["grip_deg"] + float(rng.normal(0, 7)))

    if "front" in txt:
        j = _assemble_standing_base(n, d, torso_pitch=0.02 * p_avg, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
        reach = (d["upper_arm"] + d["forearm"]) * 0.94
        ang_l, ang_r = np.deg2rad(-82.0 + 88.0 * pl), np.deg2rad(-82.0 + 88.0 * pr)
        wl = j[:, 5, :] + reach * np.stack([np.full(n, 0.04), np.sin(ang_l), np.cos(ang_l)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        wr = j[:, 9, :] + reach * np.stack([np.full(n, -0.04), np.sin(ang_r), np.cos(ang_r)], axis=-1) + _add_path_jitter(n, 0.006, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.25, -0.75, -0.60], [-0.25, -0.75, -0.60], roll_base)
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}

    if "upright" in txt:
        j = _assemble_standing_base(n, d, torso_pitch=np.zeros(n), pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
        wl = j[:, 5, :] + np.stack([np.full(n, -0.04 * s), (-0.54 + 0.44 * pl) * s, (0.10 + 0.06 * pl) * s], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
        wr = j[:, 9, :] + np.stack([np.full(n, 0.04 * s), (-0.54 + 0.44 * pr) * s, (0.10 + 0.06 * pr) * s], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.85, 0.50, -0.15], [-0.85, 0.50, -0.15], np.deg2rad(80.0), ref_up=[0.0, 0.0, 1.0])
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "barbell", "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]}}

    if "shrug" in txt:
        j = _assemble_standing_base(n, d, torso_pitch=np.zeros(n), pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))
        shrug_y = 0.09 * s * p_avg
        j[:, 5, 1] += shrug_y
        j[:, 9, 1] += shrug_y
        wl = j[:, 5, :] + np.array([0.06 * s, -0.54 * s, 0.04 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        wr = j[:, 9, :] + np.array([-0.06 * s, -0.54 * s, 0.04 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.2, 0.0, -0.95], [-0.2, 0.0, -0.95], np.deg2rad(15.0))
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}

    return EXERCISE_SPECS["lateral_raise"].generator(tl, cfg, rng)


def _gen_pattern_carry(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    n, s, t_arr = tl["n"], cfg.arm_length_scale, tl["t"]
    d = _body_dims(s)
    bob = 0.03 * np.abs(np.sin(2.0 * np.pi * 1.1 * t_arr))
    j = _assemble_standing_base(n, d, torso_pitch=np.zeros(n), pelvis_drop=bob, torso_yaw=np.zeros(n))
    wl = j[:, 5, :] + np.stack([np.full(n, 0.07 * s), np.full(n, -0.54 * s), 0.04 * np.sin(2.0 * np.pi * 1.1 * t_arr)], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = j[:, 9, :] + np.stack([np.full(n, -0.07 * s), np.full(n, -0.54 * s), -0.04 * np.sin(2.0 * np.pi * 1.1 * t_arr)], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.2, 0.0, -0.95], [-0.2, 0.0, -0.95], 0.0)
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_pattern_squat(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    if "leg_press" in mods["txt"]:
        n, s = tl["n"], cfg.arm_length_scale
        d = _body_dims(s)
        p_avg = _torso_phase(tl)
        # Seated 45-deg leg press: reclined torso, hands bracing side handles with subtle sled reaction
        brace = 0.012 * s * np.sin(np.pi * p_avg)
        j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.52), seat_y=0.44)
        wl = j[:, 13, :] + np.stack([np.full(n, 0.16 * s), 0.02 * s + brace, np.full(n, 0.10 * s)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
        wr = j[:, 16, :] + np.stack([np.full(n, -0.16 * s), 0.02 * s + brace, np.full(n, 0.10 * s)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
        dl, dr = apply_arm_ik_and_hands(j, d, wl, wr, [0.35, -0.45, -0.82], [-0.35, -0.45, -0.82], np.deg2rad(12.0), ref_up=[0.0, 0.0, 1.0])
        # Animate knees & ankles pressing the sled upward-forward
        ext = 0.28 * s * p_avg
        j[:, 14, :] = j[:, 13, :] + np.stack([np.full(n, 0.04 * s), 0.24 * s + 0.12 * s * p_avg, 0.30 * s + ext], axis=-1)
        j[:, 17, :] = j[:, 16, :] + np.stack([np.full(n, -0.04 * s), 0.24 * s + 0.12 * s * p_avg, 0.30 * s + ext], axis=-1)
        j[:, 15, :] = j[:, 14, :] + np.stack([np.zeros(n), 0.22 * s + 0.10 * s * p_avg, 0.32 * s + 0.5 * ext], axis=-1)
        j[:, 18, :] = j[:, 17, :] + np.stack([np.zeros(n), 0.22 * s + 0.10 * s * p_avg, 0.32 * s + 0.5 * ext], axis=-1)
        return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none", "seat": [0.0, 0.42, 0.0]}}
    return EXERCISE_SPECS["barbell_back_squat"].generator(tl, cfg, rng)


def _gen_pattern_hinge(mods: Dict[str, Any], tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    if "swing" in mods["txt"] or mods["equipment"] == "kettlebell":
        return EXERCISE_SPECS["kettlebell_swing"].generator(tl, cfg, rng)
    return EXERCISE_SPECS["conventional_deadlift"].generator(tl, cfg, rng)


PATTERN_DISPATCH: Dict[str, Callable[[Dict[str, Any], Dict[str, Any], HumanizationConfig, np.random.Generator], Dict[str, Any]]] = {
    "core": _gen_pattern_core,
    "horizontalPush": _gen_pattern_horizontal_push,
    "verticalPush": _gen_pattern_vertical_push,
    "horizontalPull": _gen_pattern_horizontal_pull,
    "verticalPull": _gen_pattern_vertical_pull,
    "isolationCurl": _gen_pattern_isolation_curl,
    "isolationExtension": _gen_pattern_isolation_extension,
    "lateralRaise": _gen_pattern_lateral_raise,
    "squat": _gen_pattern_squat,
    "lunge": lambda _m, tl, cfg, rng: EXERCISE_SPECS["bodyweight_lunge"].generator(tl, cfg, rng),
    "hinge": _gen_pattern_hinge,
    "carry": _gen_pattern_carry,
}


def _make_parametric_generator(mods: Dict[str, Any]):
    handler = PATTERN_DISPATCH.get(mods["pattern"], _gen_pattern_carry)
    return lambda tl, cfg, rng: handler(mods, tl, cfg, rng)


@functools.lru_cache(maxsize=1)
def load_full_catalog_specs() -> Mapping[str, ExerciseSpec]:
    """
    Returns an immutable cached registry combining:
      - All 31 hand-crafted canonical flagship strength lifts + 8 hard negatives
      - All remaining exercises from OpenMotra's 701-exercise catalog compiled parametrically
    Total = exact 701 catalog exercises + 8 hard negatives = 709 specs (zero duplicates!).
    """
    registry: Dict[str, ExerciseSpec] = dict(EXERCISE_SPECS)

    if not CATALOG_JSON.exists():
        return types.MappingProxyType(registry)

    try:
        items = json.loads(CATALOG_JSON.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return types.MappingProxyType(registry)

    for item in items:
        eid = str(item.get("id", "")).strip()
        if not eid or eid in registry:
            continue
        name = str(item.get("name", eid))
        eq = str(item.get("equipment", "dumbbell"))
        pattern = str(item.get("movementPattern", "horizontalPush"))
        muscles = [str(m) for m in item.get("primaryMuscles", [])]
        mods = _detect_modifiers(eid, name, eq, pattern, muscles)

        cat = "machine_cable" if eq in ("cable", "machine", "smithMachine") else (
            "bodyweight" if eq in ("bodyweight", "pullUpBar", "dipBars") else "free_weight"
        )
        has_stack = eq in ("cable", "machine")
        tempo = 1.8 if "forearm" in eid or "wrist" in eid or "swing" in eid else (
            2.6 if pattern in ("hinge", "squat") else 2.2
        )

        registry[eid] = ExerciseSpec(
            exercise_id=eid,
            name=name,
            category=cat,
            default_tempo_s=tempo,
            has_weight_stack=has_stack,
            real_dataset_match=PATTERN_TO_REAL.get(pattern),
            description=f"{name} ({eq}, {pattern}, {mods['active_arms']}, {mods['posture']}).",
            generator=_make_parametric_generator(mods),
            active_arms=mods["active_arms"],
        )
    return types.MappingProxyType(registry)
