"""
8 Realistic Gym Hard-Negative Behaviors (Zero-Rep Rejection Training & Testing).

All generators use the genuinely right-handed world frame (+X = Left, -X = Right, +Y = Up, +Z = Forward)
and import one-way from `rig.py` and `kinematics.py` (zero circular imports).
"""

from __future__ import annotations

from typing import Any, Dict, List

import numpy as np

from .kinematics import FS_SIM, HumanizationConfig, _lowpass_noise
from .rig import (
    ExerciseSpec,
    _add_path_jitter,
    _assemble_seated_base,
    _assemble_standing_base,
    _body_dims,
    _finish_hands_and_microsway,
    _forearm_dorsal,
    apply_arm_ik_and_hands,
)


def _gen_non_exercise_rest(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Randomized gym between-set behaviors (watch glance, seated rest, casual walk, water/towel reach)."""
    n, t = tl["n"], tl["t"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    mode = int(rng.integers(0, 4))
    sway = 0.025 * _lowpass_noise(n, FS_SIM, 0.45, rng)
    yaw = 0.07 * _lowpass_noise(n, FS_SIM, 0.30, rng)

    if mode == 1:
        j = _assemble_seated_base(n, d, torso_pitch=0.12 + sway, seat_y=0.46)
        drift_l = 0.015 * _lowpass_noise(n, FS_SIM, 0.25, rng)
        drift_r = 0.015 * _lowpass_noise(n, FS_SIM, 0.25, rng)
        wl = j[:, 14, :] + np.stack([np.zeros(n), 0.06 * s + drift_l, -0.04 * s + drift_l], axis=-1)
        wr = j[:, 17, :] + np.stack([np.zeros(n), 0.06 * s + drift_r, -0.04 * s + drift_r], axis=-1)
    else:
        j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=yaw)
        if mode == 0:
            glance = np.exp(-0.5 * ((t - t[-1] * float(rng.uniform(0.3, 0.65))) / 1.15) ** 2)
            shift_r = np.exp(-0.5 * ((t - t[-1] * float(rng.uniform(0.55, 0.8))) / 1.4) ** 2)
            wl = j[:, 5, :] + np.stack([(0.04 - 0.18 * glance) * s, (-0.54 + 0.34 * glance) * s, (0.06 + 0.24 * glance) * s], axis=-1)
            wr = j[:, 9, :] + np.stack([(-0.05 + 0.08 * shift_r) * s, (-0.55 + 0.14 * shift_r) * s, (0.05 + 0.12 * shift_r) * s], axis=-1)
        elif mode == 2:
            wf = float(rng.uniform(0.75, 1.05))
            env = np.clip(np.sin(np.pi * t / max(1.0, t[-1])) * 1.4, 0.0, 1.0)
            swing = 0.14 * env * np.sin(2.0 * np.pi * wf * t)
            wl = j[:, 5, :] + np.stack([np.full(n, 0.05 * s), (-0.55 + 0.02 * np.abs(swing)) * s, (0.04 + swing) * s], axis=-1)
            wr = j[:, 9, :] + np.stack([np.full(n, -0.05 * s), (-0.55 + 0.02 * np.abs(swing)) * s, (0.04 - swing) * s], axis=-1)
        else:
            sip = np.exp(-0.5 * ((t - t[-1] * float(rng.uniform(0.35, 0.65))) / 0.95) ** 2)
            wl = j[:, 5, :] + np.stack([(0.05 - 0.12 * sip) * s, (-0.55 + 0.48 * sip) * s, (0.05 + 0.20 * sip) * s], axis=-1)
            wr = j[:, 9, :] + np.stack([np.full(n, -0.05 * s), np.full(n, -0.55 * s), 0.05 * s + 0.03 * _lowpass_noise(n, FS_SIM, 0.35, rng)], axis=-1)

    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, -0.45, -0.85], pole_r=[-0.25, -0.45, -0.85],
        roll_l=np.deg2rad(float(rng.uniform(-25, 55))),
        roll_r=np.deg2rad(float(rng.uniform(-25, 55))),
        ref_up=[0.0, 1.0, 0.0],
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_arm_stretch(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: overhead shoulder/tricep stretch holds, cross-body chest stretch & arm shake-out."""
    n, t = tl["n"], tl["t"]
    T = max(1.0, float(t[-1]))
    s = cfg.arm_length_scale
    d = _body_dims(s)
    sway = 0.04 * _lowpass_noise(n, FS_SIM, 0.4, rng)
    yaw = 0.14 * np.sin(2.0 * np.pi * t / max(6.0, T)) + 0.04 * _lowpass_noise(n, FS_SIM, 0.3, rng)
    j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=yaw)

    u = t / T
    w_over = np.exp(-0.5 * ((u - 0.22) / 0.14) ** 2)
    w_cross = np.exp(-0.5 * ((u - 0.56) / 0.14) ** 2)
    w_open = np.exp(-0.5 * ((u - 0.84) / 0.11) ** 2)
    shake = 0.025 * np.exp(-0.5 * ((u - 0.40) / 0.04) ** 2) * np.sin(2.0 * np.pi * 4.5 * t)

    wl = j[:, 5, :] + np.stack([
        (0.06 - 0.24 * w_over - 0.42 * w_cross + 0.48 * w_open + shake) * s,
        (-0.52 + 0.94 * w_over + 0.48 * w_cross + 0.46 * w_open) * s,
        (0.06 + 0.08 * w_over + 0.26 * w_cross - 0.18 * w_open) * s,
    ], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + np.stack([
        (-0.06 + 0.16 * w_over + 0.10 * w_cross - 0.48 * w_open - shake) * s,
        (-0.52 + 0.88 * w_over + 0.46 * w_cross + 0.46 * w_open) * s,
        (0.06 + 0.08 * w_over + 0.28 * w_cross - 0.18 * w_open) * s,
    ], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.55, 0.25, -0.75], pole_r=[-0.55, 0.25, -0.75],
        roll_l=np.deg2rad(20.0 + 40.0 * w_cross - 45.0 * w_open),
        roll_r=np.deg2rad(20.0 + 35.0 * w_cross - 45.0 * w_open),
        ref_up=[0.0, 1.0, 0.0],
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_gym_walk(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: walking between machines + bending to rack/unrack a weight plate."""
    n, t = tl["n"], tl["t"]
    T = max(1.0, float(t[-1]))
    s = cfg.arm_length_scale
    d = _body_dims(s)
    u = t / T

    walk_env = np.clip(1.0 - np.exp(-0.5 * ((u - 0.56) / 0.12) ** 2) * 1.4, 0.0, 1.0)
    plate_env = np.exp(-0.5 * ((u - 0.56) / 0.08) ** 2)
    step_hz = float(rng.uniform(0.85, 1.15))
    swing = 0.22 * walk_env * np.sin(2.0 * np.pi * step_hz * t)
    bob = 0.025 * walk_env * np.abs(np.sin(2.0 * np.pi * step_hz * t))

    pitch = 0.05 + 0.42 * plate_env + 0.02 * _lowpass_noise(n, FS_SIM, 0.6, rng)
    drop = 0.14 * plate_env + bob
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=drop, torso_yaw=0.06 * swing)

    wl = j[:, 5, :] + np.stack([
        (0.06 - 0.04 * plate_env) * s,
        (-0.52 + 0.04 * np.abs(swing) + 0.18 * plate_env) * s,
        (0.05 + swing + 0.34 * plate_env) * s,
    ], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + np.stack([
        (-0.06 + 0.04 * plate_env) * s,
        (-0.52 + 0.04 * np.abs(swing) + 0.18 * plate_env) * s,
        (0.05 - swing + 0.34 * plate_env) * s,
    ], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, -0.35, -0.90], pole_r=[-0.25, -0.35, -0.90],
        roll_l=np.deg2rad(8.0 + 35.0 * plate_env),
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_phone_towel(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: seated rest logging weight on phone, adjusting Watch, wiping sweat with towel."""
    n, t = tl["n"], tl["t"]
    T = max(1.0, float(t[-1]))
    s = cfg.arm_length_scale
    d = _body_dims(s)
    u = t / T

    sway = 0.16 + 0.03 * _lowpass_noise(n, FS_SIM, 0.4, rng)
    j = _assemble_seated_base(n, d, torso_pitch=sway, seat_y=0.46)

    w_phone = np.clip(1.0 - 1.0 / (1.0 + np.exp(-18.0 * (u - 0.52))), 0.0, 1.0)
    w_wipe = np.exp(-0.5 * ((u - 0.72) / 0.08) ** 2)
    wipe_osc = 0.07 * w_wipe * np.sin(2.0 * np.pi * 2.2 * t)
    tap_micro = 0.008 * w_phone * _lowpass_noise(n, FS_SIM, 3.2, rng)

    wl = j[:, 5, :] + np.stack([
        (-0.14 * w_phone - 0.06 * w_wipe + tap_micro) * s,
        (-0.42 + 0.24 * w_phone + 0.04 * w_wipe) * s,
        (0.26 + 0.12 * w_phone + tap_micro) * s,
    ], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = j[:, 9, :] + np.stack([
        (0.14 * w_phone + 0.16 * w_wipe + wipe_osc) * s,
        (-0.42 + 0.24 * w_phone + 0.56 * w_wipe) * s,
        (0.26 + 0.12 * w_phone + 0.04 * w_wipe) * s,
    ], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)

    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.35, -0.75, -0.55], pole_r=[-0.35, -0.75, -0.55],
        roll_l=np.deg2rad(-35.0 * w_phone + 15.0),
        roll_r=np.deg2rad(-35.0 * w_phone - 40.0 * w_wipe),
        ref_up=[0.0, 1.0, 0.0],
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none", "seat": [0.0, 0.44, 0.0]}}


def _gen_non_exercise_bench_pin_adjust(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: adjusting weight stack pin, raising/lowering bench pad, clipping barbell collars."""
    n, t = tl["n"], tl["t"]
    T = max(1.0, float(t[-1]))
    s = cfg.arm_length_scale
    d = _body_dims(s)
    u = t / T
    bend = np.exp(-0.5 * ((u - 0.35) / 0.14) ** 2) + 0.7 * np.exp(-0.5 * ((u - 0.75) / 0.12) ** 2)
    j = _assemble_standing_base(n, d, torso_pitch=0.45 * bend, pelvis_drop=0.12 * bend, torso_yaw=0.18 * np.sin(np.pi * u))

    wl = j[:, 5, :] + np.stack([(0.04 - 0.12 * bend) * s, (-0.50 + 0.15 * bend) * s, (0.08 + 0.34 * bend) * s], axis=-1) + _add_path_jitter(n, 0.012, cfg, rng)
    wr = j[:, 9, :] + np.stack([(-0.04 + 0.10 * bend) * s, (-0.50 + 0.18 * bend) * s, (0.08 + 0.36 * bend) * s], axis=-1) + _add_path_jitter(n, 0.012, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.3, -0.4, -0.85], pole_r=[-0.3, -0.4, -0.85],
        roll_l=np.deg2rad(30.0 * bend), roll_r=np.deg2rad(40.0 * bend),
        ref_up=[0.0, 1.0, 0.0],
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_drinking_water(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: standing rest lifting water bottle to mouth twice, holding, setting down."""
    n, t = tl["n"], tl["t"]
    T = max(1.0, float(t[-1]))
    s = cfg.arm_length_scale
    d = _body_dims(s)
    u = t / T
    sip = np.clip(np.exp(-0.5 * ((u - 0.32) / 0.10) ** 2) + np.exp(-0.5 * ((u - 0.72) / 0.10) ** 2), 0.0, 1.0)
    use_left = bool(rng.random() < 0.5)
    j = _assemble_standing_base(n, d, torso_pitch=-0.06 * sip, pelvis_drop=np.zeros(n), torso_yaw=0.04 * _lowpass_noise(n, FS_SIM, 0.3, rng))

    sl = sip if use_left else np.zeros(n)
    sr = np.zeros(n) if use_left else sip
    wl = j[:, 5, :] + np.stack([(0.05 - 0.16 * sl) * s, (-0.54 + 0.56 * sl) * s, (0.05 + 0.24 * sl) * s], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = j[:, 9, :] + np.stack([(-0.05 + 0.16 * sr) * s, (-0.54 + 0.56 * sr) * s, (0.05 + 0.24 * sr) * s], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, -0.55, -0.78], pole_r=[-0.25, -0.55, -0.78],
        roll_l=np.deg2rad(-15.0 * sl), roll_r=np.deg2rad(-15.0 * sr),
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_talking_gestures(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: chatting with gym partner with expressive non-periodic hand gestures."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    j = _assemble_standing_base(n, d, torso_pitch=0.02 * _lowpass_noise(n, FS_SIM, 0.35, rng), pelvis_drop=np.zeros(n), torso_yaw=0.10 * _lowpass_noise(n, FS_SIM, 0.35, rng))

    gl = 0.5 + 0.5 * _lowpass_noise(n, FS_SIM, 0.65, rng)
    gr = 0.5 + 0.5 * _lowpass_noise(n, FS_SIM, 0.60, rng)
    wl = j[:, 5, :] + np.stack([(0.08 - 0.14 * gl) * s, (-0.40 + 0.18 * gl) * s, (0.16 + 0.16 * gl) * s], axis=-1) + _add_path_jitter(n, 0.015, cfg, rng)
    wr = j[:, 9, :] + np.stack([(-0.08 + 0.14 * gr) * s, (-0.40 + 0.18 * gr) * s, (0.16 + 0.16 * gr) * s], axis=-1) + _add_path_jitter(n, 0.015, cfg, rng)
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.35, -0.60, -0.70], pole_r=[-0.35, -0.60, -0.70],
        roll_l=np.deg2rad(-35.0 * gl), roll_r=np.deg2rad(-35.0 * gr),
        ref_up=[0.0, 1.0, 0.0],
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "none"}}


def _gen_non_exercise_static_plank(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Hard negative: isometric forearm plank hold (prone, head +Z, left +X, right -X) with zero reps."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    j = np.zeros((n, 19, 3), dtype=np.float64)
    trem = 0.004 * _lowpass_noise(n, FS_SIM, 3.0, rng)
    body_ang = np.deg2rad(10.0) + trem
    fwd = np.stack([np.zeros(n), np.sin(body_ang), np.cos(body_ang)], axis=-1)
    j[:, 15, :] = np.broadcast_to([0.14 * s, 0.05, -0.88 * s], (n, 3))
    j[:, 18, :] = np.broadcast_to([-0.14 * s, 0.05, -0.88 * s], (n, 3))
    j[:, 14, :] = j[:, 15, :] + d["shin"] * fwd
    j[:, 17, :] = j[:, 18, :] + d["shin"] * fwd
    j[:, 13, :] = j[:, 14, :] + d["thigh"] * fwd
    j[:, 16, :] = j[:, 17, :] + d["thigh"] * fwd
    j[:, 0, :] = 0.5 * (j[:, 13, :] + j[:, 16, :])
    j[:, 1, :] = j[:, 0, :] + d["torso_lower"] * fwd
    j[:, 2, :] = j[:, 1, :] + d["torso_upper"] * fwd
    j[:, 3, :] = j[:, 2, :] + d["neck"] * fwd
    j[:, 4, :] = j[:, 3, :] + d["head"] * fwd
    j[:, 5, :] = j[:, 2, :] + np.array([d["shoulder_half"], 0.0, 0.0])
    j[:, 9, :] = j[:, 2, :] + np.array([-d["shoulder_half"], 0.0, 0.0])

    el = np.broadcast_to([0.22 * s, 0.07, float(j[0, 5, 2])], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
    er = np.broadcast_to([-0.22 * s, 0.07, float(j[0, 9, 2])], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
    wl = el + np.array([-0.04 * s, 0.0, d["forearm"]])
    wr = er + np.array([0.04 * s, 0.0, d["forearm"]])
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr
    dl = _forearm_dorsal(el, wl, np.broadcast_to([0.0, 1.0, 0.0], (n, 3)), np.deg2rad(15.0), is_right=False)
    dr = _forearm_dorsal(er, wr, np.broadcast_to([0.0, 1.0, 0.0], (n, 3)), np.deg2rad(15.0), is_right=True)
    _finish_hands_and_microsway(j, d)
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "floor_mat"}}


HARD_NEGATIVE_SPECS: List[ExerciseSpec] = [
    ExerciseSpec(
        "non_exercise_rest", "Rest / Watch Glance / Idle", "non_exercise", 2.0, False, "non_exercise",
        "Everyday non-rep wrist movement (glancing at Watch, seated rest, subtle walk).",
        _gen_non_exercise_rest,
    ),
    ExerciseSpec(
        "non_exercise_arm_stretch", "Stretching (Shoulder / Overhead / Chest)", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: overhead tricep stretch, cross-body shoulder stretch, chest opener & arm shake-out.",
        _gen_non_exercise_arm_stretch,
    ),
    ExerciseSpec(
        "non_exercise_gym_walk", "Gym Walk + Rack/Unrack Plates", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: rhythmic walking arm swing between stations + bending to load a weight plate.",
        _gen_non_exercise_gym_walk,
    ),
    ExerciseSpec(
        "non_exercise_phone_towel", "Seated Phone Logging + Towel Wipe", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: seated rest logging weight on phone, adjusting Watch, wiping sweat with towel.",
        _gen_non_exercise_phone_towel,
    ),
    ExerciseSpec(
        "non_exercise_bench_pin_adjust", "Adjusting Pin / Bench / Collars", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: bending to move weight-stack pin, adjust bench angle, or clip barbell collars.",
        _gen_non_exercise_bench_pin_adjust,
    ),
    ExerciseSpec(
        "non_exercise_drinking_water", "Drinking Water Between Sets", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: standing rest lifting water bottle to mouth twice with calm opposite arm.",
        _gen_non_exercise_drinking_water,
    ),
    ExerciseSpec(
        "non_exercise_talking_gestures", "Chatting / Hand Gestures", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: talking with irregular hand gestures between sets.",
        _gen_non_exercise_talking_gestures,
    ),
    ExerciseSpec(
        "non_exercise_static_plank", "Isometric Plank Hold", "non_exercise", 2.0, False, "non_exercise",
        "Hard negative: static isometric forearm plank hold with zero reps.",
        _gen_non_exercise_static_plank,
    ),
]
