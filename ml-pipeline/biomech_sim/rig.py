"""
Right-Handed 3D Articulated Skeleton Rig, 2-Bone Analytical Arm IK, and Forearm Dorsal Helpers.

World coordinate convention (genuinely right-handed, Y-up, meters):
  +X : Lifter's LEFT   (side_sign = +1)
  -X : Lifter's RIGHT  (side_sign = -1)
  +Y : Up
  +Z : Forward (direction lifter faces)

Shared base module imported one-way by `exercises.py`, `exercises_extended.py`,
`hard_negatives.py`, and `catalog_compiler.py` (zero circular imports!).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Callable, Dict, Optional, Sequence, Tuple

import numpy as np

from .kinematics import (
    FS_SIM,
    HumanizationConfig,
    _lowpass_noise,
    normalize_vec,
    rodrigues_batch,
)


@dataclass(frozen=True)
class ExerciseSpec:
    exercise_id: str
    name: str
    category: str                      # "machine_cable" | "free_weight" | "bodyweight" | "non_exercise"
    default_tempo_s: float
    has_weight_stack: bool
    real_dataset_match: Optional[str]  # Matching REAL_CLASSES_18 label for live sim-to-real comparison
    description: str
    generator: Callable[[Dict[str, Any], HumanizationConfig, np.random.Generator], Dict[str, Any]]
    active_arms: str = "both"          # "both" | "left" | "right" | "alternating"


def _body_dims(scale: float) -> Dict[str, float]:
    return {
        "shoulder_half": 0.205 * scale,
        "hip_half": 0.115 * scale,
        "upper_arm": 0.315 * scale,
        "forearm": 0.265 * scale,
        "hand": 0.085 * scale,
        "torso_lower": 0.25 * scale,
        "torso_upper": 0.27 * scale,
        "neck": 0.11 * scale,
        "head": 0.13 * scale,
        "thigh": 0.43 * scale,
        "shin": 0.42 * scale,
    }


def _solve_2bone_ik(
    shoulder: np.ndarray,
    target_wrist: np.ndarray,
    pole_hint: np.ndarray,
    l1: float,
    l2: float,
) -> Tuple[np.ndarray, np.ndarray]:
    """Exact analytical 2-bone arm IK (shoulder -> elbow -> wrist) with soft reach clamping."""
    vec = target_wrist - shoulder
    dist = np.linalg.norm(vec, axis=-1, keepdims=True)
    max_reach = (l1 + l2) * 0.992
    min_reach = abs(l1 - l2) + 0.03
    clamped_d = np.clip(dist, min_reach, max_reach)
    dir_u = vec / np.maximum(dist, 1e-6)
    wrist = shoulder + dir_u * clamped_d

    cos_a = np.clip(
        (l1 * l1 + clamped_d[..., 0] ** 2 - l2 * l2) / (2.0 * l1 * clamped_d[..., 0]),
        -1.0,
        1.0,
    )
    sin_a = np.sqrt(np.maximum(0.0, 1.0 - cos_a * cos_a))

    pole = pole_hint - np.sum(pole_hint * dir_u, axis=-1, keepdims=True) * dir_u
    pole_n = np.linalg.norm(pole, axis=-1, keepdims=True)
    fallback = np.broadcast_to(np.array([0.0, -1.0, 0.0]), pole.shape)
    pole_u = np.where(pole_n > 1e-5, pole / np.maximum(pole_n, 1e-5), fallback)

    elbow = shoulder + l1 * (cos_a[..., None] * dir_u + sin_a[..., None] * pole_u)
    return elbow, wrist


def forearm_dorsal(
    elbow: np.ndarray,
    wrist: np.ndarray,
    ref_up: np.ndarray,
    roll_rad: np.ndarray | float,
    is_right: bool,
) -> np.ndarray:
    """
    Anatomical dorsal normal (back of wrist / Watch glass normal) in RIGHT-HANDED human frame:
      roll_rad = 0      -> Neutral / Hammer grip (thumb toward ref_up; Watch glass outward: +X left, -X right)
      roll_rad = +pi/2  -> Pronated grip (palms away/down; Watch glass rotates toward +ref_up)
      roll_rad = -pi/2  -> Supinated grip (palms toward face/up; Watch glass rotates toward -ref_up)
    """
    distal = normalize_vec(wrist - elbow)
    thumb = normalize_vec(ref_up - np.sum(ref_up * distal, axis=-1, keepdims=True) * distal)
    # Check: distal=(0,0,+1), thumb=(0,+1,0):
    #   Left  (is_right=False): thumb x distal = (+1, 0, 0) = +X (outward left!)
    #   Right (is_right=True):  distal x thumb = (-1, 0, 0) = -X (outward right!)
    dorsal_neutral = np.cross(distal, thumb) if is_right else np.cross(thumb, distal)
    dorsal_neutral = normalize_vec(dorsal_neutral)

    # Pronation (+roll_rad) turns dorsal TOWARD +thumb:
    #   Left  (+X -> +Y around +Z): +angle
    #   Right (-X -> +Y around +Z): -angle
    angle = np.broadcast_to(np.asarray(roll_rad, dtype=np.float64), (len(distal),))
    signed_angle = -angle if is_right else angle
    R_roll = rodrigues_batch(distal, signed_angle)
    return normalize_vec(np.einsum("tij,tj->ti", R_roll, dorsal_neutral))


_forearm_dorsal = forearm_dorsal


def _sagittal_dorsal(
    elbow: np.ndarray,
    wrist: np.ndarray,
    roll_rad: np.ndarray | float,
    is_right: bool,
) -> np.ndarray:
    """Singularity-free dorsal normal for forearms sweeping in the Y-Z sagittal plane (right-handed)."""
    n = len(elbow)
    dist = normalize_vec(wrist - elbow)
    lat_base = np.array([-1.0, 0.0, 0.0] if is_right else [1.0, 0.0, 0.0], dtype=np.float64)
    lat = normalize_vec(lat_base[None, :] - np.sum(lat_base[None, :] * dist, axis=-1, keepdims=True) * dist)
    ang = np.broadcast_to(np.asarray(roll_rad, dtype=np.float64), (n,))
    signed = -ang if is_right else ang
    return normalize_vec(np.einsum("tij,tj->ti", rodrigues_batch(dist, signed), lat))


def _assemble_standing_base(
    n: int,
    dims: Dict[str, float],
    torso_pitch: np.ndarray,     # rad forward lean (>0 leans chest toward +Z)
    pelvis_drop: np.ndarray,     # meters downward hip drop
    torso_yaw: np.ndarray,       # rad yaw around +Y
) -> np.ndarray:
    """Right-handed standing skeleton (+X = Left, -X = Right, +Y = Up, +Z = Forward)."""
    j = np.zeros((n, 19, 3), dtype=np.float64)
    leg_h = dims["thigh"] + dims["shin"]
    pelvis_y = leg_h - pelvis_drop
    pelvis_z = -0.35 * pelvis_drop
    j[:, 0, :] = np.stack([np.zeros(n), pelvis_y, pelvis_z], axis=-1)

    sp, cp = np.sin(torso_pitch), np.cos(torso_pitch)
    sy, cy = np.sin(torso_yaw), np.cos(torso_yaw)

    up_torso = np.stack([sp * sy, cp, sp * cy], axis=-1)
    # Right-handed rotation of +X (left) around +Y by yaw: (cos y, 0, -sin y)
    left_vec = np.stack([cy, np.zeros(n), -sy], axis=-1)

    j[:, 1, :] = j[:, 0, :] + dims["torso_lower"] * up_torso
    j[:, 2, :] = j[:, 1, :] + dims["torso_upper"] * up_torso
    j[:, 3, :] = j[:, 2, :] + dims["neck"] * up_torso
    j[:, 4, :] = j[:, 3, :] + dims["head"] * np.stack([0.25 * sp * sy, np.ones(n), 0.25 * sp * cy], axis=-1)

    j[:, 5, :] = j[:, 2, :] + dims["shoulder_half"] * left_vec   # l_shoulder (+X)
    j[:, 9, :] = j[:, 2, :] - dims["shoulder_half"] * left_vec   # r_shoulder (-X)

    j[:, 13, :] = j[:, 0, :] + dims["hip_half"] * left_vec       # l_hip (+X)
    j[:, 16, :] = j[:, 0, :] - dims["hip_half"] * left_vec       # r_hip (-X)
    stance = dims["hip_half"] * 1.35
    j[:, 15, :] = np.broadcast_to(np.array([stance, 0.04, 0.0]), (n, 3))
    j[:, 18, :] = np.broadcast_to(np.array([-stance, 0.04, 0.0]), (n, 3))

    knee_pole_l = np.broadcast_to(np.array([0.15, 0.0, 1.0]), (n, 3))
    knee_pole_r = np.broadcast_to(np.array([-0.15, 0.0, 1.0]), (n, 3))
    j[:, 14, :], _ = _solve_2bone_ik(j[:, 13, :], j[:, 15, :], knee_pole_l, dims["thigh"], dims["shin"])
    j[:, 17, :], _ = _solve_2bone_ik(j[:, 16, :], j[:, 18, :], knee_pole_r, dims["thigh"], dims["shin"])
    return j


def _assemble_seated_base(
    n: int,
    dims: Dict[str, float],
    torso_pitch: np.ndarray,     # rad (+ leans forward toward +Z, - leans back)
    seat_y: float = 0.48,
) -> np.ndarray:
    """Right-handed seated skeleton (+X = Left, -X = Right, +Y = Up, +Z = Forward)."""
    j = np.zeros((n, 19, 3), dtype=np.float64)
    j[:, 0, :] = np.broadcast_to(np.array([0.0, seat_y, 0.0]), (n, 3))

    sp, cp = np.sin(torso_pitch), np.cos(torso_pitch)
    up_torso = np.stack([np.zeros(n), cp, sp], axis=-1)
    left_vec = np.broadcast_to(np.array([1.0, 0.0, 0.0]), (n, 3))

    j[:, 1, :] = j[:, 0, :] + dims["torso_lower"] * up_torso
    j[:, 2, :] = j[:, 1, :] + dims["torso_upper"] * up_torso
    j[:, 3, :] = j[:, 2, :] + dims["neck"] * up_torso
    j[:, 4, :] = j[:, 3, :] + dims["head"] * np.stack([np.zeros(n), np.ones(n), 0.2 * sp], axis=-1)

    j[:, 5, :] = j[:, 2, :] + dims["shoulder_half"] * left_vec
    j[:, 9, :] = j[:, 2, :] - dims["shoulder_half"] * left_vec

    j[:, 13, :] = j[:, 0, :] + dims["hip_half"] * left_vec
    j[:, 16, :] = j[:, 0, :] - dims["hip_half"] * left_vec
    j[:, 14, :] = np.broadcast_to(np.array([dims["hip_half"] * 1.25, seat_y - 0.02, dims["thigh"] * 0.96]), (n, 3))
    j[:, 17, :] = np.broadcast_to(np.array([-dims["hip_half"] * 1.25, seat_y - 0.02, dims["thigh"] * 0.96]), (n, 3))
    j[:, 15, :] = np.broadcast_to(np.array([dims["hip_half"] * 1.25, 0.04, dims["thigh"] * 0.98]), (n, 3))
    j[:, 18, :] = np.broadcast_to(np.array([-dims["hip_half"] * 1.25, 0.04, dims["thigh"] * 0.98]), (n, 3))
    return j


def _assemble_supine_base(n: int, dims: Dict[str, float], bench_y: float = 0.46) -> np.ndarray:
    """
    Right-handed supine skeleton lying face-up on flat bench:
      head toward -Z, feet toward +Z, face/chest +Y -> Left shoulder = +X, Right shoulder = -X.
      Check: (+X_left) x (-Z_head) = (+Y_front) [det = +1, exact right-handed rotation of standing!]
    """
    j = np.zeros((n, 19, 3), dtype=np.float64)
    j[:, 0, :] = np.broadcast_to(np.array([0.0, bench_y + 0.08, 0.15]), (n, 3))
    j[:, 1, :] = np.broadcast_to(np.array([0.0, bench_y + 0.10, 0.15 - dims["torso_lower"]]), (n, 3))
    j[:, 2, :] = np.broadcast_to(np.array([0.0, bench_y + 0.11, 0.15 - dims["torso_lower"] - dims["torso_upper"]]), (n, 3))
    j[:, 3, :] = j[:, 2, :] + np.array([0.0, 0.0, -dims["neck"]])
    j[:, 4, :] = j[:, 3, :] + np.array([0.0, 0.02, -dims["head"]])

    j[:, 5, :] = j[:, 2, :] + np.array([dims["shoulder_half"], 0.0, 0.0])
    j[:, 9, :] = j[:, 2, :] + np.array([-dims["shoulder_half"], 0.0, 0.0])
    j[:, 13, :] = j[:, 0, :] + np.array([dims["hip_half"], 0.0, 0.0])
    j[:, 16, :] = j[:, 0, :] + np.array([-dims["hip_half"], 0.0, 0.0])
    j[:, 14, :] = np.broadcast_to(np.array([dims["hip_half"] * 1.4, bench_y + 0.02, 0.15 + dims["thigh"]]), (n, 3))
    j[:, 17, :] = np.broadcast_to(np.array([-dims["hip_half"] * 1.4, bench_y + 0.02, 0.15 + dims["thigh"]]), (n, 3))
    j[:, 15, :] = np.broadcast_to(np.array([dims["hip_half"] * 1.5, 0.04, 0.15 + dims["thigh"] + 0.05]), (n, 3))
    j[:, 18, :] = np.broadcast_to(np.array([-dims["hip_half"] * 1.5, 0.04, 0.15 + dims["thigh"] + 0.05]), (n, 3))
    return j


def _finish_hands_and_microsway(j: np.ndarray, dims: Dict[str, float]) -> None:
    """Extends wrist -> hand tips along forearm distal direction."""
    dl = normalize_vec(j[:, 7, :] - j[:, 6, :])
    dr = normalize_vec(j[:, 11, :] - j[:, 10, :])
    j[:, 8, :] = j[:, 7, :] + dims["hand"] * dl
    j[:, 12, :] = j[:, 11, :] + dims["hand"] * dr


def _add_path_jitter(n: int, scale_m: float, cfg: HumanizationConfig, rng: np.random.Generator) -> np.ndarray:
    """Smooth low-frequency human motor path variability (zero when bilateral_asymmetry == 0)."""
    if scale_m <= 1e-5 or cfg.bilateral_asymmetry <= 1e-5:
        return np.zeros((n, 3))
    amp = scale_m * cfg.bilateral_asymmetry
    return np.stack([_lowpass_noise(n, FS_SIM, 1.8, rng) * amp for _ in range(3)], axis=-1)


def _coupled_pr(tl: Dict[str, Any], coupling: float = 0.85) -> np.ndarray:
    """Couples right-arm phase to rigid bar/handle only for bilateral lifts (never unilateral/alternating)."""
    if tl.get("active_arms", "both") != "both":
        return tl["phase_r"]
    return coupling * tl["phase_l"] + (1.0 - coupling) * tl["phase_r"]


def _torso_phase(tl: Dict[str, Any]) -> np.ndarray:
    """Representative torso-rhythm phase respecting unilateral vs bilateral motion."""
    aa = tl.get("active_arms", "both")
    if aa == "left":
        return tl["phase_l"]
    if aa == "right":
        return tl["phase_r"]
    return 0.5 * (tl["phase_l"] + tl["phase_r"])


def apply_arm_ik_and_hands(
    j: np.ndarray,
    dims: Dict[str, float],
    wl: np.ndarray,
    wr: np.ndarray,
    pole_l: Sequence[float],
    pole_r: Sequence[float],
    roll_l: np.ndarray | float,
    roll_r: Optional[np.ndarray | float] = None,
    ref_up: Optional[Sequence[float]] = None,
) -> Tuple[np.ndarray, np.ndarray]:
    """
    Shared 2-bone IK + wrist dorsal normal + hand tip helper for both arms.
    If `ref_up` is None, uses singularity-free `_sagittal_dorsal`; otherwise `forearm_dorsal`.
    Returns (dorsal_l, dorsal_r) and populates joints 6, 7, 8, 10, 11, 12 in-place.
    """
    n = j.shape[0]
    if roll_r is None:
        roll_r = roll_l
    pl_arr = np.broadcast_to(np.asarray(pole_l, dtype=np.float64), (n, 3))
    pr_arr = np.broadcast_to(np.asarray(pole_r, dtype=np.float64), (n, 3))
    el, wl = _solve_2bone_ik(j[:, 5, :], wl, pl_arr, dims["upper_arm"], dims["forearm"])
    er, wr = _solve_2bone_ik(j[:, 9, :], wr, pr_arr, dims["upper_arm"], dims["forearm"])
    j[:, 6, :], j[:, 7, :] = el, wl
    j[:, 10, :], j[:, 11, :] = er, wr
    if ref_up is None:
        dl = _sagittal_dorsal(el, wl, roll_l, is_right=False)
        dr = _sagittal_dorsal(er, wr, roll_r, is_right=True)
    else:
        ru = np.broadcast_to(np.asarray(ref_up, dtype=np.float64), (n, 3))
        dl = forearm_dorsal(el, wl, ru, roll_l, is_right=False)
        dr = forearm_dorsal(er, wr, ru, roll_r, is_right=True)
    _finish_hands_and_microsway(j, dims)
    return dl, dr
