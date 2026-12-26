"""
3D Articulated Human Forward-Kinematics & Dual Apple Watch CMDeviceMotion Simulator.

World coordinate system (genuinely right-handed, meters, Y-up):
  +X : Lifter's LEFT   (viewer-right when facing viewer at +Z)
  +Y : Up              (world gravity = [0, -9.80665, 0])
  +Z : Forward         (direction lifter faces)
  Check: (+X_left) x (+Y_up) = (+Z_forward)  [right-handed!]

Apple Watch sensor coordinate system (exact watchOS CMDeviceMotion):
  Looking at Watch glass with Digital Crown on the RIGHT (`is_crown_left=False`):
    +X : 3 o'clock (Crown side)
    +Y : 12 o'clock (+ulnar / pinky side on BOTH wrists!)
    +Z : Out of glass screen (+dorsal wrist normal)

  Left Wrist (Crown-Right, `is_crown_left=False`):
    +X_L = +distal (elbow -> wrist)
    +Y_L = dorsal x (+distal) = +ulnar (pinky side)
    +Z_L = +dorsal (back of wrist, out of Watch glass)

  Right Wrist (Crown-Right base, `is_crown_left=False`):
    +X_R = -distal (wrist -> elbow)
    +Y_R = dorsal x (-distal) = +ulnar (pinky side)
    +Z_R = +dorsal (back of wrist, out of Watch glass)

  Crown-Left wear (`is_crown_left=True`) on EITHER wrist applies exact chassis rotation R_z(pi).
  Canonicalization to Left-Wrist Crown-Right matches `WearableTypes.swift` 100%:
    1. If `is_crown_left`: apply R_z(pi) -> negate (x, y) on accel, gyro, gravity.
    2. If `is_right_wrist`: apply sagittal reflection -> polar (-x, +y, +z), gyro (+x, -y, -z).

  Apple CoreMotion exact signs:
    gravity_watch   =  R_wb^T @ [0, -1, 0]
    userAccel_watch = -R_wb^T @ (a_world / 9.80665)
    rotationRate    =  vee(log(R_wb(t)^T @ R_wb(t+dt)) / dt)  (rad/s)
"""

from __future__ import annotations

import math
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any, Dict, List, Optional, Tuple

import numpy as np
from scipy.signal import butter, filtfilt

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from features import MMFIT_TRAIN_WORKOUTS

if TYPE_CHECKING:
    from .rig import ExerciseSpec

G0 = 9.80665
FS_OUT = 50.0
OVERSAMPLE = 4
FS_SIM = FS_OUT * OVERSAMPLE  # 200 Hz internal physics -> clean 50 Hz decimation

JOINT_NAMES: List[str] = [
    "pelvis",         # 0
    "spine",          # 1
    "chest",          # 2
    "neck",           # 3
    "head",           # 4
    "l_shoulder",     # 5
    "l_elbow",        # 6
    "l_wrist",        # 7
    "l_hand",         # 8
    "r_shoulder",     # 9
    "r_elbow",        # 10
    "r_wrist",        # 11
    "r_hand",         # 12
    "l_hip",          # 13
    "l_knee",         # 14
    "l_ankle",        # 15
    "r_hip",          # 16
    "r_knee",         # 17
    "r_ankle",        # 18
]

BONE_CONNECTIONS: List[Tuple[int, int]] = [
    (0, 1), (1, 2), (2, 3), (3, 4),
    (2, 5), (5, 6), (6, 7), (7, 8),
    (2, 9), (9, 10), (10, 11), (11, 12),
    (0, 13), (13, 14), (14, 15),
    (0, 16), (16, 17), (17, 18),
]


@dataclass
class HumanizationConfig:
    exercise_id: str = "cable_v_handle_seated_row"
    reps: int = 10
    tempo_s: float = 2.4              # Base seconds per rep
    concentric_ratio: float = 0.40    # Fraction of active rep spent in concentric
    pause_top_s: float = 0.14         # Peak contraction hold
    pause_bottom_s: float = 0.16      # Bottom turnaround hold
    tempo_jitter: float = 0.10        # Fractional rep-to-rep timing variance (0..0.35)
    fatigue_slowdown: float = 0.28    # Fractional slowdown by final rep (0..0.8)
    fatigue_rom_decay: float = 0.08   # Fractional ROM drop by final rep (0..0.3)
    load_tremor: float = 0.35         # 4-12 Hz physiological tremor intensity (0..1.0)
    strap_wobble: float = 0.25        # Watch strap & soft-tissue compliance (0..1.0)
    mount_offset_deg: float = 6.0     # Random wrist placement tilt std in deg (0..20)
    bilateral_asymmetry: float = 0.30 # Left/right lag, ROM & pronation diff (0..1.0)
    stack_clank: float = 0.45         # Machine/cable bottom-stop impact transient (0..1.0)
    sensor_noise: float = 0.35        # Real-IMU residual noise & gyro drift scale (0..1.0)
    lead_rest_s: float = 1.4          # Pre-set setup/rest seconds
    trail_rest_s: float = 1.6         # Post-set rest seconds
    left_crown_left: bool = False     # Digital Crown on Left for left wrist
    right_crown_left: bool = True     # Digital Crown on Left for right wrist (standard)
    arm_length_scale: float = 1.0     # Anthropometric scale (0.85..1.18)
    unilateral_side: Optional[str] = None  # Optional override "left"|"right" for unilateral lifts
    seed: int = 42

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


