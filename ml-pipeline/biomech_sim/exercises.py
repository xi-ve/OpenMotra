"""
Core Biomechanical 3D Exercise Kinematics Library (19 Flagship Strength Lifts + Registry Assembly).

Uses exact canonical OpenMotra `exercises.json` IDs and genuinely right-handed world frame
(+X = Left, -X = Right, +Y = Up, +Z = Forward). Clean one-way imports (zero circular imports!).
"""

from __future__ import annotations

from typing import Any, Dict, List

import numpy as np

from .exercises_extended import EXTENDED_SPECS
from .hard_negatives import HARD_NEGATIVE_SPECS
from .kinematics import FS_SIM, HumanizationConfig, _lowpass_noise, normalize_vec
from .rig import (
    ExerciseSpec,
    _add_path_jitter,
    _assemble_seated_base,
    _assemble_standing_base,
    _assemble_supine_base,
    _body_dims,
    _coupled_pr,
    _finish_hands_and_microsway,
    _forearm_dorsal,
    _sagittal_dorsal,
    _solve_2bone_ik,
    _torso_phase,
    apply_arm_ik_and_hands,
)


# ---------------------------------------------------------------------------
# 1-10: High-Value Gym Machines, Cables, Preacher & Forearm Lifts
# ---------------------------------------------------------------------------

