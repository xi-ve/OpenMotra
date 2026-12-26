#!/usr/bin/env python3
"""
V4 Public Real Wrist-IMU Dataset Preprocessor (UCI RecGym + UCI WISDM Smartwatch).

Produces canonical 50.0 Hz Apple Watch CMDeviceMotion-aligned 9-channel streams:
  [userAccel_x, userAccel_y, userAccel_z,   (g, Apple CMDeviceMotion sign)
   gyro_x,      gyro_y,      gyro_z,        (rad/s, right-hand rule)
   grav_x,      grav_y,      grav_z]        (unit gravity pointing down when sensor includes gravity;
                                             zeros when sensor outputs pre-fused linear acceleration)

Exact verified physical encodings:
  1. UCI RecGym (ID 1128, MIT License, 10 volunteers, 20 Hz, wrist-only filtered):
     - Bosch BNO055 NDOF hardware sensor fusion:
       * `A_x, A_y, A_z`: pre-fused linear acceleration (gravity ALREADY subtracted on-chip!),
         quantized at 0.01 m/s^2 over [-40, +40] m/s^2 and normalized to [0, 1] as (a_ms2 + 40)/80.
         Converted to canonical Apple userAccel (g): `-(A - 0.5) * (80.0 / 9.80665)`.
       * `G_x, G_y, G_z`: gyroscope quantized at 1/16 = 0.0625 deg/s (rounded to 0.01 deg/s)
         over [-800, +800] deg/s and normalized to [0, 1] as (g_dps + 800)/1600.
         Converted to rad/s: `(G - 0.5) * 1600.0 * (pi / 180.0)`.
     - Strict subject-disjoint splits across all 10 volunteers:
       * Train: recgym_01..recgym_07 (7) | Val: recgym_08 (1) | Test: recgym_09..recgym_10 (2)

  2. UCI WISDM Smartphone & Smartwatch (ID 507, 51 subjects, ~20 Hz, smartwatch-only):
     - Raw MEMS accelerometer in m/s^2 (includes ~9.81 m/s^2 gravity) -> divided by 9.80665 -> g.
     - Raw MEMS gyroscope in rad/s.
     - Timestamps aligned per (subject, activity), split on >1.0 s dropouts, resampled 20 -> 50 Hz,
       gravity separated via `complementary_ahrs_apple_frame` (exact ||gravity|| == 1.0).
     - Strict subject-disjoint splits across all 51 subjects: 35 Train / 6 Val / 10 Test.
     - All 18 real smartwatch ADLs mapped to `non_exercise` hard negatives.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np
from scipy.interpolate import CubicSpline
from scipy.signal import butter, filtfilt

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from datasets.fetch_real_datasets import SAMPLE_RATE_HZ, complementary_ahrs_apple_frame

G0 = 9.80665
RECGYM_FS = 20.0
RECGYM_ACC_SPAN_MS2 = 80.0    # BNO055 linear accel [-40, +40] m/s^2 -> step 0.01/80 = 0.000125
RECGYM_GYR_SPAN_DPS = 1600.0  # BNO055 gyro [-800, +800] deg/s -> step 0.0625/1600 (2-dp rounded)
WINDOW_FRAMES_50HZ = 320      # 6.40 s (>= CLS_WINDOW=160 and >= REP_WINDOW=256)

# Canonical OpenMotra taxonomy IDs (every strength ID exists verbatim in exercises.json!)
RECGYM_TO_CANONICAL: Dict[str, str] = {
    "BenchPress": "barbell_bench_press",
    "ArmCurl": "dumbbell_bicep_curl",
    "Squat": "barbell_back_squat",
    "LegPress": "leg_press",
    "LegCurl": "seated_leg_curl",
    "Adductor": "hip_adductor_machine",
    "Null": "non_exercise",
    "Walking": "non_exercise",
    "Running": "non_exercise",
    "Riding": "non_exercise",
    "StairClimber": "non_exercise",
    "RopeSkipping": "non_exercise",
}

RECGYM_TRAIN_SUBJECTS = frozenset({f"recgym_{i:02d}" for i in range(1, 8)})
RECGYM_VAL_SUBJECTS = frozenset({"recgym_08"})
RECGYM_TEST_SUBJECTS = frozenset({"recgym_09", "recgym_10"})

WISDM_ACTIVITY_NAMES: Dict[str, str] = {
    "A": "walking",
    "B": "jogging",
    "C": "stairs",
    "D": "sitting",
    "E": "standing",
    "F": "typing",
    "G": "brushing_teeth",
    "H": "eating_soup",
    "I": "eating_chips",
    "J": "eating_pasta",
    "K": "drinking_cup",
    "L": "eating_sandwich",
    "M": "kicking_soccer",
    "O": "playing_catch",
    "P": "dribbling_basketball",
    "Q": "writing",
    "R": "clapping",
    "S": "folding_clothes",
}


def make_wisdm_subject_splits(subjects: Sequence[str]) -> Tuple[frozenset[str], frozenset[str], frozenset[str]]:
    """Deterministic strict 3-way subject-disjoint split across WISDM subjects (35 / 6 / 10 for 51)."""
    uniq = sorted(set(subjects))
    n = len(uniq)
    if n < 3:
        raise ValueError(f"Need at least 3 WISDM subjects for 3-way split, got {n}")
    n_test = 10 if n == 51 else max(1, int(round(n * 0.20)))
    n_val = 6 if n == 51 else max(1, int(round(n * 0.12)))
    n_train = n - n_val - n_test
    train_s = frozenset(uniq[:n_train])
    val_s = frozenset(uniq[n_train:n_train + n_val])
    test_s = frozenset(uniq[n_train + n_val:])
    assert train_s.isdisjoint(val_s) and train_s.isdisjoint(test_s) and val_s.isdisjoint(test_s)
    return train_s, val_s, test_s


def _auto_scale_imu_units(acc_xyz: np.ndarray, gyr_xyz: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    """Converts physical accel (m/s^2 -> g if median norm > 4) and gyro (deg/s -> rad/s if p95 > 25)."""
    acc_norm = float(np.median(np.linalg.norm(acc_xyz, axis=1)))
    acc_g = (acc_xyz / G0) if acc_norm > 4.0 else acc_xyz.copy()
    gyr_p95 = float(np.percentile(np.linalg.norm(gyr_xyz, axis=1), 95))
    gyr_rads = (gyr_xyz * (math.pi / 180.0)) if gyr_p95 > 25.0 else gyr_xyz.copy()
    return acc_g, gyr_rads


def _interp_triad_to_grid(t_src: np.ndarray, xyz: np.ndarray, t_dst: np.ndarray) -> np.ndarray:
    """Interpolates `(N, 3)` sensor samples onto `t_dst` via natural CubicSpline (or linear fallback)."""
    if len(t_src) >= 4 and np.all(np.diff(t_src) > 1e-6):
        return CubicSpline(t_src, xyz, axis=0, bc_type="natural")(t_dst)
    return np.column_stack([np.interp(t_dst, t_src, xyz[:, c]) for c in range(3)])


def _resample_imu_pair_to_50hz(
    t_acc: np.ndarray,
    acc: np.ndarray,
    t_gyr: np.ndarray,
    gyr: np.ndarray,
    src_fs: float,
    t_start: Optional[float] = None,
    t_end: Optional[float] = None,
) -> Tuple[np.ndarray, np.ndarray]:
    """
    Resamples `(N_a, 3)` accel & `(N_g, 3)` gyro (sharing or separate timestamps) onto an exact
    50.0 Hz grid with anti-aliasing 4th-order Butterworth low-pass filtering below source Nyquist.
    """
    t0 = max(float(t_acc[0]), float(t_gyr[0])) if t_start is None else float(t_start)
    t1 = min(float(t_acc[-1]), float(t_gyr[-1])) if t_end is None else float(t_end)
    n50 = int(math.floor((t1 - t0) * SAMPLE_RATE_HZ)) + 1
    t50 = np.clip(t0 + np.arange(n50, dtype=np.float64) / SAMPLE_RATE_HZ, t0, t1)

    a50 = _interp_triad_to_grid(t_acc, acc, t50)
    g50 = _interp_triad_to_grid(t_gyr, gyr, t50)

    # Anti-alias low-pass below source Nyquist (e.g. 9.2 Hz for 20 Hz sensors)
    if n50 >= 24:
        cutoff_hz = min(18.0, 0.46 * src_fs)
        b, a = butter(4, cutoff_hz / (0.5 * SAMPLE_RATE_HZ), btype="low")
        a50 = filtfilt(b, a, a50, axis=0)
        g50 = filtfilt(b, a, g50, axis=0)
    return a50.astype(np.float64), g50.astype(np.float64)


def convert_recgym_bout_to_stream9(
    raw_6: np.ndarray,
    fs_in: float = RECGYM_FS,
) -> Tuple[np.ndarray, bool]:
    """
    Converts a contiguous RecGym wrist bout `(N, 6)` of `[A_x,A_y,A_z,G_x,G_y,G_z]` to canonical
    50 Hz `(9, T)` `[userAccel(3), gyro(3), gravity(3)]`.

    Handles BOTH pre-normalized BNO055 linear accel (gravity already removed on-chip, default in
    UCI RecGym.csv) AND raw specific-force accel (if static ~1g gravity is detected).
    Returns `(stream9_float32, has_gravity)`.
    """
    arr = np.asarray(raw_6, dtype=np.float64)
    a_raw = arr[:, 0:3]
    g_raw = arr[:, 3:6]

    # Detect UCI RecGym [0, 1] min-max scaled BNO055 encoding vs physical units
    is_recgym_bno055_linear = (
        float(np.min(a_raw)) >= -0.05
        and float(np.max(a_raw)) <= 1.05
        and abs(float(np.median(a_raw)) - 0.5) < 0.15
    )
    if is_recgym_bno055_linear:
        acc_g = (a_raw - 0.5) * (RECGYM_ACC_SPAN_MS2 / G0)
        gyr_rads = (g_raw - 0.5) * RECGYM_GYR_SPAN_DPS * (math.pi / 180.0)
    else:
        acc_g, gyr_rads = _auto_scale_imu_units(a_raw, g_raw)

    t_src = np.arange(len(acc_g), dtype=np.float64) / float(fs_in)
    a50, g50 = _resample_imu_pair_to_50hz(t_src, acc_g, t_src, gyr_rads, src_fs=fs_in)

    # BNO055 VECTOR_LINEARACCEL in UCI RecGym already subtracted gravity on-chip.
    # Only run AHRS gravity separation when raw specific-force accel (including ~1g gravity) is provided.
    med_norm = float(np.median(np.linalg.norm(a50, axis=1)))
    mean_norm = float(np.linalg.norm(np.mean(a50, axis=0)))
    if (not is_recgym_bno055_linear) and (0.65 <= med_norm <= 1.45) and (mean_norm >= 0.45):
        user_acc, grav = complementary_ahrs_apple_frame(a50, g50, fs=SAMPLE_RATE_HZ)
        has_gravity = True
    else:
        # Linear acceleration (gravity already removed on-chip); negate to Apple CMDeviceMotion sign
        user_acc = (-a50).astype(np.float32)
        grav = np.zeros_like(user_acc, dtype=np.float32)
        has_gravity = False

    stream9 = np.vstack([user_acc.T, g50.astype(np.float32).T, grav.T]).astype(np.float32)
    return stream9, has_gravity


def parse_recgym_wrist(
    csv_path: Path,
    min_bout_samples_20hz: int = 60,
    max_null_chunks_per_subject: int = 120,
) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    """
    Parses UCI `RecGym.csv`, strictly filtering to `Position == 'wrist'`, converting units,
    resampling 20 -> 50 Hz, segmenting contiguous bouts into clean sets/windows, and assigning
    strict subject-disjoint splits across all 10 volunteers.
    """
    if not csv_path.exists():
        raise FileNotFoundError(f"RecGym CSV not found: {csv_path}")

    print(f"[RecGym] Streaming wrist-only rows from {csv_path}...", flush=True)
    raw_bouts: List[Tuple[str, str, str, np.ndarray]] = []
    cur_key: Optional[Tuple[str, str, str]] = None
    cur_rows: List[List[float]] = []

    total_rows = 0
    wrist_rows = 0
    skipped_positions: Counter = Counter()

    with csv_path.open("r", encoding="utf-8", newline="") as f:
        reader = csv.reader(f)
        header = next(reader)
        col = {name.strip(): idx for idx, name in enumerate(header)}
        i_subj = col["Subject"]
        i_pos = col["Position"]
        i_sess = col["Session"]
        i_ax, i_ay, i_az = col["A_x"], col["A_y"], col["A_z"]
        i_gx, i_gy, i_gz = col["G_x"], col["G_y"], col["G_z"]
        i_work = col["Workout"]

        for row in reader:
            total_rows += 1
            pos = row[i_pos].strip()
            if pos != "wrist":
                skipped_positions[pos] += 1
                continue
            wrist_rows += 1
            key = (row[i_subj].strip(), row[i_sess].strip(), row[i_work].strip())
            if key != cur_key:
                if cur_key is not None and len(cur_rows) >= min_bout_samples_20hz:
                    raw_bouts.append((cur_key[0], cur_key[1], cur_key[2], np.asarray(cur_rows, dtype=np.float32)))
                cur_key = key
                cur_rows = []
            cur_rows.append([
                float(row[i_ax]), float(row[i_ay]), float(row[i_az]),
                float(row[i_gx]), float(row[i_gy]), float(row[i_gz]),
            ])

    if cur_key is not None and len(cur_rows) >= min_bout_samples_20hz:
        raw_bouts.append((cur_key[0], cur_key[1], cur_key[2], np.asarray(cur_rows, dtype=np.float32)))

    records: List[Dict[str, Any]] = []
    null_per_subj: Counter = Counter()
    class_counts: Counter = Counter()
    split_counts: Counter = Counter()
    raw_workout_counts: Counter = Counter()
    has_grav_count = 0

    for subj_raw, sess_raw, workout, arr6 in raw_bouts:
        if workout not in RECGYM_TO_CANONICAL:
            continue
        canonical = RECGYM_TO_CANONICAL[workout]
        subj_id = f"recgym_{int(subj_raw):02d}"
        if subj_id in RECGYM_TRAIN_SUBJECTS:
            split = "train"
        elif subj_id in RECGYM_VAL_SUBJECTS:
            split = "val"
        elif subj_id in RECGYM_TEST_SUBJECTS:
            split = "test"
        else:
            continue

        stream9, has_grav = convert_recgym_bout_to_stream9(arr6, fs_in=RECGYM_FS)
        if not np.all(np.isfinite(stream9)):
            continue
        T = stream9.shape[1]
        if T < 140:
            continue

        is_neg = (canonical == "non_exercise")
        if is_neg:
            # Slice continuous cardio / Null bouts into clean non-overlapping 6.4 s (320-frame) windows
            if T < WINDOW_FRAMES_50HZ:
                chunks = [stream9]
            else:
                step = WINDOW_FRAMES_50HZ
                if workout == "Null":
                    rem = max_null_chunks_per_subject - null_per_subj[subj_id]
                    if rem <= 0:
                        continue
                    starts = list(range(0, T - WINDOW_FRAMES_50HZ + 1, step))
                    # Sample evenly across long Null bouts rather than only the start
                    if len(starts) > 8:
                        pick = np.linspace(0, len(starts) - 1, 8, dtype=int)
                        starts = [starts[p] for p in pick]
                    starts = starts[:rem]
                else:
                    starts = list(range(0, T - WINDOW_FRAMES_50HZ + 1, step))
                chunks = [stream9[:, s:s + WINDOW_FRAMES_50HZ].copy() for s in starts]
        else:
            # Keep active exercise sets intact; only split unusually long (>30 s) bouts into ~15 s sets
            max_set_frames = 1500
            if T <= max_set_frames:
                chunks = [stream9]
            else:
                chunks = [
                    stream9[:, s:min(T, s + 750)].copy()
                    for s in range(0, T - 200, 750)
                    if min(T, s + 750) - s >= 200
                ]

        for ch in chunks:
            if workout == "Null":
                if null_per_subj[subj_id] >= max_null_chunks_per_subject:
                    break
                null_per_subj[subj_id] += 1
            if has_grav:
                has_grav_count += 1
            class_counts[canonical] += 1
            split_counts[split] += 1
            raw_workout_counts[workout] += 1
            records.append({
                "dataset": "recgym",
                "subject": subj_id,
                "session": str(sess_raw),
                "position": "wrist",
                "split": split,
                "exercise_id": canonical,
                "raw_activity": workout,
                "has_gravity": bool(has_grav),
                "stream": ch.astype(np.float32),
            })

    summary = {
        "total_csv_rows": total_rows,
        "wrist_rows": wrist_rows,
        "skipped_non_wrist_rows": dict(skipped_positions),
        "raw_wrist_bouts": len(raw_bouts),
        "emitted_windows": len(records),
        "has_gravity_windows": has_grav_count,
        "splits": dict(split_counts),
        "canonical_classes": dict(sorted(class_counts.items())),
        "raw_workouts": dict(sorted(raw_workout_counts.items())),
        "train_subjects": sorted(RECGYM_TRAIN_SUBJECTS),
        "val_subjects": sorted(RECGYM_VAL_SUBJECTS),
        "test_subjects": sorted(RECGYM_TEST_SUBJECTS),
    }
    print(
        f"[RecGym] Wrist-only parsed: {wrist_rows:,}/{total_rows:,} rows -> {len(records):,} segments "
        f"(train={split_counts['train']}, val={split_counts['val']}, test={split_counts['test']})",
        flush=True,
    )
    return records, summary


def _read_wisdm_sensor_file(path: Path) -> Dict[str, Tuple[np.ndarray, np.ndarray]]:
    """
    Reads one WISDM smartwatch sensor file (`data_<id>_accel_watch.txt` or `*_gyro_watch.txt`).
    Returns dict mapping `activity_code -> (timestamps_s, xyz_float64)`.
    """
    by_act: Dict[str, List[Tuple[float, float, float, float]]] = defaultdict(list)
    with path.open("r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.strip().rstrip(";").strip()
            if not s:
                continue
            parts = s.split(",")
            if len(parts) < 6:
                continue
            act = parts[1].strip()
            if act not in WISDM_ACTIVITY_NAMES:
                continue
            try:
                ts = float(parts[2])
                x = float(parts[3])
                y = float(parts[4])
                z = float(parts[5])
            except ValueError:
                continue
            if math.isfinite(ts) and math.isfinite(x) and math.isfinite(y) and math.isfinite(z):
                by_act[act].append((ts, x, y, z))

    out: Dict[str, Tuple[np.ndarray, np.ndarray]] = {}
    for act, rows in by_act.items():
        if len(rows) < 60:
            continue
        arr = np.asarray(rows, dtype=np.float64)
        # Deduplicate & sort timestamps
        t_raw, idx = np.unique(arr[:, 0], return_index=True)
        if len(t_raw) < 60:
            continue
        diffs = np.diff(t_raw)
        med_dt = float(np.median(diffs[diffs > 0])) if np.any(diffs > 0) else 0.0
        if med_dt <= 0:
            continue
        # Auto-scale timestamps to seconds (WISDM uses nanoseconds: ~5e7 ns at 20 Hz)
        if med_dt > 1e6:
            scale = 1e-9
        elif med_dt > 1e3:
            scale = 1e-6
        elif med_dt > 5.0:
            scale = 1e-3
        else:
            scale = 1.0
        t_s = t_raw * scale
        out[act] = (t_s, arr[idx, 1:4])
    return out


def _contiguous_runs(t_s: np.ndarray, max_gap_s: float = 1.0) -> List[Tuple[int, int]]:
    """Splits sorted timestamps into contiguous `(start_idx, end_idx)` runs separated by gaps > max_gap_s."""
    if len(t_s) < 2:
        return []
    cuts = np.where(np.diff(t_s) > max_gap_s)[0] + 1
    edges = [0] + cuts.tolist() + [len(t_s)]
    return [(edges[i], edges[i + 1]) for i in range(len(edges) - 1) if edges[i + 1] - edges[i] >= 60]


def align_and_convert_wisdm_pair(
    t_acc: np.ndarray,
    acc_xyz: np.ndarray,
    t_gyr: np.ndarray,
    gyr_xyz: np.ndarray,
    max_chunks: int = 18,
) -> List[np.ndarray]:
    """
    Aligns one WISDM `(subject, activity)` smartwatch accel + gyro pair cleanly across timestamp
    gaps, converts accel m/s^2 -> g, verifies gyro rad/s, resamples ~20 -> 50 Hz, separates
    gravity via `complementary_ahrs_apple_frame`, and slices 6.4 s (320-frame) canonical windows.
    """
    acc_g, gyr_rads = _auto_scale_imu_units(acc_xyz, gyr_xyz)

    acc_runs = _contiguous_runs(t_acc, max_gap_s=1.0)
    gyr_runs = _contiguous_runs(t_gyr, max_gap_s=1.0)

    chunks: List[np.ndarray] = []
    for a0, a1 in acc_runs:
        ta, xa = t_acc[a0:a1], acc_g[a0:a1]
        for g0, g1 in gyr_runs:
            tg, xg = t_gyr[g0:g1], gyr_rads[g0:g1]
            t0 = max(float(ta[0]), float(tg[0]))
            t1 = min(float(ta[-1]), float(tg[-1]))
            if t1 - t0 < 6.5:
                continue

            dt_a = float(np.median(np.diff(ta)))
            src_fs = float(np.clip(1.0 / max(1e-4, dt_a), 10.0, 100.0))
            a50, g50 = _resample_imu_pair_to_50hz(ta, xa, tg, xg, src_fs=src_fs, t_start=t0, t_end=t1)
            n50 = len(a50)
            if n50 < WINDOW_FRAMES_50HZ:
                continue

            user_acc, grav = complementary_ahrs_apple_frame(a50, g50, fs=SAMPLE_RATE_HZ)
            stream9 = np.vstack([user_acc.T, g50.astype(np.float32).T, grav.T]).astype(np.float32)
            if not np.all(np.isfinite(stream9)):
                continue

            # Trim first 1.0 s (50 frames) after AHRS init so gravity estimate is fully settled
            start_off = 50 if n50 >= WINDOW_FRAMES_50HZ + 50 else 0
            for s in range(start_off, n50 - WINDOW_FRAMES_50HZ + 1, WINDOW_FRAMES_50HZ):
                chunks.append(stream9[:, s:s + WINDOW_FRAMES_50HZ].copy())
                if len(chunks) >= max_chunks:
                    return chunks
    return chunks


def parse_wisdm_smartwatch(
    wisdm_dir: Path,
    max_chunks_per_subject_activity: int = 18,
) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    """
    Parses UCI WISDM Smartwatch raw accel + gyro files across all 51 subjects & 18 ADLs,
    assigning strict subject-disjoint splits (35 Train / 6 Val / 10 Test) and mapping all
    real smartwatch ADLs to `non_exercise`.
    """
    accel_files = sorted(wisdm_dir.rglob("data_*_accel_watch.txt"))
    gyro_files = sorted(wisdm_dir.rglob("data_*_gyro_watch.txt"))
    if not accel_files or not gyro_files:
        raise FileNotFoundError(f"WISDM smartwatch accel/gyro txt files not found under {wisdm_dir}")

    accel_by_subj = {p.name.split("_")[1]: p for p in accel_files}
    gyro_by_subj = {p.name.split("_")[1]: p for p in gyro_files}
    common_raw_subjs = sorted(set(accel_by_subj) & set(gyro_by_subj))
    subj_ids = [f"wisdm_{s}" for s in common_raw_subjs]
    train_s, val_s, test_s = make_wisdm_subject_splits(subj_ids)

    print(
        f"[WISDM] Found {len(common_raw_subjs)} paired smartwatch subjects "
        f"(train={len(train_s)}, val={len(val_s)}, test={len(test_s)})",
        flush=True,
    )

    records: List[Dict[str, Any]] = []
    act_counts: Counter = Counter()
    split_counts: Counter = Counter()
    native_fs_list: List[float] = []

    for raw_s in common_raw_subjs:
        subj_id = f"wisdm_{raw_s}"
        split = "train" if subj_id in train_s else ("val" if subj_id in val_s else "test")
        acc_map = _read_wisdm_sensor_file(accel_by_subj[raw_s])
        gyr_map = _read_wisdm_sensor_file(gyro_by_subj[raw_s])

        for act in sorted(set(acc_map) & set(gyr_map)):
            t_acc, x_acc = acc_map[act]
            t_gyr, x_gyr = gyr_map[act]
            dts = np.diff(t_acc)
            good_dt = dts[(dts > 0.005) & (dts < 0.5)]
            if len(good_dt) > 0:
                native_fs_list.append(float(1.0 / np.median(good_dt)))

            chunks = align_and_convert_wisdm_pair(
                t_acc, x_acc, t_gyr, x_gyr, max_chunks=max_chunks_per_subject_activity
            )
            for ch in chunks:
                act_counts[act] += 1
                split_counts[split] += 1
                records.append({
                    "dataset": "wisdm",
                    "subject": subj_id,
                    "session": "watch",
                    "position": "wrist",
                    "split": split,
                    "exercise_id": "non_exercise",
                    "raw_activity": act,
                    "activity_name": WISDM_ACTIVITY_NAMES[act],
                    "has_gravity": True,
                    "stream": ch.astype(np.float32),
                })

    summary = {
        "n_subjects": len(common_raw_subjs),
        "n_activities_found": len(act_counts),
        "median_native_hz": round(float(np.median(native_fs_list)), 2) if native_fs_list else None,
        "emitted_windows": len(records),
        "splits": dict(split_counts),
        "activity_counts": {f"{k}_{WISDM_ACTIVITY_NAMES[k]}": v for k, v in sorted(act_counts.items())},
        "train_subjects": sorted(train_s),
        "val_subjects": sorted(val_s),
        "test_subjects": sorted(test_s),
    }
    print(
        f"[WISDM] Parsed {len(records):,} 6.4s smartwatch ADL windows across {len(act_counts)} activities "
        f"(train={split_counts['train']}, val={split_counts['val']}, test={split_counts['test']})",
        flush=True,
    )
    return records, summary


def compute_signal_parity_stats(records: List[Dict[str, Any]], label: str) -> Dict[str, Any]:
    """Computes gravity norm, userAccel RMS, gyro RMS, and NaN/Inf invariants for parity verification."""
    if not records:
        return {"label": label, "count": 0}
    nan_count = 0
    grav_norms: List[float] = []
    grav_max_errs: List[float] = []
    acc_rms_list: List[float] = []
    gyr_rms_list: List[float] = []
    by_class_acc: Dict[str, List[float]] = defaultdict(list)
    by_class_gyr: Dict[str, List[float]] = defaultdict(list)

    for r in records:
        st = r["stream"].astype(np.float32)
        if not np.all(np.isfinite(st)):
            nan_count += 1
            continue
        a_rms = float(np.sqrt(np.mean(np.sum(st[0:3] ** 2, axis=0))))
        g_rms = float(np.sqrt(np.mean(np.sum(st[3:6] ** 2, axis=0))))
        acc_rms_list.append(a_rms)
        gyr_rms_list.append(g_rms)
        by_class_acc[r["exercise_id"]].append(a_rms)
        by_class_gyr[r["exercise_id"]].append(g_rms)
        if r.get("has_gravity", True):
            gn = np.linalg.norm(st[6:9], axis=0)
            grav_norms.append(float(np.mean(gn)))
            grav_max_errs.append(float(np.max(np.abs(gn - 1.0))))

    return {
        "label": label,
        "count": len(records),
        "nan_or_inf_streams": nan_count,
        "gravity_bearing_streams": len(grav_norms),
        "gravity_norm_mean": round(float(np.mean(grav_norms)), 5) if grav_norms else 0.0,
        "gravity_norm_max_err": round(float(np.max(grav_max_errs)), 5) if grav_max_errs else 0.0,
        "user_accel_rms_mean_g": round(float(np.mean(acc_rms_list)), 4),
        "gyro_rms_mean_rads": round(float(np.mean(gyr_rms_list)), 4),
        "per_class_rms": {
            c: {
                "count": len(by_class_acc[c]),
                "user_accel_rms_g": round(float(np.mean(by_class_acc[c])), 4),
                "gyro_rms_rads": round(float(np.mean(by_class_gyr[c])), 4),
            }
            for c in sorted(by_class_acc)
        },
    }


def compute_reference_parity(real_npz_path: Path) -> Dict[str, Any]:
    """Computes RecoFit & MM-Fit signal-domain reference metrics from `real_imu_sets_v2.npz`."""
    if not real_npz_path.exists():
        return {}
    z = np.load(real_npz_path, allow_pickle=True)
    streams = z["streams"]
    datasets = z["datasets"]
    ex_ids = z["exercise_ids"]
    out: Dict[str, Any] = {}
    for ds_name in ("recofit", "mmfit"):
        recs = [
            {"exercise_id": str(ex_ids[i]) or "rep_only", "stream": streams[i], "has_gravity": True}
            for i in range(len(streams))
            if str(datasets[i]) == ds_name
        ]
        out[ds_name] = compute_signal_parity_stats(recs, ds_name)
    return out


def save_v4_npz(records: List[Dict[str, Any]], out_path: Path) -> None:
    """Saves processed V4 records into compressed `.npz` with full metadata & split labels."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    n = len(records)
    streams = np.empty(n, dtype=object)
    for i, r in enumerate(records):
        streams[i] = r["stream"].astype(np.float32)

    np.savez_compressed(
        out_path,
        streams=streams,
        datasets=np.array([r["dataset"] for r in records]),
        subjects=np.array([r["subject"] for r in records]),
        positions=np.array([r["position"] for r in records]),
        splits=np.array([r["split"] for r in records]),
        exercise_ids=np.array([r["exercise_id"] for r in records]),
        raw_activities=np.array([r["raw_activity"] for r in records]),
        has_gravity=np.array([bool(r["has_gravity"]) for r in records], dtype=bool),
    )
    size_mb = out_path.stat().st_size / (1024 * 1024)
    print(f"[Save] Wrote {out_path} ({size_mb:.1f} MB, {n:,} streams)", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Build V4 canonical 50 Hz RecGym + WISDM smartwatch caches")
    parser.add_argument("--raw-dir", type=Path, default=ML_ROOT / "data" / "raw")
    parser.add_argument("--out-dir", type=Path, default=ML_ROOT / "data" / "processed_v4")
    parser.add_argument("--only", choices=("all", "recgym", "wisdm"), default="all")
    args = parser.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    parity_path = args.out_dir / "v4_dataset_parity.json"
    parity_report: Dict[str, Any] = {}
    if parity_path.exists():
        try:
            parity_report = json.loads(parity_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            parity_report = {}

    if "reference_real" not in parity_report:
        parity_report["reference_real"] = compute_reference_parity(args.raw_dir / "real_imu_sets_v2.npz")

    if args.only in ("all", "recgym"):
        rg_records, rg_summary = parse_recgym_wrist(args.raw_dir / "recgym" / "RecGym.csv")
        rg_parity = compute_signal_parity_stats(rg_records, "recgym_wrist")
        save_v4_npz(rg_records, args.out_dir / "recgym_v4.npz")
        parity_report["recgym"] = {"summary": rg_summary, "parity": rg_parity}
        print(f"[RecGym Parity] {json.dumps(rg_parity, indent=2)}", flush=True)

    if args.only in ("all", "wisdm"):
        wi_records, wi_summary = parse_wisdm_smartwatch(args.raw_dir / "wisdm")
        wi_parity = compute_signal_parity_stats(wi_records, "wisdm_watch")
        save_v4_npz(wi_records, args.out_dir / "wisdm_watch_v4.npz")
        parity_report["wisdm"] = {"summary": wi_summary, "parity": wi_parity}
        print(f"[WISDM Parity] {json.dumps(wi_parity, indent=2)}", flush=True)

    parity_path.write_text(json.dumps(parity_report, indent=2), encoding="utf-8")
    print(f"[Parity Report] Saved -> {parity_path}", flush=True)


if __name__ == "__main__":
    main()
