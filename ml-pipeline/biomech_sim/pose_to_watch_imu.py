"""
General 3D Pose Trajectory (T, J, 3) -> Right-Handed 50 Hz Apple Watch CMDeviceMotion Converter.

Supports standard 3D human pose layouts:
  - `mediapipe33`: MediaPipe Pose 33 world landmarks (optional hand landmarks for dorsal orientation)
  - `coco17`:      COCO-17 3D keypoints
  - `smpl24`:      SMPL 24 body joints

Zero duplicated watch-frame kinematics math: directly delegates sensor frame construction,
SO(3) angular velocity, Apple CoreMotion sign convention, anti-aliased 200 -> 50 Hz decimation,
and left-wrist crown-right canonicalization to `biomech_sim.kinematics.extract_watch_track`
and forearm dorsal orientation to `biomech_sim.rig.forearm_dorsal`.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any, Dict, Mapping, Optional, Tuple

import numpy as np
from scipy.interpolate import CubicSpline

from .kinematics import (
    FS_OUT,
    FS_SIM,
    HumanizationConfig,
    WatchTrack,
    extract_watch_track,
    normalize_vec,
)
from .rig import forearm_dorsal


@dataclass(frozen=True)
class JointLayoutSpec:
    name: str
    num_joints: int
    l_shoulder: int
    r_shoulder: int
    l_elbow: int
    r_elbow: int
    l_wrist: int
    r_wrist: int
    l_hip: int
    r_hip: int
    l_pinky: Optional[int] = None
    r_pinky: Optional[int] = None
    l_index: Optional[int] = None
    r_index: Optional[int] = None


JOINT_LAYOUTS: Mapping[str, JointLayoutSpec] = {
    "mediapipe33": JointLayoutSpec(
        name="mediapipe33",
        num_joints=33,
        l_shoulder=11,
        r_shoulder=12,
        l_elbow=13,
        r_elbow=14,
        l_wrist=15,
        r_wrist=16,
        l_hip=23,
        r_hip=24,
        l_pinky=17,
        r_pinky=18,
        l_index=19,
        r_index=20,
    ),
    "coco17": JointLayoutSpec(
        name="coco17",
        num_joints=17,
        l_shoulder=5,
        r_shoulder=6,
        l_elbow=7,
        r_elbow=8,
        l_wrist=9,
        r_wrist=10,
        l_hip=11,
        r_hip=12,
    ),
    "smpl24": JointLayoutSpec(
        name="smpl24",
        num_joints=24,
        l_shoulder=16,
        r_shoulder=17,
        l_elbow=18,
        r_elbow=19,
        l_wrist=20,
        r_wrist=21,
        l_hip=1,
        r_hip=2,
    ),
}

SUPPORTED_LAYOUTS = tuple(JOINT_LAYOUTS.keys())

# Canonical 19-joint indices from `biomech_sim.kinematics.JOINT_NAMES`
_SIM19_L_SHOULDER, _SIM19_L_ELBOW, _SIM19_L_WRIST, _SIM19_L_HAND = 5, 6, 7, 8
_SIM19_R_SHOULDER, _SIM19_R_ELBOW, _SIM19_R_WRIST, _SIM19_R_HAND = 9, 10, 11, 12
_SIM19_L_HIP, _SIM19_R_HIP = 13, 16


def sim_joints19_to_layout(
    joints19: np.ndarray,
    layout_name: str,
    *,
    include_hand_landmarks: bool = True,
) -> np.ndarray:
    """
    Maps a 19-joint OpenMotra simulator skeleton `(T, 19, 3)` into a target pose layout
    (`mediapipe33`, `coco17`, or `smpl24`) with shape `(T, spec.num_joints, 3)`.
    """
    if layout_name not in JOINT_LAYOUTS:
        raise ValueError(f"Unsupported layout_name={layout_name!r}; expected one of {SUPPORTED_LAYOUTS}")
    j19 = np.asarray(joints19, dtype=np.float64)
    if j19.ndim != 3 or j19.shape[1] != 19 or j19.shape[2] != 3:
        raise ValueError(f"Expected joints19 shape (T, 19, 3), got {j19.shape}")

    spec = JOINT_LAYOUTS[layout_name]
    out = np.zeros((len(j19), spec.num_joints, 3), dtype=np.float64)
    out[:, spec.l_shoulder] = j19[:, _SIM19_L_SHOULDER]
    out[:, spec.r_shoulder] = j19[:, _SIM19_R_SHOULDER]
    out[:, spec.l_elbow] = j19[:, _SIM19_L_ELBOW]
    out[:, spec.r_elbow] = j19[:, _SIM19_R_ELBOW]
    out[:, spec.l_wrist] = j19[:, _SIM19_L_WRIST]
    out[:, spec.r_wrist] = j19[:, _SIM19_R_WRIST]
    out[:, spec.l_hip] = j19[:, _SIM19_L_HIP]
    out[:, spec.r_hip] = j19[:, _SIM19_R_HIP]
    if include_hand_landmarks and spec.l_pinky is not None and spec.l_index is not None:
        # Sagittal-mirror-consistent hand landmarks (pinky outward, index inward)
        out[:, spec.l_pinky] = j19[:, _SIM19_L_HAND] + np.array([0.03, 0.0, 0.0])
        out[:, spec.l_index] = j19[:, _SIM19_L_HAND] + np.array([-0.03, 0.0, 0.0])
        out[:, spec.r_pinky] = j19[:, _SIM19_R_HAND] + np.array([-0.03, 0.0, 0.0])
        out[:, spec.r_index] = j19[:, _SIM19_R_HAND] + np.array([0.03, 0.0, 0.0])
    return out


@dataclass
class PoseWatchIMUResult:
    """Converted 50 Hz Apple Watch CMDeviceMotion signals from a 3D pose trajectory."""

    side: str
    is_crown_left: bool
    layout: str
    fs: float
    timestamps: np.ndarray       # (T50,) seconds
    user_accel: np.ndarray       # (3, T50) canonical userAcceleration (g)
    gravity: np.ndarray          # (3, T50) canonical unit gravity vector
    rotation_rate: np.ndarray    # (3, T50) canonical rotationRate (rad/s)
    canonical9: np.ndarray       # (9, T50) [userAccel, rotationRate, gravity]
    stream9: np.ndarray          # (9, T50) raw Watch frame before canonicalization
    watch_track: WatchTrack
    metadata: Dict[str, Any]


def _reorient_world_frame(joints: np.ndarray, up_axis: str) -> np.ndarray:
    """Maps input 3D coordinates into OpenMotra's right-handed Y-up frame (+X left, +Y up, +Z forward)."""
    if up_axis == "+y":
        return joints
    if up_axis == "-y":
        # Right-handed R_x(pi): (x, -y, -z), det = +1
        out = joints.copy()
        out[..., 1] = -out[..., 1]
        out[..., 2] = -out[..., 2]
        return out
    if up_axis == "+z":
        # Right-handed R_x(-pi/2): (x, z, -y), det = +1
        out = np.empty_like(joints)
        out[..., 0] = joints[..., 0]
        out[..., 1] = joints[..., 2]
        out[..., 2] = -joints[..., 1]
        return out
    raise ValueError(f"Unsupported up_axis={up_axis!r} (expected '+y', '-y', or '+z')")


