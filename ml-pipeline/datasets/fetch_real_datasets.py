#!/usr/bin/env python3
"""
V2 Thermos-Hardened Real Wrist-IMU Dataset Preprocessor (Microsoft RecoFit + MM-Fit).

Produces canonical 50.0 Hz Apple Watch CMDeviceMotion-aligned 9-channel streams:
  [userAccel_x, userAccel_y, userAccel_z,   (g, rotating gravity removed via AHRS, Apple sign)
   gyro_x,      gyro_y,      gyro_z,        (rad/s, right-hand rule)
   grav_x,      grav_y,      grav_z]        (unit gravity pointing down, Apple sign)
All arms canonicalized to Left-Wrist, Crown-Right:
  - Right wrist (RecoFit master, MM-Fit sw_r) mirrored by sagittal reflection P = diag(-1, +1, +1)
    on polar vectors (userAccel, gravity) and -P = diag(+1, -1, -1) on axial pseudovector (gyro).

Also builds exact 5-channel rep-counting targets per full set (BEFORE window slicing):
  [sin(phase), cos(phase), peak_prob, rep_density (unit-area per rep), active_prob]
plus per-subject/per-workout real rest & hard-negative chunks.

Licenses:
  - Microsoft RecoFit: CDLA-Permissive-2.0 (no restrictions on trained models/weights)
  - MM-Fit: MIT License
"""

from __future__ import annotations

import argparse
import json
import math
import urllib.request
import zipfile
from collections import Counter
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
from scipy.io import loadmat
from scipy.signal import butter, filtfilt, find_peaks

RECOFIT_LFS_BATCH = "https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors.git/info/lfs/objects/batch"
RECOFIT_MULTI_OID = "d14a8fa3a6ddb6740ff09f7aa4a3039d3ee5524513a8d4b65ac66e00d14ab509"
RECOFIT_MULTI_SIZE = 1571881721
MMFIT_ZIP_URL = "https://s3.eu-west-2.amazonaws.com/vradu.uk/mm-fit.zip"

SAMPLE_RATE_HZ = 50.0

# 18 Pure Real-Human Gym Classes (17 strength movements + non_exercise rejection class).
# Every strength ID matches an exact ExerciseDefinition.id in OpenMotraDomain/Resources/exercises.json.
REAL_CLASSES_18: List[str] = [
    "dumbbell_bicep_curl",
    "barbell_bench_press",
    "overhead_press",
    "lateral_raise",
    "barbell_row",
    "lat_pulldown",
    "rear_delt_fly",
    "overhead_tricep_extension",
    "dumbbell_tricep_kickback",
    "skull_crusher",
    "chest_dip",
    "push_up",
    "barbell_back_squat",
    "bodyweight_lunge",
    "kettlebell_swing",
    "sit_up",
    "russian_twist",
    "non_exercise",
]

