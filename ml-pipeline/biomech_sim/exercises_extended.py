"""
Extended Biomechanical 3D Exercise Kinematics Library (+12 Flagship Strength Exercises).

Uses exact canonical OpenMotra `exercises.json` IDs and genuinely right-handed world frame
(+X = Left, -X = Right, +Y = Up, +Z = Forward). Imports one-way from `rig.py` & `kinematics.py`.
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


def _gen_tricep_pushdown(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Cable Tricep Pushdown: elbows pinned at ribs, forearms hinge from +48 deg down to -75 deg."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff = tl["phase_l"], _coupled_pr(tl, 0.85)
    pt = _torso_phase(tl)
    pitch = np.deg2rad(10.0 + 3.0 * pt) + 0.008 * cfg.bilateral_asymmetry * _lowpass_noise(n, FS_SIM, 0.8, rng)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    el = j[:, 5, :] + np.array([-0.02 * s, -d["upper_arm"] * 0.96, 0.06 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
    er = j[:, 9, :] + np.array([0.02 * s, -d["upper_arm"] * 0.96, 0.06 * s]) + _add_path_jitter(n, 0.004, cfg, rng)

    ang_l = np.deg2rad(48.0 - 122.0 * pl)
    ang_r = np.deg2rad(48.0 - 122.0 * pr_eff)
    wl = el + d["forearm"] * np.stack([np.full(n, -0.04), np.sin(ang_l), np.cos(ang_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.04), np.sin(ang_r), np.cos(ang_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll = np.deg2rad(65.0 + float(rng.normal(0, 10)))
    dl = _sagittal_dorsal(el, wl, roll, is_right=False)
    dr = _sagittal_dorsal(er, wr, roll, is_right=True)
    _finish_hands_and_microsway(j, d)

    pulley = [0.0, float(j[0, 4, 1] + 0.45 * s), 0.55 * s]
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "cable_bar", "pulley": pulley, "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]},
    }


def _gen_face_pull(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Cable Face Pull: high-pulley rope pulled to forehead with external shoulder rotation."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(-6.0 - 5.0 * pt) + 0.015 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    head_y = j[:, 4, 1]
    wl = np.stack([(0.08 + 0.24 * pl) * s, head_y - (0.06 - 0.08 * pl) * s, (0.56 - 0.44 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = np.stack([-(0.08 + 0.24 * pr) * s, head_y - (0.06 - 0.08 * pr) * s, (0.56 - 0.44 * pr) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(-15.0 + float(rng.normal(0, 10)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.90, 0.20, -0.35], pole_r=[-0.90, 0.20, -0.35],
        roll_l=roll, ref_up=[0.0, 1.0, 0.0],
    )
    pulley = [0.0, float(head_y[0] + 0.05 * s), 1.25 * s]
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "cable_single", "pulley": pulley, "handle_l": j[:, 8, :], "handle_r": j[:, 12, :]},
    }


def _gen_cable_chest_fly(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Cable Chest Fly / Pec Deck: wide hugging horizontal arc bringing hands together in front."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(14.0 + 3.0 * pt) + 0.015 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    reach = (d["upper_arm"] + d["forearm"]) * 0.88
    ang_l = np.deg2rad(5.0 + 76.0 * pl)
    ang_r = np.deg2rad(5.0 + 76.0 * pr)
    sh_y = j[:, 5, 1] - 0.08 * s

    wl = j[:, 5, :] + np.stack([reach * np.cos(ang_l), -0.08 * s - 0.04 * pl * s, reach * np.sin(ang_l)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + np.stack([-reach * np.cos(ang_r), -0.08 * s - 0.04 * pr * s, reach * np.sin(ang_r)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(5.0 + float(rng.normal(0, 8)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.55, -0.15, -0.82], pole_r=[-0.55, -0.15, -0.82],
        roll_l=roll, ref_up=[0.0, 1.0, 0.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "cable_dual",
            "pulley_l": [1.05 * s, float(sh_y[0] + 0.12 * s), -0.15 * s],
            "pulley_r": [-1.05 * s, float(sh_y[0] + 0.12 * s), -0.15 * s],
            "handle_l": j[:, 8, :],
            "handle_r": j[:, 12, :],
        },
    }


def _gen_hammer_curl(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Standing Dumbbell Hammer Curl: strict neutral hammer grip (Watch face stays outward lateral throughout)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    sway = -0.04 * eff * pt + 0.014 * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=sway, pelvis_drop=np.zeros(n), torso_yaw=np.zeros(n))

    sh_flex_l = np.deg2rad(3.0 + 15.0 * pl)
    sh_flex_r = np.deg2rad(3.0 + 15.0 * pr)
    el = j[:, 5, :] + d["upper_arm"] * np.stack([np.full(n, 0.05), -np.cos(sh_flex_l), np.sin(sh_flex_l)], axis=-1)
    er = j[:, 9, :] + d["upper_arm"] * np.stack([np.full(n, -0.05), -np.cos(sh_flex_r), np.sin(sh_flex_r)], axis=-1)

    fa_l = np.deg2rad(-82.0 + 134.0 * pl)
    fa_r = np.deg2rad(-82.0 + 134.0 * pr)
    wl = el + d["forearm"] * np.stack([np.full(n, -0.03), np.sin(fa_l), np.cos(fa_l)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.03), np.sin(fa_r), np.cos(fa_r)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll = np.deg2rad(float(rng.normal(0, 6)))
    dl = _sagittal_dorsal(el, wl, roll, is_right=False)
    dr = _sagittal_dorsal(er, wr, roll, is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_incline_dumbbell_press(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """45-Degree Incline Dumbbell Press: reclined torso, converging vertical-forward press."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_seated_base(n, d, torso_pitch=np.full(n, np.deg2rad(-42.0)), seat_y=0.46)

    wl = np.stack([(0.34 - 0.14 * pl) * s, j[:, 5, 1] + (0.04 + 0.42 * pl) * s, j[:, 5, 2] + (0.14 + 0.12 * pl) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = np.stack([-(0.34 - 0.14 * pr) * s, j[:, 9, 1] + (0.04 + 0.42 * pr) * s, j[:, 9, 2] + (0.14 + 0.12 * pr) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(65.0 + float(rng.normal(0, 8)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.68, -0.62, -0.38], pole_r=[-0.68, -0.62, -0.38],
        roll_l=roll, ref_up=[0.0, 0.0, -1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {
            "type": "dumbbells_seated",
            "seat": [0.0, 0.44, 0.0],
            "backrest": [0.0, 0.72, -0.34],
            "hand_l": j[:, 8, :],
            "hand_r": j[:, 12, :],
        },
    }


def _gen_skull_crusher(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Lying Tricep Extension / Skull Crusher (supine, head -Z): elbows hinge forehead -> up."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr_eff = tl["phase_l"], _coupled_pr(tl, 0.88)
    j = _assemble_supine_base(n, d)

    # Upper arms vertical above shoulders, tilted ~10 deg back toward head (-Z)
    el = j[:, 5, :] + np.array([-0.02 * s, d["upper_arm"] * 0.98, -0.05 * s]) + _add_path_jitter(n, 0.004, cfg, rng)
    er = j[:, 9, :] + np.array([0.02 * s, d["upper_arm"] * 0.98, -0.05 * s]) + _add_path_jitter(n, 0.004, cfg, rng)

    # Bottom (pl=0): bar near forehead (-15 deg from horizontal toward head -Z); Top (pl=1): straight up (+87 deg)
    ang_l = np.deg2rad(-15.0 + 102.0 * pl)
    ang_r = np.deg2rad(-15.0 + 102.0 * pr_eff)
    wl = el + d["forearm"] * np.stack([np.full(n, -0.04), np.sin(ang_l), -np.cos(ang_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.full(n, 0.04), np.sin(ang_r), -np.cos(ang_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll = np.deg2rad(55.0 + float(rng.normal(0, 10)))
    dl = _sagittal_dorsal(el, wl, roll, is_right=False)
    dr = _sagittal_dorsal(er, wr, roll, is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "bench_barbell", "bench_y": 0.46, "bar_l": j[:, 8, :], "bar_r": j[:, 12, :]},
    }


def _gen_dumbbell_tricep_kickback(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Bent-Over Dumbbell Tricep Kickback: upper arm locked horizontal, forearm extends back (-Z)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr = tl["phase_l"], tl["phase_r"]
    j = _assemble_standing_base(n, d, torso_pitch=np.full(n, np.deg2rad(62.0)), pelvis_drop=np.full(n, 0.08 * s), torso_yaw=np.zeros(n))

    el = j[:, 5, :] + np.array([0.04 * s, 0.02 * s, -d["upper_arm"] * 0.96]) + _add_path_jitter(n, 0.004, cfg, rng)
    er = j[:, 9, :] + np.array([-0.04 * s, 0.02 * s, -d["upper_arm"] * 0.96]) + _add_path_jitter(n, 0.004, cfg, rng)

    ang_l = np.deg2rad(-88.0 + 84.0 * pl)
    ang_r = np.deg2rad(-88.0 + 84.0 * pr)
    wl = el + d["forearm"] * np.stack([np.zeros(n), np.sin(ang_l), -np.cos(ang_l)], axis=-1)
    wr = er + d["forearm"] * np.stack([np.zeros(n), np.sin(ang_r), -np.cos(ang_r)], axis=-1)
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr

    roll = np.deg2rad(float(rng.normal(0, 8)))
    dl = _sagittal_dorsal(el, wl, roll, is_right=False)
    dr = _sagittal_dorsal(er, wr, roll, is_right=True)
    _finish_hands_and_microsway(j, d)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_rear_delt_fly(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Bent-Over Rear Delt Fly: torso hinged 55 deg, arms sweep wide laterally up (singularity-free Z-thumb)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    pl, pr, eff = tl["phase_l"], tl["phase_r"], tl["effort"]
    pt = _torso_phase(tl)
    pitch = np.deg2rad(55.0 - 4.0 * pt) + 0.015 * eff * _lowpass_noise(n, FS_SIM, 1.0, rng)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=np.full(n, 0.08 * s), torso_yaw=np.zeros(n))

    reach = (d["upper_arm"] + d["forearm"]) * 0.92
    abd_l = np.deg2rad(8.0 + 78.0 * pl)
    abd_r = np.deg2rad(8.0 + 78.0 * pr)
    wl = j[:, 5, :] + reach * np.stack([np.sin(abd_l), -np.cos(abd_l), np.full(n, -0.06)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + reach * np.stack([-np.sin(abd_r), -np.cos(abd_r), np.full(n, -0.06)], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)

    roll = np.deg2rad(-15.0 + float(rng.normal(0, 12)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, 0.30, -0.90], pole_r=[-0.25, 0.30, -0.90],
        roll_l=roll, ref_up=[0.0, 0.0, 1.0],
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]},
    }


def _gen_conventional_deadlift(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Conventional Barbell Deadlift / RDL: deep hip hinge (pl=0 mid-shin -> pl=1 standing tall lockout)."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = _torso_phase(tl)
    pitch = np.deg2rad(56.0 * (1.0 - p))
    drop = 0.28 * s * (1.0 - p)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=drop, torso_yaw=np.zeros(n))

    reach = (d["upper_arm"] + d["forearm"]) * 0.97
    wl = j[:, 5, :] + np.stack([np.full(n, 0.05 * s), np.full(n, -reach), np.full(n, 0.06 * s)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)
    wr = j[:, 9, :] + np.stack([np.full(n, -0.05 * s), np.full(n, -reach), np.full(n, 0.06 * s)], axis=-1) + _add_path_jitter(n, 0.004, cfg, rng)

    roll = np.deg2rad(82.0 + float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.20, 0.0, -0.95], pole_r=[-0.20, 0.0, -0.95],
        roll_l=roll, ref_up=[0.0, 0.0, 1.0],
    )
    bar_l = j[:, 8, :] + np.array([0.42 * s, 0.0, 0.0])
    bar_r = j[:, 12, :] + np.array([-0.42 * s, 0.0, 0.0])
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "barbell", "bar_l": bar_l, "bar_r": bar_r},
    }


def _gen_bodyweight_lunge(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Bodyweight / Dumbbell Lunge: split-stance vertical drop with natural arm balance."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = _torso_phase(tl)
    drop = 0.36 * s * p
    pitch = np.deg2rad(6.0 + 10.0 * p)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=drop, torso_yaw=np.zeros(n))

    j[:, 15, :] = np.broadcast_to([d["hip_half"] * 1.2, 0.04, 0.38 * s], (n, 3))
    j[:, 18, :] = np.broadcast_to([-d["hip_half"] * 1.2, 0.04, -0.40 * s], (n, 3))
    j[:, 14, :], _ = _solve_2bone_ik(j[:, 13, :], j[:, 15, :], np.broadcast_to([0.0, 0.1, 1.0], (n, 3)), d["thigh"], d["shin"])
    j[:, 17, :], _ = _solve_2bone_ik(j[:, 16, :], j[:, 18, :], np.broadcast_to([0.0, -0.3, 1.0], (n, 3)), d["thigh"], d["shin"])

    wl = j[:, 5, :] + np.stack([np.full(n, 0.08 * s), (-0.52 + 0.08 * p) * s, (0.04 + 0.16 * p) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    wr = j[:, 9, :] + np.stack([np.full(n, -0.08 * s), (-0.52 + 0.08 * p) * s, (0.04 + 0.16 * p) * s], axis=-1) + _add_path_jitter(n, 0.008, cfg, rng)
    roll = np.deg2rad(10.0 + float(rng.normal(0, 10)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, -0.30, -0.90], pole_r=[-0.25, -0.30, -0.90],
        roll_l=roll,
    )
    return {"joints": j, "dorsal_l": dl, "dorsal_r": dr, "equipment": {"type": "dumbbells", "hand_l": j[:, 8, :], "hand_r": j[:, 12, :]}}


def _gen_kettlebell_swing(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Kettlebell Swing: ballistic hip hinge driving straight arms from -102 deg to +6 deg."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = _torso_phase(tl)
    pitch = np.deg2rad(48.0 * (1.0 - p) - 4.0 * p)
    drop = 0.16 * s * (1.0 - p)
    j = _assemble_standing_base(n, d, torso_pitch=pitch, pelvis_drop=drop, torso_yaw=np.zeros(n))

    reach = (d["upper_arm"] + d["forearm"]) * 0.96
    ang = np.deg2rad(-102.0 + 108.0 * p)
    mid_sh = 0.5 * (j[:, 5, :] + j[:, 9, :])
    kb_center = mid_sh + reach * np.stack([np.zeros(n), np.sin(ang), np.cos(ang)], axis=-1)
    wl = kb_center + np.array([0.08 * s, 0.0, 0.0]) + _add_path_jitter(n, 0.006, cfg, rng)
    wr = kb_center + np.array([-0.08 * s, 0.0, 0.0]) + _add_path_jitter(n, 0.006, cfg, rng)

    roll = np.deg2rad(82.0 + float(rng.normal(0, 6)))
    dl, dr = apply_arm_ik_and_hands(
        j, d, wl, wr,
        pole_l=[0.25, -0.60, -0.75], pole_r=[-0.25, -0.60, -0.75],
        roll_l=roll,
    )
    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "kettlebell", "pos": 0.5 * (j[:, 8, :] + j[:, 12, :])},
    }


def _gen_pull_up(tl: Dict[str, Any], cfg: HumanizationConfig, rng: np.random.Generator) -> Dict[str, Any]:
    """Bodyweight Pull-Up: hands locked on overhead bar while body pulls vertically +0.44 m."""
    n = tl["n"]
    s = cfg.arm_length_scale
    d = _body_dims(s)
    p = _torso_phase(tl)
    bar_y = 2.15 * s

    sh_y = bar_y - (0.54 - 0.44 * p) * s
    pelvis_y = sh_y - (d["torso_lower"] + d["torso_upper"])
    j = np.zeros((n, 19, 3), dtype=np.float64)
    sway_z = -0.06 * p * s
    j[:, 0, :] = np.stack([np.zeros(n), pelvis_y, np.full(n, sway_z)], axis=-1)
    j[:, 1, :] = j[:, 0, :] + np.array([0.0, d["torso_lower"], 0.02 * s])
    j[:, 2, :] = j[:, 1, :] + np.array([0.0, d["torso_upper"], 0.02 * s])
    j[:, 3, :] = j[:, 2, :] + np.array([0.0, d["neck"], 0.0])
    j[:, 4, :] = j[:, 3, :] + np.array([0.0, d["head"], 0.0])
    j[:, 5, :] = j[:, 2, :] + np.array([d["shoulder_half"], 0.0, 0.0])
    j[:, 9, :] = j[:, 2, :] + np.array([-d["shoulder_half"], 0.0, 0.0])

    j[:, 13, :] = j[:, 0, :] + np.array([d["hip_half"], 0.0, 0.0])
    j[:, 16, :] = j[:, 0, :] + np.array([-d["hip_half"], 0.0, 0.0])
    j[:, 14, :] = j[:, 13, :] + np.array([0.0, -d["thigh"] * 0.92, 0.14 * s])
    j[:, 17, :] = j[:, 16, :] + np.array([0.0, -d["thigh"] * 0.92, 0.14 * s])
    j[:, 15, :] = j[:, 14, :] + np.array([-0.03 * s, -d["shin"] * 0.68, -0.28 * s])
    j[:, 18, :] = j[:, 17, :] + np.array([0.03 * s, -d["shin"] * 0.68, -0.28 * s])

    hw = 0.34 * s
    wl = np.broadcast_to([hw, bar_y - 0.04, 0.05 * s], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
    wr = np.broadcast_to([-hw, bar_y - 0.04, 0.05 * s], (n, 3)) + _add_path_jitter(n, 0.002, cfg, rng)
    el, wl = _solve_2bone_ik(j[:, 5, :], wl, np.broadcast_to([0.82, -0.45, 0.35], (n, 3)), d["upper_arm"], d["forearm"])
    er, wr = _solve_2bone_ik(j[:, 9, :], wr, np.broadcast_to([-0.82, -0.45, 0.35], (n, 3)), d["upper_arm"], d["forearm"])
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr
    j[:, 8, :] = wl + np.array([0.0, 0.05, 0.0])
    j[:, 12, :] = wr + np.array([0.0, 0.05, 0.0])

    roll = np.deg2rad(82.0 + float(rng.normal(0, 6)))
    dl = _forearm_dorsal(el, wl, np.broadcast_to([0.0, 0.0, -1.0], (n, 3)), roll, is_right=False)
    dr = _forearm_dorsal(er, wr, np.broadcast_to([0.0, 0.0, -1.0], (n, 3)), roll, is_right=True)

    return {
        "joints": j, "dorsal_l": dl, "dorsal_r": dr,
        "equipment": {"type": "pullup_bar", "bar_l": [0.65 * s, bar_y, 0.05 * s], "bar_r": [-0.65 * s, bar_y, 0.05 * s]},
    }


EXTENDED_SPECS: List[ExerciseSpec] = [
    ExerciseSpec(
        "tricep_pushdown", "Cable Tricep Pushdown", "machine_cable", 2.0, True, None,
        "Standing high-pulley tricep pushdown with elbows pinned at ribs & stack stop.",
        _gen_tricep_pushdown,
    ),
    ExerciseSpec(
        "face_pull", "Cable Face Pull", "machine_cable", 2.2, True, "rear_delt_fly",
        "Standing high-pulley rope face pull to forehead with external rotation.",
        _gen_face_pull,
    ),
    ExerciseSpec(
        "cable_chest_fly", "Cable Chest Fly / Pec Deck", "machine_cable", 2.4, True, None,
        "Wide horizontal cable hug arc bringing hands together in front of sternum.",
        _gen_cable_chest_fly,
    ),
    ExerciseSpec(
        "hammer_curl", "Dumbbell Hammer Curl", "free_weight", 2.1, False, "dumbbell_bicep_curl",
        "Standing neutral hammer-grip curl with Watch glass facing laterally throughout.",
        _gen_hammer_curl,
    ),
    ExerciseSpec(
        "incline_dumbbell_press", "Incline Dumbbell Press (45°)", "free_weight", 2.4, False, "barbell_bench_press",
        "45-degree incline bench converging dumbbell press.",
        _gen_incline_dumbbell_press,
    ),
    ExerciseSpec(
        "skull_crusher", "Lying Tricep Extension (Skull Crusher)", "free_weight", 2.2, False, "skull_crusher",
        "Supine bench EZ-bar skull crusher with upper arms locked vertical.",
        _gen_skull_crusher,
    ),
    ExerciseSpec(
        "dumbbell_tricep_kickback", "Dumbbell Tricep Kickback", "free_weight", 1.9, False, "dumbbell_tricep_kickback",
        "Bent-over tricep kickback extending forearm straight back along torso.",
        _gen_dumbbell_tricep_kickback,
    ),
    ExerciseSpec(
        "rear_delt_fly", "Bent-Over Rear Delt Fly", "free_weight", 2.1, False, "rear_delt_fly",
        "Hinged rear-delt dumbbell reverse fly sweeping wide laterally.",
        _gen_rear_delt_fly,
    ),
    ExerciseSpec(
        "conventional_deadlift", "Conventional Barbell Deadlift", "free_weight", 2.7, False, None,
        "Standing hip-hinge barbell deadlift with vertical hanging arms.",
        _gen_conventional_deadlift,
    ),
    ExerciseSpec(
        "bodyweight_lunge", "Bodyweight / Dumbbell Lunge", "bodyweight", 2.2, False, "bodyweight_lunge",
        "Split-stance vertical lunge drop and drive with natural arm balance.",
        _gen_bodyweight_lunge,
    ),
    ExerciseSpec(
        "kettlebell_swing", "Kettlebell Swing", "free_weight", 1.5, False, "kettlebell_swing",
        "Ballistic hip-hinge pendulum kettlebell swing to chest height.",
        _gen_kettlebell_swing,
    ),
    ExerciseSpec(
        "pull_up", "Pull-Up", "bodyweight", 2.3, False, "lat_pulldown",
        "Overhead bar pull-up with hands fixed and vertical torso pull.",
        _gen_pull_up,
    ),
]