def _resample_trajectory_to_200hz(arr: np.ndarray, src_fps: float) -> Tuple[np.ndarray, int]:
    """
    Smoothly resamples (T_in, ...) trajectory from `src_fps` to exact `FS_SIM = 200.0 Hz`
    using C2-smooth cubic splines so second derivatives (linear accelerations) are artifact-free.
    """
    t_in = arr.shape[0]
    if t_in < 2:
        raise ValueError(f"Trajectory requires at least 2 frames, got {t_in}")
    dur = (t_in - 1) / float(src_fps)
    n200 = max(20, int(math.floor(dur * FS_SIM)) + 1)
    if abs(src_fps - FS_SIM) < 1e-6 and t_in >= 20:
        return arr.astype(np.float64, copy=True), t_in

    x_old = np.arange(t_in, dtype=np.float64) / float(src_fps)
    x_new = np.arange(n200, dtype=np.float64) / FS_SIM
    x_new = np.clip(x_new, 0.0, x_old[-1])

    flat = arr.reshape(t_in, -1).astype(np.float64)
    if t_in >= 4:
        cs = CubicSpline(x_old, flat, axis=0, bc_type="natural")
        out_flat = cs(x_new)
    else:
        out_flat = np.column_stack([np.interp(x_new, x_old, flat[:, c]) for c in range(flat.shape[1])])
    return out_flat.reshape((n200,) + arr.shape[1:]), n200