@dataclass
class WatchTrack:
    side: str                         # "left" or "right"
    stream9: np.ndarray               # (9, T) [userAccel(3), gyro(3), gravity(3)]
    canonical9: np.ndarray            # (9, T) left-wrist crown-right canonical frame
    positions: np.ndarray             # (T, 3) watch center in world meters
    axes: np.ndarray                  # (T, 3, 3) columns = watch [X, Y, Z] in world
    speed: np.ndarray                 # (T,) linear speed m/s for trail coloring


@dataclass
class SimulationResult:
    exercise_id: str
    exercise_name: str
    category: str
    real_dataset_match: Optional[str]
    config: Dict[str, Any]
    fs: float
    timestamps: np.ndarray            # (T,)
    rep_phase: np.ndarray             # (T,) continuous 0..1 progress within rep (0 in rest)
    active_mask: np.ndarray           # (T,) 0/1 active lifting mask
    rep_peaks_idx: List[int]          # Frame indices of rep peaks (top turnaround)
    rep_bounds_idx: List[Tuple[int, int]]
    targets5: np.ndarray              # (5, T) [sin, cos, peak_prob, rep_density, active_prob]
    joints: np.ndarray                # (T, 19, 3) world 3D skeleton positions
    equipment: Dict[str, Any]         # Per-frame & static 3D equipment geometry
    left_watch: WatchTrack
    right_watch: WatchTrack
    ground_truth_reps: int
    active_arms: str = "both"         # "both" | "left" | "right" | "alternating"
    targets5_right: Optional[np.ndarray] = None  # Right-arm targets for alternating lifts


# ---------------------------------------------------------------------------
# Rotation & SO(3) Math Utilities
# ---------------------------------------------------------------------------

def rot_x(a: np.ndarray | float) -> np.ndarray:
    c, s = np.cos(a), np.sin(a)
    z = np.zeros_like(c)
    o = np.ones_like(c)
    return np.stack([
        np.stack([o, z, z], axis=-1),
        np.stack([z, c, -s], axis=-1),
        np.stack([z, s, c], axis=-1),
    ], axis=-2)


def rot_y(a: np.ndarray | float) -> np.ndarray:
    c, s = np.cos(a), np.sin(a)
    z = np.zeros_like(c)
    o = np.ones_like(c)
    return np.stack([
        np.stack([c, z, s], axis=-1),
        np.stack([z, o, z], axis=-1),
        np.stack([-s, z, c], axis=-1),
    ], axis=-2)


def rot_z(a: np.ndarray | float) -> np.ndarray:
    c, s = np.cos(a), np.sin(a)
    z = np.zeros_like(c)
    o = np.ones_like(c)
    return np.stack([
        np.stack([c, -s, z], axis=-1),
        np.stack([s, c, z], axis=-1),
        np.stack([z, z, o], axis=-1),
    ], axis=-2)


def euler_xyz(rx: np.ndarray | float, ry: np.ndarray | float, rz: np.ndarray | float) -> np.ndarray:
    return rot_z(rz) @ rot_y(ry) @ rot_x(rx)


def normalize_vec(v: np.ndarray, eps: float = 1e-8) -> np.ndarray:
    n = np.linalg.norm(v, axis=-1, keepdims=True)
    return v / np.maximum(n, eps)


def rodrigues_batch(axis: np.ndarray, angle: np.ndarray) -> np.ndarray:
    """Batch Rodrigues rotation around unit `axis` (..., 3) by `angle` (...)."""
    k = normalize_vec(axis)
    kx, ky, kz = k[..., 0], k[..., 1], k[..., 2]
    z = np.zeros_like(kx)
    K = np.stack([
        np.stack([z, -kz, ky], axis=-1),
        np.stack([kz, z, -kx], axis=-1),
        np.stack([-ky, kx, z], axis=-1),
    ], axis=-2)
    I = np.broadcast_to(np.eye(3, dtype=np.float64), K.shape).copy()
    sa = np.sin(angle)[..., None, None]
    ca = np.cos(angle)[..., None, None]
    return I + sa * K + (1.0 - ca) * (K @ K)