# Explicit exact mapping over all 75 RecoFit strings: (exercise_id_or_None, arm_routing)
# arm_routing: "both" | "left" (slave) | "right" (master) | "negative" | "ignore"
RECOFIT_EXACT_MAP: Dict[str, Tuple[Optional[str], str]] = {
    # Bicep curls
    "Two-arm Dumbbell Curl (both arms, not alternating)": ("dumbbell_bicep_curl", "both"),
    "Bicep Curl": ("dumbbell_bicep_curl", "both"),
    "Biceps Curl (band)": ("dumbbell_bicep_curl", "both"),
    "Alternating Dumbbell Curl": ("dumbbell_bicep_curl", "both"),
    # Chest & Push
    "Chest Press (rack)": ("barbell_bench_press", "both"),
    "Pushup (knee or foot variation)": ("push_up", "both"),
    "Pushups": ("push_up", "both"),
    "Dip": ("chest_dip", "both"),
    # Shoulders
    "Shoulder Press (dumbbell)": ("overhead_press", "both"),
    "Squat Rack Shoulder Press": ("overhead_press", "both"),
    "Lateral Raise": ("lateral_raise", "both"),
    "Seated Back Fly": ("rear_delt_fly", "both"),
    # Back & Rows (strict arm routing prevents immobile-arm poisoning!)
    "Dumbbell Row (knee on bench) (right arm)": ("barbell_row", "right"),
    "Dumbbell Row (knee on bench) (left arm)": ("barbell_row", "left"),
    "Lawnmower (right arm)": ("barbell_row", "right"),
    "Lawnmower (left arm)": ("barbell_row", "left"),
    "Dumbbell Deadlift Row": ("barbell_row", "both"),
    "Band Pull-Down Row": ("lat_pulldown", "both"),
    # Triceps (properly separated by distinct biomechanical patterns!)
    "Overhead Triceps Extension": ("overhead_tricep_extension", "both"),
    "Triceps Kickback (knee on bench) (right arm)": ("dumbbell_tricep_kickback", "right"),
    "Triceps Kickback (knee on bench) (left arm)": ("dumbbell_tricep_kickback", "left"),
    "Triceps extension (lying down)": ("skull_crusher", "both"),
    "Triceps extension (lying down) (right arm)": ("skull_crusher", "right"),
    "Triceps extension (lying down) (left arm)": ("skull_crusher", "left"),
    # Legs & Hinge
    "Squat (arms in front of body, parallel to ground)": ("barbell_back_squat", "both"),
    "Squat": ("barbell_back_squat", "both"),
    "Dumbbell Squat (hands at side)": ("barbell_back_squat", "both"),
    "Squat (kettlebell / goblet)": ("barbell_back_squat", "both"),
    "Squat (hands behind head)": ("barbell_back_squat", "both"),
    "Squat Jump": ("barbell_back_squat", "both"),
    "Lunge (alternating both legs, weight optional)": ("bodyweight_lunge", "both"),
    "Walking lunge": ("bodyweight_lunge", "both"),
    "Kettlebell Swing": ("kettlebell_swing", "both"),
    # Core
    "Sit-up (hands positioned behind head)": ("sit_up", "both"),
    "Sit-ups": ("sit_up", "both"),
    "Butterfly Sit-up": ("sit_up", "both"),
    "Crunch": ("sit_up", "both"),
    "V-up": ("sit_up", "both"),
    "Russian Twist": ("russian_twist", "both"),
    # Repetitive extra lifts: use for exercise-agnostic rep counter ONLY (not classifier)
    "Burpee": (None, "rep_only"),
    "Medicine Ball Slam": (None, "rep_only"),
    "Wall Ball": (None, "rep_only"),
    "Jumping Jacks": (None, "rep_only"),
    "Box Jump (on bench)": (None, "rep_only"),
    "Fast Alternating Punches": (None, "ignore"),
    # Ambiguous spanning-both-arms unilateral labels: skip to avoid 50% idle arm contamination
    "Dumbbell Row (knee on bench) (label spans both arms)": (None, "ignore"),
    "Triceps Kickback (knee on bench) (label spans both arms)": (None, "ignore"),
    "Lawnmower (label spans both arms)": (None, "ignore"),
    "Overhead Triceps Extension (label spans both arms)": (None, "ignore"),
    # Explicit Non-Exercise & Hard-Negative segments (critical for 0 ghost sets!)
    "Non-Exercise": ("non_exercise", "negative"),
    "Rest": ("non_exercise", "negative"),
    "Walk": ("non_exercise", "negative"),
    "Tap Right Device": ("non_exercise", "negative"),
    "Tap Left Device": ("non_exercise", "negative"),
    "Tap IMU Device": ("non_exercise", "negative"),
    "Device on Table": ("non_exercise", "negative"),
    "Arm Band Adjustment": ("non_exercise", "negative"),
    "Static stretch": ("non_exercise", "negative"),
    "Static Stretch (at your own pace)": ("non_exercise", "negative"),
    "Dynamic Stretch (at your own pace)": ("non_exercise", "negative"),
    "Repetitive Stretching": ("non_exercise", "negative"),
    "Plank": ("non_exercise", "negative"),
    "Side Plank Right side": ("non_exercise", "negative"),
    "Side Plank Left side": ("non_exercise", "negative"),
    "Wall Squat": ("non_exercise", "negative"),
    "Power Boat pose": ("non_exercise", "negative"),
    "Running (treadmill)": ("non_exercise", "negative"),
    "Elliptical machine": ("non_exercise", "negative"),
    "Rowing machine": ("non_exercise", "negative"),
    "Jump Rope": ("non_exercise", "negative"),
    # Metadata / invalid
    "<Initial Activity>": (None, "ignore"),
    "Unlisted Exercise": (None, "ignore"),
    "Note": (None, "ignore"),
    "Arm straight up": (None, "ignore"),
    "Invalid": (None, "ignore"),
}

MMFIT_EXACT_MAP: Dict[str, Optional[str]] = {
    "squats": "barbell_back_squat",
    "lunges": "bodyweight_lunge",
    "bicep_curls": "dumbbell_bicep_curl",
    "situps": "sit_up",
    "pushups": "push_up",
    "tricep_extensions": "overhead_tricep_extension",
    "dumbbell_rows": "barbell_row",
    "dumbbell_shoulder_press": "overhead_press",
    "lateral_shoulder_raises": "lateral_raise",
    "jumping_jacks": None,  # rep_only
}


def download_file(url: str, dest: Path, label: str) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "OpenMotra-ML/2.0"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        total = int(resp.headers.get("Content-Length", "0") or "0")
        downloaded = 0
        last_pct = -10
        with tmp.open("wb") as f:
            while True:
                buf = resp.read(1024 * 1024)
                if not buf:
                    break
                f.write(buf)
                downloaded += len(buf)
                if total > 0:
                    pct = int(downloaded * 100 / total)
                    if pct >= last_pct + 20:
                        print(f"[{label}] {pct}% ({downloaded / 1e6:.1f} / {total / 1e6:.1f} MB)", flush=True)
                        last_pct = pct
    tmp.replace(dest)