def _estimate_dorsal_normal(
    joints_200: np.ndarray,
    spec: JointLayoutSpec,
    side: str,
    forearm_roll_rad: float = 0.0,
    use_hand_landmarks: bool = True,
) -> np.ndarray:
    """
    Estimates sagittal-mirror-consistent dorsal wrist normal (back of wrist / Watch glass normal).

    Uses MediaPipe hand landmarks (index/pinky) when available and non-degenerate; otherwise
    computes an anatomical arm-plane + torso-up reference and delegates to `rig.forearm_dorsal`.
    """
    is_right = (side == "right")
    sh = joints_200[:, spec.r_shoulder if is_right else spec.l_shoulder, :]
    el = joints_200[:, spec.r_elbow if is_right else spec.l_elbow, :]
    wr = joints_200[:, spec.r_wrist if is_right else spec.l_wrist, :]
    n = len(el)

    distal = normalize_vec(wr - el)
    u_arm = normalize_vec(sh - el)

    # Mirror-invariant torso up reference (midline points have x -> -x mirrored to same midline!)
    mid_sh = 0.5 * (joints_200[:, spec.l_shoulder, :] + joints_200[:, spec.r_shoulder, :])
    mid_hip = 0.5 * (joints_200[:, spec.l_hip, :] + joints_200[:, spec.r_hip, :])
    torso_vec = mid_sh - mid_hip
    torso_norm = np.linalg.norm(torso_vec, axis=-1, keepdims=True)
    world_up = np.broadcast_to(np.array([0.0, 1.0, 0.0], dtype=np.float64), (n, 3))
    torso_up = np.where(torso_norm > 0.05, torso_vec / np.maximum(torso_norm, 1e-6), world_up)

    # Avoid collinearity when distal aligns with torso_up (blend mirror-invariant [0, 0, -1])
    world_back = np.broadcast_to(np.array([0.0, 0.0, -1.0], dtype=np.float64), (n, 3))
    align = np.abs(np.sum(torso_up * distal, axis=-1, keepdims=True))
    w_back = np.clip((align - 0.85) / 0.12, 0.0, 1.0)
    fallback_up = normalize_vec((1.0 - w_back) * torso_up + w_back * world_back)

    sin_elbow = np.linalg.norm(np.cross(u_arm, distal), axis=-1, keepdims=True)
    w_arm = np.clip((sin_elbow - 0.15) / 0.25, 0.0, 1.0)
    ref_up = normalize_vec(w_arm * u_arm + (1.0 - w_arm) * fallback_up)

    dorsal_fallback = forearm_dorsal(el, wr, ref_up, roll_rad=forearm_roll_rad, is_right=is_right)

    if use_hand_landmarks and spec.l_pinky is not None and spec.l_index is not None:
        pky = joints_200[:, spec.r_pinky if is_right else spec.l_pinky, :]
        idx = joints_200[:, spec.r_index if is_right else spec.l_index, :]
        hand_dir = 0.5 * (idx + pky) - wr
        pinky_to_index = idx - pky
        raw_hand_dorsal = (
            np.cross(hand_dir, pinky_to_index) if is_right else np.cross(pinky_to_index, hand_dir)
        )
        hd_norm = np.linalg.norm(raw_hand_dorsal, axis=-1, keepdims=True)
        valid = hd_norm > 1e-4
        if np.any(valid):
            d_hand = np.where(valid, raw_hand_dorsal / np.maximum(hd_norm, 1e-6), dorsal_fallback)
            return normalize_vec(d_hand)

    return dorsal_fallback