def angular_velocity_from_rotations(R: np.ndarray, dt: float) -> np.ndarray:
    """
    Exact body-frame angular velocity omega_b(t) in rad/s from R_wb(t) (T, 3, 3):
      R_wb(t)^T @ R_wb(t+1) = exp([omega_b * dt]_x)
    Centered finite-step rotation via SO(3) matrix log for zero drift and zero gimbal lock.
    """
    T = R.shape[0]
    omega = np.zeros((T, 3), dtype=np.float64)
    R_prev = np.concatenate([R[:1], R[:-1]], axis=0)
    R_next = np.concatenate([R[1:], R[-1:]], axis=0)
    step_dt = np.full(T, 2.0 * dt, dtype=np.float64)
    step_dt[0] = dt
    step_dt[-1] = dt

    R_rel = np.einsum("tji,tjk->tik", R_prev, R_next)
    tr = np.clip((R_rel[:, 0, 0] + R_rel[:, 1, 1] + R_rel[:, 2, 2] - 1.0) * 0.5, -1.0, 1.0)
    theta = np.arccos(tr)
    sin_t = np.sin(theta)
    scale = np.where(theta > 1e-5, theta / np.maximum(2.0 * sin_t, 1e-8), 0.5)

    omega[:, 0] = (R_rel[:, 2, 1] - R_rel[:, 1, 2]) * scale / step_dt
    omega[:, 1] = (R_rel[:, 0, 2] - R_rel[:, 2, 0]) * scale / step_dt
    omega[:, 2] = (R_rel[:, 1, 0] - R_rel[:, 0, 1]) * scale / step_dt
    return omega


def canonicalize_watch_stream(
    stream9: np.ndarray,
    is_right_wrist: bool,
    is_crown_left: bool,
) -> np.ndarray:
    """
    Maps any Watch stream (left/right, crown-left/crown-right) into OpenMotra's canonical
    Left-Wrist, Crown-Right frame, matching Swift `WearableTypes.swift` 100%:
      1. Crown-left R_z(pi) on all 3 triads if `is_crown_left`
      2. Sagittal reflection Right -> Left if `is_right_wrist`
    """
    out = stream9.copy()
    if is_crown_left:
        out[[0, 1, 3, 4, 6, 7]] *= -1.0
    if is_right_wrist:
        out[[0, 4, 5, 6]] *= -1.0
    return out


# ---------------------------------------------------------------------------
# Humanized Rep Phase, Fatigue, Tremor & Noise Synthesis
# ---------------------------------------------------------------------------

def min_jerk(u: np.ndarray) -> np.ndarray:
    """C2-smooth minimum-jerk transition u in [0,1] -> [0,1]."""
    u = np.clip(u, 0.0, 1.0)
    return u**3 * (10.0 - 15.0 * u + 6.0 * u**2)




def _sticking_point_warp(u: np.ndarray, strength: float, rng: np.random.Generator) -> np.ndarray:
    """Adds C-infinity smooth mid-concentric sticking-point deceleration with strictly positive derivative."""
    if strength <= 1e-4:
        return u
    center = float(rng.uniform(0.35, 0.58))
    width = float(rng.uniform(0.14, 0.22))
    depth = min(0.42, 0.35 * strength)
    vel_mod = 1.0 - depth * np.exp(-0.5 * ((u - center) / width) ** 2)
    w = np.cumsum(vel_mod)
    w = (w - w[0]) / max(1e-8, w[-1] - w[0])
    return np.clip(w, 0.0, 1.0)


def _bandlimited_noise(
    n: int, fs: float, lo_hz: float, hi_hz: float, rng: np.random.Generator
) -> np.ndarray:
    raw = rng.normal(0.0, 1.0, size=n)
    if n < 24:
        return raw
    nyq = 0.5 * fs
    lo = max(0.001, min(0.95, lo_hz / nyq))
    hi = max(lo + 0.01, min(0.98, hi_hz / nyq))
    b, a = butter(2, [lo, hi], btype="bandpass")
    out = filtfilt(b, a, raw)
    std = float(np.std(out))
    return out / std if std > 1e-6 else out


def _lowpass_noise(n: int, fs: float, cutoff_hz: float, rng: np.random.Generator) -> np.ndarray:
    raw = rng.normal(0.0, 1.0, size=n)
    if n < 24:
        return raw
    b, a = butter(2, min(0.95, cutoff_hz / (0.5 * fs)), btype="low")
    out = filtfilt(b, a, raw)
    std = float(np.std(out))
    return out / std if std > 1e-6 else out