def _gen_machine_tricep_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Seated Machine Tricep Dip/Press: elbows high & pinned back, pushing handles straight down."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    sway = 0.04 * eff * (0.5 + 0.5 * cfg.fatigue_slowdown) + 0.015 * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_seated_base(n, d, torso_pitch=0.14 + sway)

    arc_l = np.deg2rad(28.0 - 78.0 * pl)
    arc_r = np.deg2rad(28.0 - 78.0 * pr)
    piv_l = j[:, 5, :] + np.array([0.08 * s, -0.18 * s, -0.22 * s])
    piv_r = j[:, 9, :] + np.array([-0.08 * s, -0.18 * s, -0.22 * s])
    arm_r = 0.44 * s

    wl = piv_l + np.stack([np.zeros(n), arm_r * np.sin(arc_l), arm_r * np.cos(arc_l)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = piv_r + np.stack([np.zeros(n), arm_r * np.sin(arc_r), arm_r * np.cos(arc_r)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)

    roll = np.deg2rad(15.0 + float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, 0.35, -0.90], pole_r=[-0.25, 0.35, -0.90],
        roll_l=roll, ref_up=[0.0, 0.3, 1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "machine_levers",
            "seat": [0.0, 0.46, 0.0],
            "backrest": [0.0, 0.78, -0.16],
            "pivot_l": piv_l[0].tolist(),
            "pivot_r": piv_r[0].tolist(),
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


def _gen_preacher_curl(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """EZ-Bar Preacher Curl: upper arms pinned on 45-deg preacher pad, curling semi-supinated EZ-bar."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff = tl["phase_l"], _coupled_pr(tl, 0.85)
    pt = _torso_phase(tl)
    bar_tilt = 0.025 * cfg.bilateral_asymmetry * _lowpass_noise(n, FS_SIM, 1.4, rng)
    j = _assemble_seated_base(n, d, torso_pitch=0.22 + 0.02 * pt)

    el = j[:, 5, :] + np.array([-0.02 * s, -0.20 * s, 0.24 * s]) + _add_path_jitter(n, 0.003, cfg, rng)
    er = j[:, 9, :] + np.array([0.02 * s, -0.20 * s, 0.24 * s]) + _add_path_jitter(n, 0.003, cfg, rng)

    ang_l = np.deg2rad(-42.0 + 110.0 * pl)
    ang_r = np.deg2rad(-42.0 + 110.0 * pr_eff) + bar_tilt
    wl = el + d["forearm"] * np.stack([np.full(n, -0.06), np.sin(ang_l), np.cos(ang_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.06), np.sin(ang_r), np.cos(ang_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll_base = -58.0 + float(rng.normal(0, 7))
    roll_delta = float(rng.normal(0, 4)) * cfg.bilateral_asymmetry
    dl = _sagittal_dorsal(el, wl, np.deg2rad(roll_base), is_right=False)
    dr = _sagittal_dorsal(er, wr, np.deg2rad(roll_base + roll_delta), is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "preacher_bar",
            "seat": [0.0, 0.46, 0.0],
            "pad_top": [0.0, float(j[0, 5, 1] - 0.06 * s), float(j[0, 5, 2] + 0.14 * s)],
            "pad_bot": [0.0, float(j[0, 5, 1] - 0.30 * s), float(j[0, 5, 2] + 0.36 * s)],
            "bar_l": j[:, 8, :],
            "bar_r": j[:, 12, :],
        },
    }


def _gen_cable_v_handle_seated_row(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Cable V-Handle Seated Row: narrow neutral V-grip pulled horizontally to lower sternum."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff, eff = tl["phase_l"], _coupled_pr(tl, 0.85), tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(12.0 - 16.0 * pt) + 0.04 * eff * _lowpass_noise(n, FS_SIM, 1.2, rng)
    j = _assemble_seated_base(n, d, torso_pitch=pitch, seat_y=0.44)

    wl = np.stack([np.full(n, 0.075 * s), (0.76 + 0.03 * pl) * s, (0.56 - 0.36 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = np.stack([np.full(n, -0.075 * s), (0.76 + 0.03 * pr_eff) * s, (0.56 - 0.36 * pr_eff) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.35, -0.45, -0.82], pole_r=[-0.35, -0.45, -0.82],
        roll_l=roll, ref_up=[0.0, 1.0, 0.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "cable_single",
            "seat": [0.0, 0.42, 0.0],
            "pulley": [0.0, 0.78 * s, 1.25 * s],
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


def _gen_machine_chest_press_impl(
    tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator, incline_lift_m: float = 0.0
) -> Dict[str, Any]:
    """Seated Machine Chest Press (flat or slight upward incline lever press)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    pitch_deg = -14.0 if incline_lift_m > 0.01 else -4.6
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, np.deg2rad(pitch_deg)))

    wl = np.stack([
        (0.34 - 0.10 * pl) * s,
        j[:, 5, 1] + (-0.06 + (0.03 + incline_lift_m) * pl) * s,
        (0.14 + (0.38 - 0.04 * (incline_lift_m > 0.01)) * pl) * s,
    ], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = np.stack([
        -(0.34 - 0.10 * pr) * s,
        j[:, 9, 1] + (-0.06 + (0.03 + incline_lift_m) * pr) * s,
        (0.14 + (0.38 - 0.04 * (incline_lift_m > 0.01)) * pr) * s,
    ], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)

    roll = np.deg2rad(75.0 + float(rng.normal(0, 8)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.85, -0.35, -0.40], pole_r=[-0.85, -0.35, -0.40],
        roll_l=roll, ref_up=[0.0, 1.0, 0.0],
    )
    piv_l = [float(j[0, 5, 0] + 0.18 * s), float(j[0, 5, 1] + 0.35 * s), -0.18 * s]
    piv_r = [float(j[0, 9, 0] - 0.18 * s), float(j[0, 9, 1] + 0.35 * s), -0.18 * s]
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "machine_levers",
            "seat": [0.0, 0.46, 0.0],
            "backrest": [0.0, 0.80, -0.16],
            "pivot_l": piv_l,
            "pivot_r": piv_r,
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


def _gen_machine_chest_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    return _gen_machine_chest_press_impl(tl, cfg, rng, incline_lift_m=0.0)


def _gen_cable_lat_pulldown_impl(
    tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator,
    grip_width_m: float, pronation_deg: float, back_lean_deg: float,
) -> Dict[str, Any]:
    """Shared biomechanical engine for Wide Hammer, V-Grip, and Classic Pronated Lat Pulldowns."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff, eff = tl["phase_l"], _coupled_pr(tl, 0.85), tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(-back_lean_deg * (0.4 + 0.6 * pt)) + 0.025 * eff * _lowpass_noise(n, FS_SIM, 1.1, rng)
    j = _assemble_seated_base(n, d, torso_pitch=pitch, seat_y=0.45)

    sh_y = j[:, 5, 1]
    hw = grip_width_m * 0.5 * s
    wl = np.stack([hw * (1.0 + 0.08 * pl), sh_y + (0.50 - 0.54 * pl) * s, (0.12 + 0.08 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = np.stack([-hw * (1.0 + 0.08 * pr_eff), sh_y + (0.50 - 0.54 * pr_eff) * s, (0.12 + 0.08 * pr_eff) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    lat_p = 0.80 if grip_width_m > 0.35 else 0.35
    roll = np.deg2rad(pronation_deg + float(rng.normal(0, 7)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[lat_p, -0.55, 0.25], pole_r=[-lat_p, -0.55, 0.25],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    pulley = [0.0, float(sh_y[0] + 0.92 * s), 0.14 * s]
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "cable_bar",
            "seat": [0.0, 0.44, 0.0],
            "pulley": pulley,
            "bar_l": j[:, 8, :],
            "bar_r": j[:, 12, :],
        },
    }


def _gen_cable_lat_pulldown_wide_hammer(tl, cfg, rng):
    return _gen_cable_lat_pulldown_impl(tl, cfg, rng, grip_width_m=0.62, pronation_deg=12.0, back_lean_deg=10.0)


def _gen_cable_lat_pulldown_v_grip(tl, cfg, rng):
    return _gen_cable_lat_pulldown_impl(tl, cfg, rng, grip_width_m=0.16, pronation_deg=0.0, back_lean_deg=14.0)


def _gen_lat_pulldown_classic(tl, cfg, rng):
    return _gen_cable_lat_pulldown_impl(tl, cfg, rng, grip_width_m=0.68, pronation_deg=82.0, back_lean_deg=11.0)


def _gen_forearm_curl_impl(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator, is_reverse: bool) -> Dict[str, Any]:
    """Seated Dumbbell Forearm Curl (palms up) / Reverse-Grip Forearm Curl (palms down)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, 0.28), seat_y=0.46)

    el = j[:, 14, :] + np.array([0.0, 0.06 * s, -0.18 * s]) + _add_path_jitter(n, 0.002, cfg, rng)
    er = j[:, 17, :] + np.array([0.0, 0.06 * s, -0.18 * s]) + _add_path_jitter(n, 0.002, cfg, rng)

    fa_pitch_l = np.deg2rad(-4.0 + 16.0 * pl)
    fa_pitch_r = np.deg2rad(-4.0 + 16.0 * pr)
    wl = el + d["forearm"] * np.stack([np.zeros(n), np.sin(fa_pitch_l), np.cos(fa_pitch_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.zeros(n), np.sin(fa_pitch_r), np.cos(fa_pitch_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    wrist_ang_l = np.deg2rad(-30.0 + 68.0 * pl)
    wrist_ang_r = np.deg2rad(-30.0 + 68.0 * pr)
    j[:, 8, :] = wl + d["hand"] * np.stack([np.zeros(n), np.sin(wrist_ang_l), np.cos(wrist_ang_l)], axis=-1)
    j[:, 12, :] = wr + d["hand"] * np.stack([np.zeros(n), np.sin(wrist_ang_r), np.cos(wrist_ang_r)], axis=-1)

    base_roll = 85.0 if is_reverse else -85.0
    roll_l = np.deg2rad(base_roll + 8.0 * np.sin(np.pi * pl))
    roll_r = np.deg2rad(base_roll + 8.0 * np.sin(np.pi * pr))
    dl = _forearm_dorsal(el, wl, np.broadcast_to([0.0, 1.0, 0.0], (n, 3)), roll_l, is_right=False)
    dr = _forearm_dorsal(er, wr, np.broadcast_to([0.0, 1.0, 0.0], (n, 3)), roll_r, is_right=True)
    tilt_dir = np.array([0.0, 0.0, -1.0 if is_reverse else 1.0])
    dl = normalize_vec(dl + (0.28 * np.sin(wrist_ang_l))[:, None] * tilt_dir)
    dr = normalize_vec(dr + (0.28 * np.sin(wrist_ang_r))[:, None] * tilt_dir)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells_seated", "seat": [0.0, 0.44, 0.0], "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_dumbbell_forearm_curl(tl, cfg, rng):
    return _gen_forearm_curl_impl(tl, cfg, rng, is_reverse=False)


def _gen_dumbbell_reverse_forearm_curl(tl, cfg, rng):
    return _gen_forearm_curl_impl(tl, cfg, rng, is_reverse=True)


def _gen_machine_hammer_shoulder_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Seated Machine Hammer-Grip Shoulder Press: neutral palms-in vertical converging press."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, -0.06))

    sh_y = j[:, 5, 1]
    wl = np.stack([(0.28 - 0.06 * pl) * s, sh_y + (0.04 + 0.44 * pl) * s, (0.16 - 0.06 * pl) * s], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = np.stack([-(0.28 - 0.06 * pr) * s, sh_y + (0.04 + 0.44 * pr) * s, (0.16 - 0.06 * pr) * s], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)

    roll = np.deg2rad(float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.55, -0.75, 0.35], pole_r=[-0.55, -0.75, 0.35],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    piv_l = [float(j[0, 5, 0] + 0.16 * s), float(j[0, 5, 1] - 0.25 * s), -0.22 * s]
    piv_r = [float(j[0, 9, 0] - 0.16 * s), float(j[0, 9, 1] - 0.25 * s), -0.22 * s]
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "machine_levers",
            "seat": [0.0, 0.46, 0.0],
            "backrest": [0.0, 0.80, -0.16],
            "pivot_l": piv_l,
            "pivot_r": piv_r,
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


def _gen_chest_supported_row(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Chest-Supported Machine Row: torso locked at incline against chest pad, rigid horizontal row."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, 0.28), seat_y=0.48)

    wl = np.stack([(0.22 + 0.08 * pl) * s, j[:, 5, 1] - (0.14 - 0.02 * pl) * s, (0.56 - 0.36 * pl) * s], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = np.stack([-(0.22 + 0.08 * pr) * s, j[:, 9, 1] - (0.14 - 0.02 * pr) * s, (0.56 - 0.36 * pr) * s], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)

    roll = np.deg2rad(10.0 + float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.55, -0.35, -0.75], pole_r=[-0.55, -0.35, -0.75],
        roll_l=roll, ref_up=[0.0, 1.0, 0.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "machine_levers",
            "seat": [0.0, 0.46, 0.0],
            "backrest": [0.0, 0.85, 0.24],
            "pivot_l": [0.30 * s, 1.10 * s, 0.65 * s],
            "pivot_r": [-0.30 * s, 1.10 * s, 0.65 * s],
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


# ---------------------------------------------------------------------------
# 11-19: Real-Dataset Validation Lifts (MM-Fit & RecoFit Calibration)
# ---------------------------------------------------------------------------

def _gen_dumbbell_bicep_curl(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Dumbbell Bicep Curl with natural hammer -> supinated forearm twist (matches MM-Fit!)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    sway = -0.05 * eff * pt + 0.015 * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    sh_flex_l = np.deg2rad(4.0 + 18.0 * pl)
    sh_flex_r = np.deg2rad(4.0 + 18.0 * pr)
    el = j[:, 5, :] + d["upper_arm"] * np.stack([np.full(n, 0.06), -np.cos(sh_flex_l), np.sin(sh_flex_l)], axis=-1)
    er = j[:, 9, :] + d["upper_arm"] * np.stack([np.full(n, -0.06), -np.cos(sh_flex_r), np.sin(sh_flex_r)], axis=-1)

    fa_l = np.deg2rad(-84.0 + 122.0 * pl)
    fa_r = np.deg2rad(-84.0 + 122.0 * pr)
    wl = el + d["forearm"] * np.stack([np.full(n, -0.04), np.sin(fa_l), np.cos(fa_l)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.04), np.sin(fa_r), np.cos(fa_r)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    dl = _sagittal_dorsal(el, wl, np.deg2rad(-6.0 - 34.0 * pl), is_right=False)
    dr = _sagittal_dorsal(er, wr, np.deg2rad(-6.0 - 34.0 * pr), is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_barbell_bench_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Supine Barbell Bench Press on flat bench (head -Z, feet +Z) with realistic J-curve."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff = tl["phase_l"], _coupled_pr(tl, 0.90)
    j = _assemble_supine_base(n, d)

    y_base = j[:, 2, 1] + 0.14 * s
    bar_y_l = y_base + 0.40 * s * pl
    bar_y_r = y_base + 0.40 * s * pr_eff
    # J-curve: chest touch slightly toward feet (+Z), lockout back toward shoulders/head (-Z)
    bar_z = j[:, 2, 2] + 0.10 * s - 0.09 * s * pl
    grip_hw = 0.36 * s

    wl = np.stack([np.full(n, grip_hw), bar_y_l, bar_z], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = np.stack([np.full(n, -grip_hw), bar_y_r, bar_z], axis=-1) + _add_path_jitter(n, 0.005, cfg, rng)

    roll = np.deg2rad(80.0 + float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.65, -0.55, 0.50], pole_r=[-0.65, -0.55, 0.50],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "bench_barbell", "bench_y": 0.46, "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]},
    }


def _gen_overhead_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Dumbbell/Barbell Overhead Press (matches MM-Fit dumbbell_shoulder_press!)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    sway = -0.04 * pt + 0.015 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    sh_y = j[:, 5, 1]
    wl = np.stack([(0.32 - 0.10 * pl) * s, sh_y + (0.08 + 0.46 * pl) * s, (0.06 - 0.05 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = np.stack([-(0.32 - 0.10 * pr) * s, sh_y + (0.08 + 0.46 * pr) * s, (0.06 - 0.05 * pr) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(68.0 + float(rng.normal(0, 8)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.65, -0.70, 0.28], pole_r=[-0.65, -0.70, 0.28],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_barbell_row(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Bent-Over Dumbbell/Barbell Row (torso hinged 45 deg, arms pull vertically to lower ribs)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(44.0 - 5.0 * pt) + 0.025 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=np.full(n, 0.08 * s), torso_yaw=np.zeros(n))

    wl = j[:, 5, :] + np.stack([np.full(n, 0.05 * s), (-0.54 + 0.34 * pl) * s, (0.06 - 0.14 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + np.stack([np.full(n, -0.05 * s), (-0.54 + 0.34 * pr) * s, (0.06 - 0.14 * pr) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(20.0 + float(rng.normal(0, 10)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, 0.70, -0.65], pole_r=[-0.25, 0.70, -0.65],
        roll_l=roll, ref_up=[0.0, 0.0, 1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_lateral_raise(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Dumbbell Lateral Raise: arms sweep out laterally to 90 deg in scapular plane (MM-Fit match!)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    sway = 0.03 * pt + 0.015 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    abd_l = np.deg2rad(10.0 + 78.0 * pl)
    abd_r = np.deg2rad(10.0 + 78.0 * pr)
    reach = (d["upper_arm"] + d["forearm"]) * 0.94

    wl = j[:, 5, :] + reach * np.stack([np.sin(abd_l), -np.cos(abd_l), np.full(n, 0.16)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + reach * np.stack([-np.sin(abd_r), -np.cos(abd_r), np.full(n, 0.16)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    # Singularity-free ref_up=[0,0,1] (thumbs forward -> Watch glass smoothly rotates outward -> UP at 90 deg!)
    roll = np.deg2rad(-18.0 + float(rng.normal(0, 7)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, 0.15, -0.92], pole_r=[-0.25, 0.15, -0.92],
        roll_l=roll, ref_up=[0.0, 0.0, 1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_overhead_tricep_extension(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Overhead Dumbbell Tricep Extension: upper arms fixed vertically beside ears, elbows hinge behind head."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_standing_base(n, d, torso_pitch=np.full(n, 0.03), pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    el = j[:, 5, :] + np.array([-0.04 * s, d["upper_arm"] * 0.96, 0.04 * s]) + _add_path_jitter(n, 0.005, cfg, rng)
    er = j[:, 9, :] + np.array([0.04 * s, d["upper_arm"] * 0.96, 0.04 * s]) + _add_path_jitter(n, 0.005, cfg, rng)

    ang_l = np.deg2rad(-45.0 + 132.0 * pl)
    ang_r = np.deg2rad(-45.0 + 132.0 * pr)
    wl = el + d["forearm"] * np.stack([np.full(n, -0.06), np.sin(ang_l), -np.cos(ang_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.06), np.sin(ang_r), -np.cos(ang_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll = np.deg2rad(-18.0 + float(rng.normal(0, 8)))
    dl = _sagittal_dorsal(el, wl, roll, is_right=False)
    dr = _sagittal_dorsal(er, wr, roll, is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_push_up(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Push-Up: prone plank (head +Z, toes -Z, left +X, right -X), hands anchored on floor."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = 1.0 - _torso_phase(tl)
    j = np.zeros((n, 19, 3), dtype=np.float64)

    ankle_l = np.broadcast_to([0.14 * s, 0.06, -0.85 * s], (n, 3))
    ankle_r = np.broadcast_to([-0.14 * s, 0.06, -0.85 * s], (n, 3))
    body_ang = np.deg2rad(8.0 + 18.0 * p)
    fwd = np.stack([np.zeros(n), np.sin(body_ang), np.cos(body_ang)], axis=-1)

    j[:, 15, :], j[:, 18, :] = ankle_l, ankle_r
    j[:, 14, :] = ankle_l + d["shin"] * fwd
    j[:, 17, :] = ankle_r + d["shin"] * fwd
    j[:, 13, :] = j[:, 14, :] + d["thigh"] * fwd
    j[:, 16, :] = j[:, 17, :] + d["thigh"] * fwd
    j[:, 0, :] = 0.5 * (j[:, 13, :] + j[:, 16, :])
    j[:, 1, :] = j[:, 0, :] + d["torso_lower"] * fwd
    j[:, 2, :] = j[:, 1, :] + d["torso_upper"] * fwd
    j[:, 3, :] = j[:, 2, :] + d["neck"] * fwd
    j[:, 4, :] = j[:, 3, :] + d["head"] * fwd

    j[:, 5, :] = j[:, 2, :] + np.array([d["shoulder_half"], 0.0, 0.0])
    j[:, 9, :] = j[:, 2, :] + np.array([-d["shoulder_half"], 0.0, 0.0])

    hand_z = float(j[0, 2, 2])
    wl = np.broadcast_to([0.28 * s, 0.05, hand_z], (n, 3)) + _add_path_jitter(n, 0.001, cfg, rng)
    wr = np.broadcast_to([-0.28 * s, 0.05, hand_z], (n, 3)) + _add_path_jitter(n, 0.001, cfg, rng)
    el, wl = _solve_2bone_ik(j[:, 5, :], wl, np.broadcast_to([0.55, 0.20, -0.80], (n, 3)), d["upper_arm"], d["forearm"])
    er, wr = _solve_2bone_ik(j[:, 9, :], wr, np.broadcast_to([-0.55, 0.20, -0.80], (n, 3)), d["upper_arm"], d["forearm"])
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr
    j[:, 8, :] = wl + np.array([0.0, -0.02, d["hand"]])
    j[:, 12, :] = wr + np.array([0.0, -0.02, d["hand"]])

    roll = np.deg2rad(80.0 + float(rng.normal(0, 6)))
    dl = _forearm_dorsal(el, wl, np.broadcast_to([0.0, 0.0, 1.0], (n, 3)), roll, is_right=False)
    dr = _forearm_dorsal(er, wr, np.broadcast_to([0.0, 0.0, 1.0], (n, 3)), roll, is_right=True)
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "floor_mat"}}


def _gen_barbell_back_squat(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Barbell Back Squat: hands on bar across upper traps, vertical hip/knee drive."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = _torso_phase(tl)
    drop = 0.44 * s * p
    pitch = np.deg2rad(6.0 + 26.0 * p)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=drop, torso_yaw=np.zeros(n))

    wl = j[:, 5, :] + np.array([0.14 * s, 0.08 * s, -0.04 * s]) + _add_path_jitter(n, 0.005, cfg, rng)
    wr = j[:, 9, :] + np.array([-0.14 * s, 0.08 * s, -0.04 * s]) + _add_path_jitter(n, 0.005, cfg, rng)

    roll = np.deg2rad(78.0 + float(rng.normal(0, 8)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.35, -0.80, -0.45], pole_r=[-0.35, -0.80, -0.45],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    bar_l = j[:, 5, :] + np.array([0.68 * s, 0.08 * s, -0.04 * s])
    bar_r = j[:, 9, :] + np.array([-0.68 * s, 0.08 * s, -0.04 * s])
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "barbell", "bar_l": bar_l, "bar_r": bar_r},
    }


# ---------------------------------------------------------------------------
# Flagship Registry (19 Core + 12 Extended + 8 Hard Negatives = 39 Flagships)
# ---------------------------------------------------------------------------

CORE_SPECS: List[ExerciseSpec] = [
    ExerciseSpec("machine_tricep_press", "Machine Tricep Press", "machine_cable", 2.2, True, "chest_dip",
                 "Seated guided lever tricep dip/press with neutral grip & weight-stack bottom stop.", _gen_machine_tricep_press),
    ExerciseSpec("preacher_curl", "EZ-Bar Preacher Curl", "machine_cable", 2.5, False, "dumbbell_bicep_curl",
                 "Elbows pinned on 45° preacher pad curling semi-supinated EZ-bar along fixed arc.", _gen_preacher_curl),
    ExerciseSpec("cable_v_handle_seated_row", "Cable V-Handle Seated Row", "machine_cable", 2.3, True, "barbell_row",
                 "Seated horizontal narrow V-grip cable pull with slight torso rhythm & stack stop.", _gen_cable_v_handle_seated_row),
    ExerciseSpec("machine_chest_press", "Machine Chest Press", "machine_cable", 2.4, True, "barbell_bench_press",
                 "Seated converging horizontal chest press lever machine with pronated grip.", _gen_machine_chest_press),
    ExerciseSpec("cable_lat_pulldown_wide_hammer", "Cable Lat Pulldown (Wide Hammer)", "machine_cable", 2.3, True, "lat_pulldown",
                 "Wide neutral-grip overhead cable lat pulldown with weight-stack clank.", _gen_cable_lat_pulldown_wide_hammer),
    ExerciseSpec("cable_lat_pulldown_v_grip", "Cable Lat Pulldown (V-Grip Narrow)", "machine_cable", 2.2, True, "lat_pulldown",
                 "Narrow neutral V-handle lat pulldown pulled down to sternum.", _gen_cable_lat_pulldown_v_grip),
    ExerciseSpec("dumbbell_forearm_curl", "Dumbbell Forearm Curl", "machine_cable", 1.7, False, None,
                 "Seated supinated wrist flexion curl with forearms supported on thighs.", _gen_dumbbell_forearm_curl),
    ExerciseSpec("dumbbell_reverse_forearm_curl", "Dumbbell Reverse-Grip Forearm Curl", "machine_cable", 1.7, False, None,
                 "Seated pronated wrist extension curl with Watch face up.", _gen_dumbbell_reverse_forearm_curl),
    ExerciseSpec("machine_hammer_shoulder_press", "Machine Hammer-Grip Shoulder Press", "machine_cable", 2.4, True, "overhead_press",
                 "Seated converging neutral-grip overhead shoulder press lever machine.", _gen_machine_hammer_shoulder_press),
    ExerciseSpec("chest_supported_row", "Chest-Supported Machine Row", "machine_cable", 2.3, True, "barbell_row",
                 "Chest-locked horizontal machine row with zero torso sway.", _gen_chest_supported_row),
    ExerciseSpec("dumbbell_bicep_curl", "Dumbbell Bicep Curl", "free_weight", 2.1, False, "dumbbell_bicep_curl",
                 "Standing dumbbell bicep curl with natural neutral-to-supinated forearm twist.", _gen_dumbbell_bicep_curl),
    ExerciseSpec("barbell_bench_press", "Barbell Bench Press", "free_weight", 2.5, False, "barbell_bench_press",
                 "Supine flat-bench barbell press with pronated grip and subtle J-curve.", _gen_barbell_bench_press),
    ExerciseSpec("overhead_press", "Overhead Press", "free_weight", 2.3, False, "overhead_press",
                 "Standing pronated dumbbell/barbell vertical shoulder press.", _gen_overhead_press),
    ExerciseSpec("barbell_row", "Barbell / Dumbbell Row", "free_weight", 2.0, False, "barbell_row",
                 "Bent-over 45° hinged row pulling vertically to lower ribs.", _gen_barbell_row),
    ExerciseSpec("lat_pulldown", "Lat Pulldown (Wide Pronated)", "machine_cable", 2.3, True, "lat_pulldown",
                 "Classic wide pronated-grip cable lat pulldown.", _gen_lat_pulldown_classic),
    ExerciseSpec("lateral_raise", "Lateral Raise", "free_weight", 2.4, False, "lateral_raise",
                 "Standing pronated dumbbell lateral raise to 90° abduction.", _gen_lateral_raise),
    ExerciseSpec("overhead_tricep_extension", "Overhead Tricep Extension", "free_weight", 2.1, False, "overhead_tricep_extension",
                 "Standing overhead tricep extension hinging elbows behind head.", _gen_overhead_tricep_extension),
    ExerciseSpec("push_up", "Push-Up", "bodyweight", 1.7, False, "push_up",
                 "Bodyweight push-up with hands anchored on floor and plank pivot.", _gen_push_up),
    ExerciseSpec("barbell_back_squat", "Barbell Back Squat", "free_weight", 2.3, False, "barbell_back_squat",
                 "Barbell back squat with hands on bar across traps and hip/knee drive.", _gen_barbell_back_squat),
]

ALL_SPECS: List[ExerciseSpec] = CORE_SPECS + EXTENDED_SPECS + HARD_NEGATIVE_SPECS
EXERCISE_SPECS: Dict[str, ExerciseSpec] = {s.exercise_id: s for s in ALL_SPECS}