def _estimate_effort_envelope(wrist_200: np.ndarray) -> np.ndarray:
    """Computes a smooth [0, 1] effort envelope from 200 Hz wrist speed for optional humanization."""
    dt = 1.0 / FS_SIM
    vel = np.linalg.norm(np.gradient(wrist_200, dt, axis=0), axis=-1)
    return np.clip(vel / 1.5, 0.0, 1.0)


def pose_sequence_to_watch_imu(
    joints: np.ndarray,
    layout: str = "mediapipe33",
    fps: float = 30.0,
    side: str = "left",
    is_crown_left: bool = False,
    up_axis: str = "+y",
    forearm_roll_rad: float = 0.0,
    use_hand_landmarks: bool = True,
    humanize: bool = False,
    mount_offset_deg: float = 0.0,
    load_tremor: float = 0.0,
    strap_wobble: float = 0.0,
    sensor_noise: float = 0.0,
    seed: int = 42,
) -> PoseWatchIMUResult:
    """
    Converts a 3D joint trajectory `(T, J, 3)` in meters into a canonical 50 Hz Apple Watch
    `CMDeviceMotion` signal by calling `biomech_sim.kinematics.extract_watch_track` directly.

    Args:
        joints: (T, J, 3) 3D joint coordinates in meters.
        layout: Joint layout name (`"mediapipe33"`, `"coco17"`, or `"smpl24"`).
        fps: Source pose sampling rate in Hz (e.g., 30.0, 50.0, 60.0, 120.0).
        side: `"left"` or `"right"` wrist.
        is_crown_left: Whether Digital Crown is oriented on the left (`R_z(pi)` chassis rotation).
        up_axis: Input coordinate vertical axis (`"+y"`, `"-y"`, or `"+z"`).
        forearm_roll_rad: Forearm pronation (+pi/2) / supination (-pi/2) when hand landmarks absent.
        use_hand_landmarks: Use index/pinky landmarks for dorsal normal if layout provides them.
        humanize: If True and noise/tremor/mount params are 0, applies realistic Watch defaults.
        mount_offset_deg: Watch strap tilt jitter std (degrees).
        load_tremor: Physiological tremor intensity (0..1).
        strap_wobble: Soft-tissue / strap compliance intensity (0..1).
        sensor_noise: Real-IMU residual noise scale (0..1).
        seed: Random seed for reproducible Watch humanization.
    """
    if layout not in JOINT_LAYOUTS:
        raise ValueError(f"Unsupported layout={layout!r}; expected one of {SUPPORTED_LAYOUTS}")
    if side not in ("left", "right"):
        raise ValueError(f"Unsupported side={side!r}; expected 'left' or 'right'")
    if fps <= 0:
        raise ValueError(f"fps must be positive, got {fps}")

    arr = np.asarray(joints, dtype=np.float64)
    spec = JOINT_LAYOUTS[layout]
    if arr.ndim != 3 or arr.shape[2] != 3 or arr.shape[1] != spec.num_joints:
        raise ValueError(
            f"Expected joints shape (T, {spec.num_joints}, 3) for layout={layout!r}, got {arr.shape}"
        )
    if not np.all(np.isfinite(arr)):
        raise ValueError("Input joints contain NaN or Inf values")

    arr_yup = _reorient_world_frame(arr, up_axis=up_axis)
    joints_200, n200 = _resample_trajectory_to_200hz(arr_yup, src_fps=fps)

    is_right = (side == "right")
    elbow_200 = joints_200[:, spec.r_elbow if is_right else spec.l_elbow, :]
    wrist_200 = joints_200[:, spec.r_wrist if is_right else spec.l_wrist, :]
    dorsal_200 = _estimate_dorsal_normal(
        joints_200,
        spec=spec,
        side=side,
        forearm_roll_rad=forearm_roll_rad,
        use_hand_landmarks=use_hand_landmarks,
    )

    if humanize:
        mount_deg = mount_offset_deg if mount_offset_deg > 0 else 5.0
        tremor = load_tremor if load_tremor > 0 else 0.25
        wobble = strap_wobble if strap_wobble > 0 else 0.20
        noise = sensor_noise if sensor_noise > 0 else 0.30
    else:
        mount_deg = mount_offset_deg
        tremor = load_tremor
        wobble = strap_wobble
        noise = sensor_noise

    effort_200 = _estimate_effort_envelope(wrist_200) if (tremor > 0 or wobble > 0) else np.zeros(n200, dtype=np.float64)
    clank_200 = np.zeros(n200, dtype=np.float64)

    cfg = HumanizationConfig(
        exercise_id="pose_to_watch_imu",
        load_tremor=float(tremor),
        strap_wobble=float(wobble),
        mount_offset_deg=float(mount_deg),
        sensor_noise=float(noise),
        left_crown_left=bool(is_crown_left) if not is_right else False,
        right_crown_left=bool(is_crown_left) if is_right else True,
        seed=int(seed),
    )
    rng = np.random.default_rng(seed)

    track = extract_watch_track(
        side=side,
        elbow_200=elbow_200,
        wrist_200=wrist_200,
        dorsal_200=dorsal_200,
        effort_200=effort_200,
        clank_200=clank_200,
        is_crown_left=is_crown_left,
        cfg=cfg,
        rng=rng,
    )

    n50 = track.canonical9.shape[1]
    timestamps = (np.arange(n50, dtype=np.float64) / FS_OUT).astype(np.float32)
    user_accel = track.canonical9[0:3].copy()
    rotation_rate = track.canonical9[3:6].copy()
    gravity = track.canonical9[6:9].copy()
    grav_norms = np.linalg.norm(gravity, axis=0)

    metadata: Dict[str, Any] = {
        "layout": layout,
        "side": side,
        "is_crown_left": bool(is_crown_left),
        "up_axis": up_axis,
        "source_fps": float(fps),
        "output_fps": FS_OUT,
        "n_frames_in": int(arr.shape[0]),
        "n_frames_out": int(n50),
        "duration_s": round(float(timestamps[-1]) if n50 else 0.0, 3),
        "gravity_norm_mean": round(float(np.mean(grav_norms)), 5),
        "gravity_norm_max_err": round(float(np.max(np.abs(grav_norms - 1.0))), 6),
        "user_accel_rms_g": round(float(np.sqrt(np.mean(np.sum(user_accel ** 2, axis=0)))), 4),
        "rotation_rate_rms_rads": round(float(np.sqrt(np.mean(np.sum(rotation_rate ** 2, axis=0)))), 4),
    }

    return PoseWatchIMUResult(
        side=side,
        is_crown_left=bool(is_crown_left),
        layout=layout,
        fs=FS_OUT,
        timestamps=timestamps,
        user_accel=user_accel,
        gravity=gravity,
        rotation_rate=rotation_rate,
        canonical9=track.canonical9,
        stream9=track.stream9,
        watch_track=track,
        metadata=metadata,
    )


def pose_sequence_to_dual_watch_imu(
    joints: np.ndarray,
    layout: str = "mediapipe33",
    fps: float = 30.0,
    left_crown_left: bool = False,
    right_crown_left: bool = True,
    **kwargs: Any,
) -> Tuple[PoseWatchIMUResult, PoseWatchIMUResult]:
    """Convenience wrapper converting a 3D pose sequence into synchronized Left & Right Watch IMU."""
    seed = int(kwargs.pop("seed", 42))
    left = pose_sequence_to_watch_imu(
        joints, layout=layout, fps=fps, side="left", is_crown_left=left_crown_left, seed=seed, **kwargs
    )
    right = pose_sequence_to_watch_imu(
        joints, layout=layout, fps=fps, side="right", is_crown_left=right_crown_left, seed=seed + 1, **kwargs
    )
    return left, right