def build_humanized_timeline(
    cfg: HumanizationConfig,
    rng: np.random.Generator,
    is_non_exercise: bool = False,
    active_arms: str = "both",
) -> Dict[str, Any]:
    """
    Constructs a continuous 200 Hz humanized lifting timeline with:
      - Lead-in & trail-out rest/setup buffers
      - Rep-to-rep tempo jitter & progressive fatigue slowdown
      - Asymmetric concentric / eccentric velocity with sticking point & top/bottom pauses
      - Progressive fatigue ROM decay & effort curve
      - Exact unilateral ("left"/"right") or alternating ("alternating") per-arm phase & targets
    """
    fs = FS_SIM
    n_lead = max(10, int(round(cfg.lead_rest_s * fs)))
    alt_shift = max(16, int(round(0.48 * cfg.tempo_s * fs))) if active_arms == "alternating" else 0
    n_trail = max(10, int(round(cfg.trail_rest_s * fs)), alt_shift + 20)

    if is_non_exercise or cfg.reps <= 0:
        total_s = max(8.0, cfg.lead_rest_s + cfg.trail_rest_s + max(6, cfg.reps) * 1.2)
        n = int(round(total_s * fs))
        t = np.arange(n, dtype=np.float64) / fs
        zeros = np.zeros(n)
        return {
            "n": n,
            "t": t,
            "active_arms": "both",
            "phase_l": zeros.copy(),
            "phase_r": zeros.copy(),
            "effort": zeros.copy(),
            "effort_l": zeros.copy(),
            "effort_r": zeros.copy(),
            "active": zeros.copy(),
            "active_r": zeros.copy(),
            "clank_pulse": zeros.copy(),
            "rep_peaks": [],
            "rep_peaks_r": [],
            "rep_bounds": [],
            "rep_sin": zeros.copy(),
            "rep_cos": zeros.copy(),
            "rep_sin_r": zeros.copy(),
            "rep_cos_r": zeros.copy(),
        }

    phase_segments: List[np.ndarray] = [np.zeros(n_lead)]
    effort_segments: List[np.ndarray] = [np.zeros(n_lead)]
    active_segments: List[np.ndarray] = [np.zeros(n_lead)]
    clank_segments: List[np.ndarray] = [np.zeros(n_lead)]
    sin_segments: List[np.ndarray] = [np.zeros(n_lead)]
    cos_segments: List[np.ndarray] = [np.zeros(n_lead)]
    rep_peaks: List[int] = []
    rep_bounds: List[Tuple[int, int]] = []

    cursor = n_lead
    n_reps = max(1, int(cfg.reps))
    for r in range(n_reps):
        frac = r / max(1, n_reps - 1)
        fatigue_curve = frac ** 1.6

        rep_scale = (1.0 + cfg.fatigue_slowdown * fatigue_curve) * float(
            np.clip(rng.normal(1.0, cfg.tempo_jitter), 0.72, 1.45)
        )
        rep_dur = max(0.75, cfg.tempo_s * rep_scale)
        p_top = max(0.02, cfg.pause_top_s * float(rng.uniform(0.65, 1.40)))
        p_bot = max(0.02, cfg.pause_bottom_s * float(rng.uniform(0.60, 1.50)) * (1.0 + 0.5 * fatigue_curve))

        move_dur = max(0.55, rep_dur - p_top - p_bot)
        c_ratio = float(np.clip(cfg.concentric_ratio + rng.normal(0.0, 0.03), 0.25, 0.60))
        conc_dur = move_dur * c_ratio * (1.0 + 0.20 * cfg.fatigue_slowdown * fatigue_curve)
        ecc_dur = move_dur * (1.0 - c_ratio)

        n_conc = max(12, int(round(conc_dur * fs)))
        n_top = max(2, int(round(p_top * fs)))
        n_ecc = max(12, int(round(ecc_dur * fs)))
        n_bot = max(2, int(round(p_bot * fs)))
        n_rep = n_conc + n_top + n_ecc + n_bot

        rom_peak = float(np.clip(
            1.0 - cfg.fatigue_rom_decay * fatigue_curve + rng.normal(0.0, 0.022),
            0.72, 1.04
        ))

        u_c = np.linspace(0.0, 1.0, n_conc, endpoint=False)
        u_c = _sticking_point_warp(u_c, strength=0.35 + 0.65 * fatigue_curve, rng=rng)
        q_c = min_jerk(u_c) * rom_peak
        q_t = np.full(n_top, rom_peak)
        u_e = np.linspace(0.0, 1.0, n_ecc, endpoint=False)
        q_e = (1.0 - min_jerk(u_e)) * rom_peak
        q_b = np.zeros(n_bot)

        rep_q = np.concatenate([q_c, q_t, q_e, q_b])
        rep_eff = np.concatenate([
            (0.45 + 0.55 * fatigue_curve) * (0.4 + 0.6 * np.sin(np.pi * u_c)),
            np.full(n_top, 0.35 + 0.45 * fatigue_curve),
            (0.28 + 0.35 * fatigue_curve) * np.sin(np.pi * u_e),
            np.full(n_bot, 0.08),
        ])

        clank = np.zeros(n_rep)
        if cfg.stack_clank > 0.01:
            clank_idx = n_conc + n_top + n_ecc - 1
            k_len = min(int(0.12 * fs), n_rep - clank_idx)
            if k_len > 2:
                tk = np.arange(k_len) / fs
                amp = cfg.stack_clank * float(rng.uniform(0.6, 1.35))
                clank[clank_idx:clank_idx + k_len] = amp * np.exp(-tk * 38.0) * np.sin(2.0 * np.pi * 24.0 * tk)

        theta = np.concatenate([
            np.linspace(0.0, np.pi, n_conc, endpoint=False),
            np.full(n_top, np.pi),
            np.linspace(np.pi, 2.0 * np.pi, n_ecc, endpoint=False),
            np.full(n_bot, 2.0 * np.pi),
        ])

        peak_idx = cursor + n_conc + n_top // 2
        rep_peaks.append(peak_idx)
        rep_bounds.append((cursor, cursor + n_rep))
        cursor += n_rep

        phase_segments.append(rep_q)
        effort_segments.append(rep_eff)
        active_segments.append(np.ones(n_rep))
        clank_segments.append(clank)
        sin_segments.append(np.sin(theta))
        cos_segments.append(np.cos(theta))

    phase_segments.append(np.zeros(n_trail))
    effort_segments.append(np.zeros(n_trail))
    active_segments.append(np.zeros(n_trail))
    clank_segments.append(np.zeros(n_trail))
    sin_segments.append(np.zeros(n_trail))
    cos_segments.append(np.zeros(n_trail))

    base_phase = np.concatenate(phase_segments)
    effort = np.concatenate(effort_segments)
    active = np.concatenate(active_segments)
    clank_pulse = np.concatenate(clank_segments)
    rep_sin = np.concatenate(sin_segments)
    rep_cos = np.concatenate(cos_segments)
    n = len(base_phase)
    t = np.arange(n, dtype=np.float64) / fs

    # Apply bilateral asymmetry / unilateral / alternating phase routing
    if active_arms == "left":
        phase_l = base_phase
        phase_r = 0.04 * base_phase
        effort_l, effort_r = effort, 0.08 * effort
        rep_peaks_r, active_r, rep_sin_r, rep_cos_r = [], np.zeros(n), np.zeros(n), np.zeros(n)
    elif active_arms == "right":
        phase_l = 0.04 * base_phase
        phase_r = base_phase
        effort_l, effort_r = 0.08 * effort, effort
        rep_peaks_r, active_r, rep_sin_r, rep_cos_r = list(rep_peaks), active.copy(), rep_sin.copy(), rep_cos.copy()
    elif active_arms == "alternating":
        phase_l = base_phase
        sh = min(alt_shift, n - 1)
        phase_r = np.concatenate([np.zeros(sh), base_phase[:-sh]])
        effort_l = effort
        effort_r = np.concatenate([np.zeros(sh), effort[:-sh]])
        active_r = np.concatenate([np.zeros(sh), active[:-sh]])
        rep_sin_r = np.concatenate([np.zeros(sh), rep_sin[:-sh]])
        rep_cos_r = np.concatenate([np.zeros(sh), rep_cos[:-sh]])
        rep_peaks_r = [p + sh for p in rep_peaks if p + sh < n]
    else:
        phase_l = base_phase
        if cfg.bilateral_asymmetry > 1e-4:
            lag_s = float(rng.normal(0.0, 0.032 * cfg.bilateral_asymmetry))
            rom_bias = 1.0 + float(rng.normal(0.0, 0.045 * cfg.bilateral_asymmetry))
            drift = 1.0 + 0.035 * cfg.bilateral_asymmetry * _lowpass_noise(n, fs, 0.6, rng)
            phase_r = np.clip(np.interp(t - lag_s, t, phase_l) * rom_bias * drift, -0.05, 1.08)
        else:
            phase_r = phase_l.copy()
        effort_l, effort_r = effort, effort
        rep_peaks_r, active_r, rep_sin_r, rep_cos_r = list(rep_peaks), active.copy(), rep_sin.copy(), rep_cos.copy()

    return {
        "n": n,
        "t": t,
        "active_arms": active_arms,
        "phase_l": phase_l,
        "phase_r": phase_r,
        "effort": np.maximum(effort_l, effort_r),
        "effort_l": effort_l,
        "effort_r": effort_r,
        "active": active,
        "active_r": active_r,
        "clank_pulse": clank_pulse,
        "rep_peaks": rep_peaks,
        "rep_peaks_r": rep_peaks_r,
        "rep_bounds": rep_bounds,
        "rep_sin": rep_sin,
        "rep_cos": rep_cos,
        "rep_sin_r": rep_sin_r,
        "rep_cos_r": rep_cos_r,
    }