def fetch_recofit(raw_dir: Path) -> Path:
    dest = raw_dir / "exercise_data.50.0000_multionly.mat"
    if dest.exists() and dest.stat().st_size == RECOFIT_MULTI_SIZE:
        print(f"[RecoFit] Using cached {dest}", flush=True)
        return dest
    payload = json.dumps({
        "operation": "download",
        "transfers": ["basic"],
        "objects": [{"oid": RECOFIT_MULTI_OID, "size": RECOFIT_MULTI_SIZE}],
    }).encode("utf-8")
    req = urllib.request.Request(
        RECOFIT_LFS_BATCH,
        data=payload,
        headers={
            "Accept": "application/vnd.git-lfs+json",
            "Content-Type": "application/vnd.git-lfs+json",
            "User-Agent": "OpenMotra-ML/2.0",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        href = json.loads(resp.read().decode("utf-8"))["objects"][0]["actions"]["download"]["href"]
    download_file(href, dest, "RecoFit")
    return dest


def fetch_mmfit(raw_dir: Path) -> Path:
    extract_dir = raw_dir / "mmfit_imu"
    marker = extract_dir / ".extracted_ok"
    if marker.exists():
        print(f"[MM-Fit] Using cached {extract_dir}", flush=True)
        return extract_dir
    zip_path = raw_dir / "mm-fit.zip"
    if not zip_path.exists() or zip_path.stat().st_size < 1_500_000_000:
        download_file(MMFIT_ZIP_URL, zip_path, "MM-Fit")
    extract_dir.mkdir(parents=True, exist_ok=True)
    kept = 0
    with zipfile.ZipFile(zip_path, "r") as zf:
        for member in zf.namelist():
            if member.endswith("/"):
                continue
            low = member.lower()
            if any(k in low for k in ["_sw_l_acc.npy", "_sw_l_gyr.npy", "_sw_r_acc.npy", "_sw_r_gyr.npy", "_labels.csv"]):
                parts = Path(member).parts
                rel = Path(*parts[-2:]) if len(parts) >= 2 else Path(parts[-1])
                target = extract_dir / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(member) as src, target.open("wb") as dst:
                    dst.write(src.read())
                kept += 1
    marker.write_text(f"extracted={kept}\n", encoding="utf-8")
    try:
        zip_path.unlink()
    except OSError:
        pass
    return extract_dir


def complementary_ahrs_apple_frame(
    acc_sf_g: np.ndarray,
    gyr_rads: np.ndarray,
    fs: float = 50.0,
    alpha: float = 0.985,
) -> Tuple[np.ndarray, np.ndarray]:
    """
    Fuses 50 Hz body-frame gyro (rad/s) and raw MEMS specific-force accel (g, +1g up)
    via gated complementary AHRS, then negates to match Apple Watch CMDeviceMotion convention:
      - gravity_apple:    unit vector pointing DOWN (-1g stationary)
      - userAccel_apple:  linear acceleration with rotating gravity cleanly removed (g)
    """
    n = len(acc_sf_g)
    dt = 1.0 / fs
    g_up = np.empty((n, 3), dtype=np.float64)

    # Initialize from median of first 0.5 s
    init_v = np.median(acc_sf_g[:min(n, 25)], axis=0)
    inorm = float(np.linalg.norm(init_v))
    g = init_v / inorm if inorm > 1e-6 else np.array([0.0, 0.0, 1.0])

    # Precompute norms for fast gating
    acc_norms = np.linalg.norm(acc_sf_g, axis=1)
    wx, wy, wz = gyr_rads[:, 0] * dt, gyr_rads[:, 1] * dt, gyr_rads[:, 2] * dt
    ax, ay, az = acc_sf_g[:, 0], acc_sf_g[:, 1], acc_sf_g[:, 2]
    gx, gy, gz = float(g[0]), float(g[1]), float(g[2])
    one_minus_a = 1.0 - alpha

    for t in range(n):
        # Exact infinitesimal body-frame update: dg = -(w x g) * dt
        dx = -(wy[t] * gz - wz[t] * gy)
        dy = -(wz[t] * gx - wx[t] * gz)
        dz = -(wx[t] * gy - wy[t] * gx)
        px = gx + dx
        py = gy + dy
        pz = gz + dz
        pn = math.sqrt(px * px + py * py + pz * pz)
        if pn > 1e-8:
            inv_p = 1.0 / pn
            px *= inv_p
            py *= inv_p
            pz *= inv_p

        an = acc_norms[t]
        if 0.65 < an < 1.35:
            inv_a = 1.0 / an
            gx = alpha * px + one_minus_a * (ax[t] * inv_a)
            gy = alpha * py + one_minus_a * (ay[t] * inv_a)
            gz = alpha * pz + one_minus_a * (az[t] * inv_a)
            gn = math.sqrt(gx * gx + gy * gy + gz * gz)
            if gn > 1e-8:
                inv_g = 1.0 / gn
                gx *= inv_g
                gy *= inv_g
                gz *= inv_g
        else:
            gx, gy, gz = px, py, pz

        g_up[t, 0] = gx
        g_up[t, 1] = gy
        g_up[t, 2] = gz

    lin_sf = acc_sf_g - g_up
    # Negate to Apple Watch CMDeviceMotion convention (total = gravity + userAccel = -specific_force)
    user_accel_apple = (-lin_sf).astype(np.float32)
    gravity_apple = (-g_up).astype(np.float32)
    return user_accel_apple, gravity_apple


def canonicalize_arm_to_left_wrist(stream_9xT: np.ndarray, is_right_arm: bool) -> np.ndarray:
    """
    Maps right-wrist IMU to canonical left-wrist crown-right frame via exact sagittal reflection:
      - Polar vectors (userAccel[0:3], gravity[6:9]): (-x, +y, +z)
      - Axial pseudovector (gyro[3:6]):               (+x, -y, -z)
    """
    if not is_right_arm:
        return stream_9xT
    out = stream_9xT.copy()
    out[0] = -out[0]  # ax
    out[6] = -out[6]  # grav_x
    out[4] = -out[4]  # gy
    out[5] = -out[5]  # gz
    return out


def align_rep_targets_v2(stream_9xT: np.ndarray, expected_reps: int, fs: float = 50.0) -> Optional[np.ndarray]:
    """
    Upgraded V2 rep-peak + unit-area density + active-span target builder.
    Evaluates PCA on userAccel, gyro, AND standardized 6-ch so rotational lifts (curls, raises)
    align cleanly without 2x-frequency centripetal artifacts.
    Requires EXACT `len(peaks) == expected_reps` (zero off-by-1 label noise!).
    Returns (5, T) float32: [sin_phase, cos_phase, peak_prob, rep_density, active_prob].
    """
    T = stream_9xT.shape[1]
    if expected_reps < 3 or T < int(expected_reps * 0.45 * fs) or T < 30:
        return None

    acc = stream_9xT[0:3, :].T.astype(np.float64)
    gyr = stream_9xT[3:6, :].T.astype(np.float64)
    b, a = butter(2, [0.18 / (0.5 * fs), 2.8 / (0.5 * fs)], btype="bandpass")
    acc_f = filtfilt(b, a, acc, axis=0)
    gyr_f = filtfilt(b, a, gyr, axis=0)

    def pca1(mat: np.ndarray) -> Optional[np.ndarray]:
        c = mat - mat.mean(axis=0, keepdims=True)
        if float(np.std(c)) < 1e-4:
            return None
        _, _, vt = np.linalg.svd(c, full_matrices=False)
        p = c @ vt[0]
        s = float(np.std(p))
        return (p / s) if s > 1e-4 else None

    std_6 = np.hstack([
        acc_f / max(0.05, float(np.std(acc_f))),
        gyr_f / max(0.15, float(np.std(gyr_f))),
    ])

    candidates: List[np.ndarray] = []
    for cand in (pca1(acc_f), pca1(gyr_f), pca1(std_6)):
        if cand is not None:
            candidates.append(cand)
    if not candidates:
        return None

    approx_period = T / float(expected_reps)
    min_dist = max(int(0.45 * fs), int(approx_period * 0.52))

    best_peaks = None
    best_score = 1e9
    for proj in candidates:
        # Deterministic sign anchor: positive third moment (sharper concentric peak) first
        for sign in (1.0, -1.0):
            sig = sign * proj
            peaks, props = find_peaks(sig, distance=min_dist, prominence=0.35)
            if len(peaks) == 0:
                continue
            if len(peaks) > expected_reps and len(peaks) <= expected_reps + 4:
                order = np.argsort(props["prominences"])[::-1][:expected_reps]
                peaks = np.sort(peaks[order])
            if len(peaks) != expected_reps:
                continue
            diffs = np.diff(peaks)
            med_d = float(np.median(diffs))
            if med_d < int(0.45 * fs) or med_d > int(6.0 * fs):
                continue
            cv = float(np.std(diffs) / max(1.0, float(np.mean(diffs))))
            # Prefer cleaner periodicity + stronger average prominence + positive skewness
            prom_mean = float(np.mean(sig[peaks]))
            skew = float(np.mean(sig ** 3))
            score = cv - 0.12 * min(2.0, prom_mean) - (0.04 if skew > 0 else 0.0)
            if score < best_score:
                best_score = score
                best_peaks = peaks

    if best_peaks is None or best_score > 0.42:
        return None

    diffs = np.diff(best_peaks)
    med_period = float(np.median(diffs))
    half_p = int(round(0.5 * med_period))
    act_start = max(0, int(best_peaks[0]) - half_p)
    act_end = min(T, int(best_peaks[-1]) + half_p)

    active_prob = np.zeros(T, dtype=np.float32)
    active_prob[act_start:act_end] = 1.0

    phase = np.zeros(T, dtype=np.float32)
    for idx in range(len(best_peaks) - 1):
        p0, p1 = int(best_peaks[idx]), int(best_peaks[idx + 1])
        span = max(1, p1 - p0)
        phase[p0:p1] = (math.pi / 2.0) + np.linspace(0.0, 2.0 * math.pi, span, endpoint=False)
    p_first = int(best_peaks[0])
    if p_first > act_start:
        phase[act_start:p_first] = (math.pi / 2.0) - (
            np.arange(p_first - act_start, 0, -1) * (2.0 * math.pi / med_period)
        )
    p_last = int(best_peaks[-1])
    if p_last < act_end:
        phase[p_last:act_end] = (math.pi / 2.0) + (
            np.arange(0, act_end - p_last) * (2.0 * math.pi / med_period)
        )

    sin_p = (np.sin(phase) * active_prob).astype(np.float32)
    cos_p = (np.cos(phase) * active_prob).astype(np.float32)

    sigma = max(3.0, min(6.5, med_period * 0.06))
    grid = np.arange(T, dtype=np.float64)
    peak_prob = np.zeros(T, dtype=np.float64)
    rep_density = np.zeros(T, dtype=np.float64)
    for pk in best_peaks:
        g = np.exp(-0.5 * ((grid - float(pk)) / sigma) ** 2)
        peak_prob = np.maximum(peak_prob, g)
        # Exact unit-area Gaussian kernel -> sum(rep_density) == expected_reps!
        g_sum = float(np.sum(g))
        if g_sum > 1e-8:
            rep_density += g / g_sum

    return np.vstack([
        sin_p,
        cos_p,
        peak_prob.astype(np.float32),
        rep_density.astype(np.float32),
        active_prob,
    ]).astype(np.float32)


def resample_recofit_channel(acc_m: np.ndarray, gyr_m: np.ndarray) -> Optional[Tuple[np.ndarray, np.ndarray]]:
    if acc_m.ndim != 2 or gyr_m.ndim != 2 or acc_m.shape[1] < 4 or gyr_m.shape[1] < 4:
        return None
    if len(acc_m) < 150 or len(gyr_m) < 150:
        return None
    acc_t, idx_a = np.unique(acc_m[:, 0], return_index=True)
    gyr_t, idx_g = np.unique(gyr_m[:, 0], return_index=True)
    t0 = max(float(acc_t[0]), float(gyr_t[0]))
    t1 = min(float(acc_t[-1]), float(gyr_t[-1]))
    if t1 - t0 < 4.0:
        return None
    t_grid = np.arange(t0, t1, 1.0 / SAMPLE_RATE_HZ)
    acc_xyz = np.column_stack([np.interp(t_grid, acc_t, acc_m[idx_a, c]) for c in (1, 2, 3)])
    gyr_xyz = np.column_stack([np.interp(t_grid, gyr_t, gyr_m[idx_g, c]) for c in (1, 2, 3)]) * (math.pi / 180.0)
    user_acc, grav = complementary_ahrs_apple_frame(acc_xyz, gyr_xyz, fs=SAMPLE_RATE_HZ)
    stream_9 = np.vstack([user_acc.T, gyr_xyz.astype(np.float32).T, grav.T])
    return t_grid, stream_9


def parse_recofit(mat_path: Path) -> Tuple[List[dict], List[dict]]:
    print(f"[RecoFit] Loading {mat_path}...", flush=True)
    mat = loadmat(str(mat_path), squeeze_me=True, struct_as_record=False)
    subj_data = mat["subject_data"]
    n_subjects = subj_data.shape[0]
    print(f"[RecoFit] Loaded {n_subjects} participants.", flush=True)

    sets: List[dict] = []
    negatives: List[dict] = []
    mapped_counts: Counter = Counter()
    unknown_labels: Counter = Counter()

    for s_idx in range(n_subjects):
        cell = subj_data[s_idx]
        if cell is None or (isinstance(cell, np.ndarray) and cell.size == 0):
            continue
        visits = cell if isinstance(cell, np.ndarray) else [cell]
        subj_id = f"recofit_{s_idx:03d}"
        subj_negs = 0

        for rec in visits:
            if rec is None or not hasattr(rec, "data") or not hasattr(rec, "activityStartMatrix"):
                continue
            data_obj = rec.data
            if not hasattr(data_obj, "accelDataMatrix") or not hasattr(data_obj, "gyroDataMatrix"):
                continue

            # Right arm (master) -> mirror-canonicalize to Left-Wrist frame
            master_res = resample_recofit_channel(
                np.asarray(data_obj.accelDataMatrix, dtype=np.float64),
                np.asarray(data_obj.gyroDataMatrix, dtype=np.float64),
            )
            if master_res is None:
                continue
            t_master, st_master = master_res
            st_master = canonicalize_arm_to_left_wrist(st_master, is_right_arm=True)

            # Left arm (slave, present in 120/126 visits) -> already Left-Wrist frame!
            t_slave, st_slave = None, None
            if hasattr(data_obj, "slaveAccelDataMatrix") and hasattr(data_obj, "slaveGyroDataMatrix"):
                sa = data_obj.slaveAccelDataMatrix
                sg = data_obj.slaveGyroDataMatrix
                if sa is not None and sg is not None:
                    slave_res = resample_recofit_channel(
                        np.asarray(sa, dtype=np.float64),
                        np.asarray(sg, dtype=np.float64),
                    )
                    if slave_res is not None:
                        t_slave, st_slave = slave_res

            act_mat = rec.activityStartMatrix
            if act_mat is None or (isinstance(act_mat, np.ndarray) and act_mat.size == 0):
                continue
            rows = [act_mat] if (isinstance(act_mat, np.ndarray) and act_mat.ndim == 1) else list(act_mat)

            for row in rows:
                if row is None or len(row) < 3:
                    continue
                raw_name = str(row[0]).strip() if row[0] is not None else ""
                try:
                    st_time = float(row[1])
                    en_time = float(row[2])
                except (TypeError, ValueError):
                    continue
                if en_time <= st_time + 2.5:
                    continue

                if raw_name not in RECOFIT_EXACT_MAP:
                    unknown_labels[raw_name] += 1
                    continue
                ex_id, routing = RECOFIT_EXACT_MAP[raw_name]
                if routing == "ignore":
                    continue

                reps = 0
                if len(row) >= 5 and row[4] is not None:
                    try:
                        rv = float(row[4])
                        if math.isfinite(rv) and rv > 0:
                            reps = int(round(rv))
                    except (TypeError, ValueError):
                        reps = 0

                def slice_arm(t_arr: np.ndarray, st_arr: np.ndarray) -> Optional[np.ndarray]:
                    i0 = int(np.searchsorted(t_arr, st_time))
                    i1 = int(np.searchsorted(t_arr, en_time))
                    if i1 - i0 < 120:
                        return None
                    seg = st_arr[:, i0:i1]
                    if not np.all(np.isfinite(seg)):
                        return None
                    return seg.copy()

                if routing == "negative":
                    if subj_negs >= 48:
                        continue
                    # Harvest crisp 5.12 s (256-frame) chunks from explicit Non-Exercise / hard-negative rows
                    for t_arr, st_arr in [(t_master, st_master), (t_slave, st_slave)]:
                        if t_arr is None or st_arr is None or subj_negs >= 48:
                            continue
                        seg = slice_arm(t_arr, st_arr)
                        if seg is None or seg.shape[1] < 256:
                            continue
                        step = max(256, (seg.shape[1] - 256) // 3 + 1)
                        for off in range(0, seg.shape[1] - 256 + 1, step):
                            negatives.append({
                                "dataset": "recofit",
                                "subject": subj_id,
                                "label": raw_name,
                                "stream": seg[:, off:off + 256].copy(),
                            })
                            subj_negs += 1
                            if subj_negs >= 48:
                                break
                    continue

                # Active lifting segments with strict arm routing
                arm_pairs = []
                if routing in ("both", "right", "rep_only"):
                    arm_pairs.append(("right", t_master, st_master))
                if routing in ("both", "left", "rep_only") and t_slave is not None and st_slave is not None:
                    arm_pairs.append(("left", t_slave, st_slave))

                for arm_name, t_arr, st_arr in arm_pairs:
                    seg = slice_arm(t_arr, st_arr)
                    if seg is None:
                        continue
                    # Reject genuinely immobile arm (e.g. accidental dead sensor)
                    if float(np.std(seg[0:3])) < 0.025 and float(np.std(seg[3:6])) < 0.08:
                        continue
                    if ex_id is not None:
                        mapped_counts[ex_id] += 1
                    sets.append({
                        "dataset": "recofit",
                        "subject": subj_id,
                        "arm": arm_name,
                        "exercise_id": ex_id,
                        "reps": reps,
                        "stream": seg,
                    })

    print(f"[RecoFit] Parsed {len(sets)} clean arm-sets and {len(negatives)} explicit negative/rest chunks.", flush=True)
    print(f"[RecoFit] Exact mapped class counts: {json.dumps(dict(sorted(mapped_counts.items())), indent=2)}", flush=True)
    if unknown_labels:
        print(f"[RecoFit] Unknown skipped labels: {unknown_labels.most_common(10)}", flush=True)
    return sets, negatives


def resample_mmfit_antialiased(acc: np.ndarray, gyr: np.ndarray) -> Optional[Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]]:
    """
    Sorts & deduplicates timestamps, masks gaps > 200 ms, applies 20 Hz Butterworth anti-aliasing
    low-pass filter on the 100 Hz grid before downsampling to 50 Hz, and runs AHRS into Apple frame.
    """
    t_a_ms, idx_a = np.unique(acc[:, 1], return_index=True)
    t_g_ms, idx_g = np.unique(gyr[:, 1], return_index=True)
    if len(t_a_ms) < 500 or len(t_g_ms) < 500:
        return None

    acc_frames_u = acc[idx_a, 0]
    t_a_s = t_a_ms / 1000.0
    t_g_s = t_g_ms / 1000.0
    acc_xyz = acc[idx_a, 2:5].astype(np.float64)
    gyr_xyz = gyr[idx_g, 2:5].astype(np.float64)

    # Units check
    if float(np.median(np.linalg.norm(acc_xyz, axis=1))) > 4.0:
        acc_xyz = acc_xyz / 9.80665
    if float(np.percentile(np.linalg.norm(gyr_xyz, axis=1), 95)) > 20.0:
        gyr_xyz = gyr_xyz * (math.pi / 180.0)

    t0 = max(float(t_a_s[0]), float(t_g_s[0]))
    t1 = min(float(t_a_s[-1]), float(t_g_s[-1]))
    if t1 - t0 < 15.0:
        return None

    # Uniform 100 Hz grid -> 20 Hz anti-aliasing LPF -> exact stride-2 downsample to 50.0 Hz
    t_100 = np.arange(t0, t1, 0.01)
    acc_100 = np.column_stack([np.interp(t_100, t_a_s, acc_xyz[:, c]) for c in range(3)])
    gyr_100 = np.column_stack([np.interp(t_100, t_g_s, gyr_xyz[:, c]) for c in range(3)])

    b_aa, a_aa = butter(4, 20.0 / 50.0, btype="lowpass")
    acc_50 = filtfilt(b_aa, a_aa, acc_100, axis=0)[::2]
    gyr_50 = filtfilt(b_aa, a_aa, gyr_100, axis=0)[::2]
    t_50 = t_100[::2]

    # Mark any timestamp gaps > 200 ms so we never slice sets or rest across sensor dropouts
    gap_mask = np.zeros(len(t_50), dtype=bool)
    for t_raw in (t_a_s, t_g_s):
        dt_raw = np.diff(t_raw)
        for g_idx in np.where(dt_raw > 0.20)[0]:
            i0 = int(np.searchsorted(t_50, t_raw[g_idx]))
            i1 = int(np.searchsorted(t_50, t_raw[g_idx + 1]))
            gap_mask[max(0, i0 - 25):min(len(t_50), i1 + 25)] = True

    user_acc, grav = complementary_ahrs_apple_frame(acc_50, gyr_50, fs=SAMPLE_RATE_HZ)
    stream_9 = np.vstack([user_acc.T, gyr_50.astype(np.float32).T, grav.T])
    return t_50, stream_9, gap_mask, acc_frames_u, t_a_s


def parse_mmfit(mmfit_dir: Path) -> Tuple[List[dict], List[dict]]:
    sets: List[dict] = []
    negatives: List[dict] = []
    mapped_counts: Counter = Counter()

    workout_dirs = sorted(p for p in mmfit_dir.iterdir() if p.is_dir())
    print(f"[MM-Fit] Scanning {len(workout_dirs)} workout directories...", flush=True)

    for wdir in workout_dirs:
        wid = wdir.name
        label_files = list(wdir.glob("*_labels.csv"))
        if not label_files:
            continue
        labels: List[Tuple[int, int, int, str]] = []
        with label_files[0].open("r", encoding="utf-8") as f:
            for line in f:
                parts = [p.strip() for p in line.strip().split(",")]
                if len(parts) < 4:
                    continue
                try:
                    labels.append((int(float(parts[0])), int(float(parts[1])), int(float(parts[2])), parts[3]))
                except ValueError:
                    continue

        workout_negs = 0
        for side, is_right in (("sw_l", False), ("sw_r", True)):
            acc_files = list(wdir.glob(f"*_{side}_acc.npy"))
            gyr_files = list(wdir.glob(f"*_{side}_gyr.npy"))
            if not acc_files or not gyr_files:
                continue
            res = resample_mmfit_antialiased(np.load(acc_files[0]), np.load(gyr_files[0]))
            if res is None:
                continue
            t_50, stream_9, gap_mask, acc_frames_u, t_a_s = res
            stream_9 = canonicalize_arm_to_left_wrist(stream_9, is_right_arm=is_right)

            busy_mask = gap_mask.copy()
            for start_fr, end_fr, reps, ex_raw in labels:
                idx_a0 = int(np.searchsorted(acc_frames_u, start_fr, side="left"))
                idx_a1 = int(np.searchsorted(acc_frames_u, end_fr, side="right"))
                if idx_a0 >= len(t_a_s) or idx_a1 <= idx_a0:
                    continue
                st_s = float(t_a_s[min(len(t_a_s) - 1, idx_a0)])
                en_s = float(t_a_s[min(len(t_a_s) - 1, idx_a1 - 1)])
                i0 = int(np.searchsorted(t_50, st_s))
                i1 = int(np.searchsorted(t_50, en_s))
                if i1 - i0 < 120:
                    continue
                busy_mask[max(0, i0 - 50):min(len(t_50), i1 + 50)] = True
                if np.any(gap_mask[i0:i1]):
                    continue  # Skip sets crossing a sensor dropout

                ex_id = MMFIT_EXACT_MAP.get(ex_raw)
                if ex_id is not None:
                    mapped_counts[ex_id] += 1
                sets.append({
                    "dataset": "mmfit",
                    "subject": f"mmfit_{wid}",
                    "arm": "right" if is_right else "left",
                    "exercise_id": ex_id,
                    "reps": reps,
                    "stream": stream_9[:, i0:i1].copy(),
                })

            # Per-workout balanced rest chunks (never starved on later workouts w12..w20!)
            idx = 0
            per_side_cap = 75
            side_negs = 0
            while idx + 256 < len(t_50) and side_negs < per_side_cap and workout_negs < 150:
                if not np.any(busy_mask[idx:idx + 256]):
                    negatives.append({
                        "dataset": "mmfit",
                        "subject": f"mmfit_{wid}",
                        "label": "mmfit_rest",
                        "stream": stream_9[:, idx:idx + 256].copy(),
                    })
                    side_negs += 1
                    workout_negs += 1
                    idx += 500
                else:
                    idx += 150

    print(f"[MM-Fit] Parsed {len(sets)} clean dual-wrist sets and {len(negatives)} balanced rest chunks.", flush=True)
    print(f"[MM-Fit] Exact mapped class counts: {json.dumps(dict(sorted(mapped_counts.items())), indent=2)}", flush=True)
    return sets, negatives


def main() -> None:
    parser = argparse.ArgumentParser(description="Build V2 9-ch AHRS-canonicalized RecoFit + MM-Fit cache")
    parser.add_argument("--raw-dir", type=Path, default=Path("data/raw"))
    args = parser.parse_args()
    args.raw_dir.mkdir(parents=True, exist_ok=True)

    mat_path = fetch_recofit(args.raw_dir)
    mm_dir = fetch_mmfit(args.raw_dir)

    r_sets, r_negs = parse_recofit(mat_path)
    m_sets, m_negs = parse_mmfit(mm_dir)

    all_sets = r_sets + m_sets
    all_negs = r_negs + m_negs

    cache_path = args.raw_dir / "real_imu_sets_v2.npz"
    streams = np.empty(len(all_sets), dtype=object)
    targets = np.empty(len(all_sets), dtype=object)
    datasets, subjects, exercise_ids, reps = [], [], [], []
    aligned_ok = 0

    for i, item in enumerate(all_sets):
        st = item["stream"].astype(np.float32)
        streams[i] = st
        datasets.append(item["dataset"])
        subjects.append(item["subject"])
        exercise_ids.append(item["exercise_id"] or "")
        reps.append(int(item["reps"]))
        tgt = align_rep_targets_v2(st, int(item["reps"]), fs=SAMPLE_RATE_HZ) if item["reps"] >= 3 else None
        targets[i] = tgt
        if tgt is not None:
            aligned_ok += 1

    neg_streams = np.stack([x["stream"].astype(np.float32) for x in all_negs])
    neg_subjects = np.array([x["subject"] for x in all_negs])
    neg_datasets = np.array([x["dataset"] for x in all_negs])

    np.savez_compressed(
        cache_path,
        streams=streams,
        datasets=np.array(datasets),
        subjects=np.array(subjects),
        exercise_ids=np.array(exercise_ids),
        reps=np.array(reps, dtype=np.int32),
        aligned_targets=targets,
        neg_streams=neg_streams,
        neg_subjects=neg_subjects,
        neg_datasets=neg_datasets,
        classes=np.array(REAL_CLASSES_18),
    )
    print(
        f"\n[DONE V2] Saved 9-ch AHRS cache -> {cache_path} ({cache_path.stat().st_size / 1e6:.1f} MB)\n"
        f"  Total real arm-sets: {len(all_sets)} | Exact-rep aligned sets: {aligned_ok} | Real negative/rest chunks: {len(all_negs)}",
        flush=True,
    )


if __name__ == "__main__":
    main()