# ---------------------------------------------------------------------------
# Real Sensor Noise Pool (STRICTLY filtered to MMFIT_TRAIN_WORKOUTS!)
# ---------------------------------------------------------------------------

_REAL_NOISE_CACHE: Optional[np.ndarray] = None
_REAL_NOISE_SUBJECTS: frozenset[str] = frozenset()


def get_real_noise_subjects() -> frozenset[str]:
    """Returns the set of subject IDs used to populate the real sensor noise pool."""
    _load_real_noise_residuals()
    return _REAL_NOISE_SUBJECTS


def _load_real_noise_residuals() -> Optional[np.ndarray]:
    """
    Extracts high-pass real smartwatch sensor noise residuals strictly from
    MMFIT_TRAIN_WORKOUTS rest chunks (ZERO val/test subject leakage!).
    """
    global _REAL_NOISE_CACHE, _REAL_NOISE_SUBJECTS
    if _REAL_NOISE_CACHE is not None:
        return _REAL_NOISE_CACHE

    candidates = [
        ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz",
        ML_ROOT / "data" / "processed" / "real_imu_sets_v2.npz",
    ]
    npz_path = next((p for p in candidates if p.exists()), None)
    if npz_path is None:
        return None
    try:
        z = np.load(npz_path, allow_pickle=True)
        neg = z["neg_streams"]       # (N, 9, 256)
        neg_subjects = z["neg_subjects"]
        train_mask = np.array([str(s) in MMFIT_TRAIN_WORKOUTS for s in neg_subjects], dtype=bool)
        if not np.any(train_mask):
            return None
        pool = neg[train_mask]
        pool_subjs = [str(s) for s in neg_subjects[train_mask]]

        energies = np.mean(pool[:, 0:3, :] ** 2, axis=(1, 2))
        quiet_idx = np.argsort(energies)[:min(120, len(pool))]
        quiet = pool[quiet_idx, 0:6, :].astype(np.float64)
        b, a = butter(2, 6.0 / (0.5 * FS_OUT), btype="high")
        res = filtfilt(b, a, quiet, axis=-1)
        _REAL_NOISE_CACHE = res
        _REAL_NOISE_SUBJECTS = frozenset(pool_subjs[int(i)] for i in quiet_idx)
        return _REAL_NOISE_CACHE
    except (OSError, KeyError, ValueError):
        return None


def _sample_sensor_noise(n50: int, level: float, rng: np.random.Generator) -> Tuple[np.ndarray, np.ndarray]:
    """Returns (3, n50) accel noise (g) and (3, n50) gyro noise (rad/s) at 50 Hz."""
    if level <= 1e-4:
        return np.zeros((3, n50)), np.zeros((3, n50))
    pool = _load_real_noise_residuals()
    if pool is not None and len(pool) > 0:
        chunks = []
        rem = n50
        while rem > 0:
            c = pool[int(rng.integers(0, len(pool)))]
            chunks.append(c)
            rem -= c.shape[-1]
        noise6 = np.concatenate(chunks, axis=-1)[:, :n50]
        acc_n = noise6[0:3] * (0.9 * level)
        gyr_n = noise6[3:6] * (0.9 * level)
    else:
        acc_n = rng.normal(0.0, 0.012 * level, size=(3, n50))
        gyr_n = rng.normal(0.0, 0.025 * level, size=(3, n50))

    acc_bias = rng.uniform(-0.010, 0.010, size=(3, 1)) * level
    gyr_bias = rng.uniform(-0.018, 0.018, size=(3, 1)) * level
    return acc_n + acc_bias, gyr_n + gyr_bias


# ---------------------------------------------------------------------------
# Watch Sensor Extraction from 3D Forearm Trajectory
# ---------------------------------------------------------------------------

def _build_watch_orientation(
    elbow: np.ndarray,
    wrist: np.ndarray,
    dorsal_hint: np.ndarray,
    is_right_wrist: bool,
    is_crown_left: bool,
    mount_rot: np.ndarray,
    wobble_angles: np.ndarray,
) -> np.ndarray:
    """
    Constructs exact (T, 3, 3) Watch body-to-world rotation matrix R_wb(t):
      Base frame (`is_crown_left=False`):
        Left Wrist:  X = +distal, Y = dorsal x X (+ulnar pinky), Z = X x Y (+dorsal)
        Right Wrist: X = -distal, Y = dorsal x X (+ulnar pinky), Z = X x Y (+dorsal)
      Crown-Left wear (`is_crown_left=True`) applies R_z(pi) unconditionally on EITHER wrist.
    """
    distal = normalize_vec(wrist - elbow)
    proj = np.sum(dorsal_hint * distal, axis=-1, keepdims=True) * distal
    dorsal = normalize_vec(dorsal_hint - proj)

    x_axis = -distal if is_right_wrist else distal
    y_axis = normalize_vec(np.cross(dorsal, x_axis))
    z_axis = normalize_vec(np.cross(x_axis, y_axis))

    R = np.stack([x_axis, y_axis, z_axis], axis=-1)  # (T, 3, 3)

    if is_crown_left:
        R = R @ rot_z(math.pi)

    R_wob = euler_xyz(wobble_angles[:, 0], wobble_angles[:, 1], wobble_angles[:, 2])
    return R @ mount_rot @ R_wob


def extract_watch_track(
    side: str,
    elbow_200: np.ndarray,
    wrist_200: np.ndarray,
    dorsal_200: np.ndarray,
    effort_200: np.ndarray,
    clank_200: np.ndarray,
    is_crown_left: bool,
    cfg: HumanizationConfig,
    rng: np.random.Generator,
) -> WatchTrack:
    """Converts 200 Hz 3D arm pose into authentic 50 Hz Apple Watch CMDeviceMotion signals."""
    is_right = (side == "right")
    n200 = len(wrist_200)
    dt = 1.0 / FS_SIM

    distal = normalize_vec(wrist_200 - elbow_200)
    dorsal = normalize_vec(dorsal_200 - np.sum(dorsal_200 * distal, axis=-1, keepdims=True) * distal)
    watch_pos = wrist_200 - 0.032 * distal + 0.018 * dorsal

    if cfg.load_tremor > 1e-4:
        trem_p = np.stack([
            _bandlimited_noise(n200, FS_SIM, 4.5, 11.5, rng) for _ in range(3)
        ], axis=-1)
        watch_pos = watch_pos + (0.0009 * cfg.load_tremor) * effort_200[:, None] * trem_p

    m_deg = cfg.mount_offset_deg
    if m_deg > 1e-6:
        mount_rot = euler_xyz(
            math.radians(float(rng.normal(0.0, m_deg * 1.15))),
            math.radians(float(rng.normal(0.0, m_deg * 0.55))),
            math.radians(float(rng.normal(0.0, m_deg * 0.55))),
        )
    else:
        mount_rot = np.eye(3, dtype=np.float64)

    wob = np.zeros((n200, 3), dtype=np.float64)
    wob_env = 0.08 + 0.92 * np.clip(effort_200, 0.0, 1.0)
    if cfg.strap_wobble > 1e-4 or cfg.load_tremor > 1e-4:
        for ax in range(3):
            wob[:, ax] = (
                0.026 * cfg.strap_wobble * wob_env * _bandlimited_noise(n200, FS_SIM, 2.0, 9.0, rng)
                + 0.022 * cfg.load_tremor * effort_200 * _bandlimited_noise(n200, FS_SIM, 5.0, 12.0, rng)
            )

    R_wb = _build_watch_orientation(
        elbow=elbow_200,
        wrist=wrist_200,
        dorsal_hint=dorsal_200,
        is_right_wrist=is_right,
        is_crown_left=is_crown_left,
        mount_rot=mount_rot,
        wobble_angles=wob,
    )

    vel_w = np.gradient(watch_pos, dt, axis=0)
    acc_w = np.gradient(vel_w, dt, axis=0)

    if np.max(np.abs(clank_200)) > 1e-5:
        clank_dir = normalize_vec(np.array([0.0, 1.0, 0.15]) + rng.normal(0, 0.15, size=3))
        acc_w = acc_w + (clank_200[:, None] * 1.15) * clank_dir[None, :]

    omega_b = angular_velocity_from_rotations(R_wb, dt)

    g_world = np.array([0.0, -1.0, 0.0], dtype=np.float64)
    grav_b = np.einsum("tji,j->ti", R_wb, g_world)
    uacc_b = -np.einsum("tji,tj->ti", R_wb, acc_w / G0)

    b_aa, a_aa = butter(4, 18.0 / (0.5 * FS_SIM), btype="low")
    uacc_f = filtfilt(b_aa, a_aa, uacc_b, axis=0)
    omega_f = filtfilt(b_aa, a_aa, omega_b, axis=0)
    grav_f = filtfilt(b_aa, a_aa, grav_b, axis=0)

    idx50 = np.arange(0, n200, OVERSAMPLE)
    uacc_50 = uacc_f[idx50].T
    omega_50 = omega_f[idx50].T
    grav_50 = grav_f[idx50].T
    grav_50 = grav_50 / np.maximum(np.linalg.norm(grav_50, axis=0, keepdims=True), 1e-8)

    n50 = uacc_50.shape[1]
    acc_n, gyr_n = _sample_sensor_noise(n50, cfg.sensor_noise, rng)
    uacc_50 = (uacc_50 + acc_n).astype(np.float32)
    omega_50 = (omega_50 + gyr_n).astype(np.float32)
    grav_50 = grav_50.astype(np.float32)

    stream9 = np.vstack([uacc_50, omega_50, grav_50]).astype(np.float32)
    canonical9 = canonicalize_watch_stream(stream9, is_right_wrist=is_right, is_crown_left=is_crown_left)

    return WatchTrack(
        side=side,
        stream9=stream9,
        canonical9=canonical9,
        positions=watch_pos[idx50].astype(np.float32),
        axes=R_wb[idx50].astype(np.float32),
        speed=np.linalg.norm(vel_w[idx50], axis=-1).astype(np.float32),
    )




def build_targets5(
    n50: int,
    rep_peaks_50: List[int],
    rep_sin_50: np.ndarray,
    rep_cos_50: np.ndarray,
    active_50: np.ndarray,
) -> np.ndarray:
    """Builds exact 5-ch OpenRepCounter targets: [sin, cos, peak_prob, rep_density, active]."""
    peak_prob = np.zeros(n50, dtype=np.float32)
    rep_density = np.zeros(n50, dtype=np.float32)
    t_idx = np.arange(n50, dtype=np.float64)
    sigma = 4.5  # 90 ms Gaussian peak kernel (matches fetch_real_datasets.py)
    for pk in rep_peaks_50:
        g = np.exp(-0.5 * ((t_idx - pk) / sigma) ** 2)
        peak_prob = np.maximum(peak_prob, g.astype(np.float32))
        s = float(np.sum(g))
        if s > 1e-6:
            rep_density += (g / s).astype(np.float32)
    return np.vstack([
        (rep_sin_50 * active_50).astype(np.float32),
        (rep_cos_50 * active_50).astype(np.float32),
        peak_prob,
        rep_density,
        active_50.astype(np.float32),
    ])




def simulate_exercise(
    cfg: HumanizationConfig,
    spec: Optional["ExerciseSpec"] = None,
) -> SimulationResult:
    """
    Runs a complete 3D biomechanical humanized simulation of `cfg.exercise_id`,
    generating synchronized Left & Right Apple Watch 50 Hz CMDeviceMotion streams,
    3D articulated skeleton frames, dynamic gym equipment geometry, and rep targets.
    """
    if spec is None:
        from .catalog_compiler import load_full_catalog_specs
        specs = load_full_catalog_specs()
        if cfg.exercise_id not in specs:
            raise ValueError(f"Unknown exercise_id: {cfg.exercise_id}")
        spec = specs[cfg.exercise_id]

    rng = np.random.default_rng(cfg.seed)
    is_non = spec.category == "non_exercise"

    # Resolve active arm mode ("both" | "left" | "right" | "alternating")
    active_arms = spec.active_arms
    if active_arms in ("left", "right") and cfg.unilateral_side in ("left", "right"):
        active_arms = cfg.unilateral_side

    tl = build_humanized_timeline(cfg, rng, is_non_exercise=is_non, active_arms=active_arms)
    pose = spec.generator(tl, cfg, rng)
    joints_200: np.ndarray = pose["joints"]
    dorsal_l: np.ndarray = pose["dorsal_l"]
    dorsal_r: np.ndarray = pose["dorsal_r"]
    equipment_200: Dict[str, Any] = pose.get("equipment", {})
    actual_active_arms = str(pose.get("active_arms", active_arms))
    use_clank_l = tl["clank_pulse"] if (spec.has_weight_stack and actual_active_arms != "right") else np.zeros_like(tl["clank_pulse"])
    use_clank_r = tl["clank_pulse"] if (spec.has_weight_stack and actual_active_arms != "left") else np.zeros_like(tl["clank_pulse"])

    left_watch = extract_watch_track(
        side="left",
        elbow_200=joints_200[:, 6, :],
        wrist_200=joints_200[:, 7, :],
        dorsal_200=dorsal_l,
        effort_200=tl["effort_l"],
        clank_200=use_clank_l,
        is_crown_left=cfg.left_crown_left,
        cfg=cfg,
        rng=rng,
    )
    right_watch = extract_watch_track(
        side="right",
        elbow_200=joints_200[:, 10, :],
        wrist_200=joints_200[:, 11, :],
        dorsal_200=dorsal_r,
        effort_200=tl["effort_r"],
        clank_200=use_clank_r,
        is_crown_left=cfg.right_crown_left,
        cfg=cfg,
        rng=rng,
    )

    idx50 = np.arange(0, tl["n"], OVERSAMPLE)
    n50 = len(idx50)
    timestamps = (np.arange(n50, dtype=np.float64) / FS_OUT).astype(np.float32)
    rep_peaks_50 = [min(n50 - 1, p // OVERSAMPLE) for p in tl["rep_peaks"]]
    rep_bounds_50 = [(a // OVERSAMPLE, min(n50 - 1, b // OVERSAMPLE)) for a, b in tl["rep_bounds"]]
    targets5 = build_targets5(
        n50=n50,
        rep_peaks_50=rep_peaks_50,
        rep_sin_50=tl["rep_sin"][idx50],
        rep_cos_50=tl["rep_cos"][idx50],
        active_50=tl["active"][idx50],
    )
    if actual_active_arms == "alternating":
        rep_peaks_r_50 = [min(n50 - 1, p // OVERSAMPLE) for p in tl["rep_peaks_r"]]
        targets5_right = build_targets5(
            n50=n50,
            rep_peaks_50=rep_peaks_r_50,
            rep_sin_50=tl["rep_sin_r"][idx50],
            rep_cos_50=tl["rep_cos_r"][idx50],
            active_50=tl["active_r"][idx50],
        )
    else:
        targets5_right = targets5

    equipment_50: Dict[str, Any] = {"type": equipment_200.get("type", "none")}
    for k, v in equipment_200.items():
        if k == "type":
            continue
        if isinstance(v, np.ndarray) and v.shape[0] == tl["n"]:
            equipment_50[k] = v[idx50].astype(np.float32)
        else:
            equipment_50[k] = v

    primary_phase = tl["phase_r"] if actual_active_arms == "right" else tl["phase_l"]
    return SimulationResult(
        exercise_id=spec.exercise_id,
        exercise_name=spec.name,
        category=spec.category,
        real_dataset_match=spec.real_dataset_match,
        config=cfg.to_dict(),
        fs=FS_OUT,
        timestamps=timestamps,
        rep_phase=primary_phase[idx50].astype(np.float32),
        active_mask=tl["active"][idx50].astype(np.float32),
        rep_peaks_idx=rep_peaks_50,
        rep_bounds_idx=rep_bounds_50,
        targets5=targets5,
        joints=joints_200[idx50].astype(np.float32),
        equipment=equipment_50,
        left_watch=left_watch,
        right_watch=right_watch,
        ground_truth_reps=len(rep_peaks_50),
        active_arms=actual_active_arms,
        targets5_right=targets5_right,
    )
