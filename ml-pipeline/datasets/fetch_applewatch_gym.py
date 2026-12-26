#!/usr/bin/env python3
"""
Apple Watch SE Real Commercial-Gym IMU Dataset Parser (Whales1and2, MIT License).

Parses all 164 native 100 Hz Apple Watch SE `CMDeviceMotion` CSV recordings from
`ml-pipeline/data/raw/applewatch_gym/Whales1and2_Raw_Labelled/` into OpenMotra's canonical
50 Hz 9-channel format `[userAccel(3, g), gyro(3, rad/s), gravity(3, unit g)]`:
  - Drops empty/non-finite leading & trailing rows
  - Auto-corrects the 3 SI-unit (`m/s^2`, `||g|| ~ 9.81`) recordings to exact `g` units
  - Trims first 1.5 s and last 1.5 s (150 samples each end at 100 Hz)
  - Decimates 100 Hz -> 50 Hz via `scipy.signal.resample_poly(x, 1, 2)`
  - Renormalizes gravity to exact unit norm (`||g|| == 1.0`)
  - Maps all 21 raw activity codes to canonical 38-class OpenMotra exercise IDs
  - Enforces a STRICT chronological workout-date-disjoint split (`~65%` train dates / `~35%`
    held-out unseen future test dates, ZERO date overlap!)
  - Extracts real Apple Watch SE high-frequency MEMS residual noise chunks strictly from
    train dates ONLY (`split == "train"`) for zero-leakage sim-to-real texture injection
"""

from __future__ import annotations

import argparse
import csv
import json
import re
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np
from scipy.signal import butter, filtfilt, resample_poly

ML_ROOT = Path(__file__).resolve().parent.parent
RAW_APPLEWATCH_DIR = ML_ROOT / "data" / "raw" / "applewatch_gym" / "Whales1and2_Raw_Labelled"
DEFAULT_OUT_NPZ = ML_ROOT / "data" / "processed_v4" / "applewatch_gym_v5.npz"

G0 = 9.80665
FS_IN = 100.0
FS_OUT = 50.0
TRIM_SAMPLES_100HZ = 150  # 1.5 s each end at 100 Hz

# Exact mapping of all 21 Whales1and2 Apple Watch SE exercise codes -> OpenMotra 38-class IDs
APPLEWATCH_CODE_TO_CLASS: Dict[str, str] = {
    "APULL": "pull_up",
    "SBLP": "lat_pulldown",
    "CGCR": "cable_v_handle_seated_row",
    "NGCR": "cable_v_handle_seated_row",
    "MGTBR": "chest_supported_row",
    "IDBC": "dumbbell_bicep_curl",
    "AIDBC": "dumbbell_bicep_curl",
    "PREC": "preacher_curl",
    "30DBP": "incline_dumbbell_press",
    "45DBP": "incline_dumbbell_press",
    "30BP": "barbell_bench_press",
    "MIBP": "machine_chest_press",
    "DSP": "overhead_press",
    "MSP": "machine_hammer_shoulder_press",
    "DLR": "lateral_raise",
    "SACLR": "lateral_raise",
    "MTE": "machine_tricep_press",
    "SAOCTE": "overhead_tricep_extension",
    "SAODTE": "overhead_tricep_extension",
    "CGOCTE": "overhead_tricep_extension",
    "DWC": "dumbbell_forearm_curl",
}

_IMU_COLS: Tuple[str, ...] = (
    "wristMotion_accelerationX",
    "wristMotion_accelerationY",
    "wristMotion_accelerationZ",
    "wristMotion_rotationRateX",
    "wristMotion_rotationRateY",
    "wristMotion_rotationRateZ",
    "wristMotion_gravityX",
    "wristMotion_gravityY",
    "wristMotion_gravityZ",
)

_QUAT_COLS: Tuple[str, ...] = (
    "wristMotion_quaternionW",
    "wristMotion_quaternionX",
    "wristMotion_quaternionY",
    "wristMotion_quaternionZ",
)

_REPS_FROM_NAME_RE = re.compile(r"_S\d+_R?(\d+)(?:[-_.]|$)")


def _date_sort_key(ddmmyy: str) -> Tuple[int, int, int]:
    """Chronological sort key for `ddmmyy` workout-date prefixes (e.g. `231124` -> `(24, 11, 23)`)."""
    if len(ddmmyy) == 6 and ddmmyy.isdigit():
        return (int(ddmmyy[4:6]), int(ddmmyy[2:4]), int(ddmmyy[0:2]))
    return (0, 0, 0)


def make_applewatch_date_splits(
    dates: Sequence[str],
    train_frac: float = 0.65,
) -> Tuple[set[str], set[str]]:
    """
    Chronological workout-date-disjoint split: earliest ~`train_frac` dates -> train,
    remaining unseen future dates -> test. Guarantees `train_dates.isdisjoint(test_dates)`.
    """
    uniq = sorted({str(d) for d in dates if str(d)}, key=_date_sort_key)
    if len(uniq) < 2:
        return set(uniq), set()
    n_train = max(1, min(len(uniq) - 1, int(round(len(uniq) * train_frac))))
    train_dates = set(uniq[:n_train])
    test_dates = set(uniq[n_train:])
    assert train_dates.isdisjoint(test_dates)
    return train_dates, test_dates


def _safe_float(val: Any, default: float = 0.0) -> float:
    try:
        v = float(val)
        return v if np.isfinite(v) else default
    except (TypeError, ValueError):
        return default


def _parse_reps(csv_reps: Any, filename: str) -> Tuple[int, bool]:
    """Reads rep count from CSV column first; falls back to filename `_S<n>_R?<reps>-` when blank."""
    s = str(csv_reps).strip() if csv_reps is not None else ""
    if s:
        val = _safe_float(s, default=-1.0)
        if val > 0:
            return int(round(val)), True
    m = _REPS_FROM_NAME_RE.search(filename)
    if m:
        return int(m.group(1)), False
    return 0, False


def parse_applewatch_csv(
    csv_path: Path,
    trim_samples_100hz: int = TRIM_SAMPLES_100HZ,
) -> Optional[Dict[str, Any]]:
    """
    Parses a single 100 Hz Apple Watch SE CSV into a canonical 50 Hz 9-ch record dict.
    Returns None if the file has unmapped activity or too few valid IMU samples.
    """
    parts = csv_path.name.split("_")
    workout_date = parts[0] if len(parts) >= 2 else "unknown"
    code_from_name = parts[1] if len(parts) >= 2 else ""

    imu_rows: List[List[float]] = []
    quat_rows: List[List[float]] = []
    meta_row: Optional[Dict[str, str]] = None

    with csv_path.open("r", encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            raw_ax = row.get(_IMU_COLS[0], "")
            if raw_ax is None or raw_ax == "":
                continue
            try:
                vals = [float(row[c]) for c in _IMU_COLS]
            except (KeyError, TypeError, ValueError):
                continue
            if not all(np.isfinite(vals)):
                continue
            imu_rows.append(vals)
            q_vals = [_safe_float(row.get(c, 0.0), 0.0) for c in _QUAT_COLS]
            quat_rows.append(q_vals)
            if meta_row is None:
                meta_row = row

    if meta_row is None or len(imu_rows) < (2 * trim_samples_100hz + 100):
        return None

    raw_activity = (meta_row.get("activity") or code_from_name).strip()
    if raw_activity not in APPLEWATCH_CODE_TO_CLASS:
        return None
    exercise_id = APPLEWATCH_CODE_TO_CLASS[raw_activity]

    imu = np.asarray(imu_rows, dtype=np.float64)  # (N, 9): [acc(3), gyro(3), grav(3)]
    quat = np.asarray(quat_rows, dtype=np.float64)  # (N, 4): [w, x, y, z]

    # Auto-detect and fix SI-unit (m/s^2) exports where ||gravity|| ~ 9.80665 instead of 1.0 g
    med_grav_norm = float(np.median(np.linalg.norm(imu[:, 6:9], axis=1)))
    unit_scaled_from_ms2 = med_grav_norm > 5.0
    if unit_scaled_from_ms2:
        imu[:, 0:3] /= G0
        imu[:, 6:9] /= G0

    # Trim first 1.5 s and last 1.5 s (150 samples each end at 100 Hz)
    if trim_samples_100hz > 0:
        imu = imu[trim_samples_100hz:-trim_samples_100hz]
        quat = quat[trim_samples_100hz:-trim_samples_100hz]

    # Decimate 100 Hz -> 50 Hz via anti-aliased polyphase resampling
    st9_50 = resample_poly(imu.T, up=1, down=2, axis=-1).astype(np.float32)
    q4_50 = resample_poly(quat.T, up=1, down=2, axis=-1).astype(np.float32)

    # Renormalize gravity to exact unit norm ||g|| == 1.0
    gn = np.linalg.norm(st9_50[6:9], axis=0, keepdims=True)
    st9_50[6:9] = st9_50[6:9] / np.maximum(gn, 1e-6)
    qn = np.linalg.norm(q4_50, axis=0, keepdims=True)
    q4_50 = np.where(qn > 1e-4, q4_50 / np.maximum(qn, 1e-6), np.array([[1.0], [0.0], [0.0], [0.0]], dtype=np.float32))

    if not np.all(np.isfinite(st9_50)):
        return None

    reps, reps_from_csv = _parse_reps(meta_row.get("reps"), csv_path.name)
    weight = _safe_float(meta_row.get("weight"), 0.0)
    set_num = int(round(_safe_float(meta_row.get("set"), 0.0)))

    return {
        "filename": csv_path.name,
        "workout_date": workout_date,
        "subject": f"aw_{workout_date}",
        "raw_activity": raw_activity,
        "exercise_id": exercise_id,
        "reps": int(reps),
        "reps_from_csv": bool(reps_from_csv),
        "weight": float(weight),
        "set_num": int(set_num),
        "unit_scaled_from_ms2": bool(unit_scaled_from_ms2),
        "stream": st9_50,
        "quat": q4_50,
    }


def extract_train_noise_bank(
    records: Sequence[Dict[str, Any]],
    chunk_len: int = 256,
    max_chunks: int = 240,
    hp_cutoff_hz: float = 6.0,
) -> Tuple[np.ndarray, List[str]]:
    """
    Extracts real Apple Watch SE high-frequency MEMS residual noise chunks (`> 6 Hz`)
    STRICTLY from `split == "train"` recordings (ZERO test-date leakage!).
    """
    b, a = butter(2, hp_cutoff_hz / (0.5 * FS_OUT), btype="high")
    candidates: List[Tuple[float, np.ndarray, str]] = []

    for r in records:
        if r.get("split") != "train":
            continue
        st6 = r["stream"][0:6].astype(np.float64)
        T = st6.shape[1]
        if T < chunk_len + 32:
            continue
        hp = filtfilt(b, a, st6, axis=-1).astype(np.float32)
        # Drop 16 edge frames on each side to eliminate filter startup transients
        hp = hp[:, 16:-16]
        n_hp = hp.shape[1]
        for s in range(0, n_hp - chunk_len + 1, chunk_len):
            seg = hp[:, s:s + chunk_len]
            if not np.all(np.isfinite(seg)):
                continue
            acc_rms = float(np.sqrt(np.mean(seg[0:3] ** 2)))
            gyr_rms = float(np.sqrt(np.mean(seg[3:6] ** 2)))
            # Keep authentic MEMS micro-jitter / mild load tremor band (exclude violent drop spikes)
            if 0.002 <= acc_rms <= 0.060 and 0.005 <= gyr_rms <= 0.250:
                candidates.append((acc_rms, seg, str(r["workout_date"])))

    if not candidates:
        return np.zeros((0, 6, chunk_len), dtype=np.float32), []

    # Evenly sample across the RMS spectrum up to `max_chunks`
    candidates.sort(key=lambda item: item[0])
    if len(candidates) > max_chunks:
        pick_idx = np.linspace(0, len(candidates) - 1, max_chunks, dtype=int)
        chosen = [candidates[int(i)] for i in pick_idx]
    else:
        chosen = candidates

    bank = np.stack([c[1] for c in chosen], axis=0).astype(np.float32)
    used_dates = sorted({c[2] for c in chosen}, key=_date_sort_key)
    return bank, used_dates


def build_applewatch_gym_dataset(
    raw_dir: Path = RAW_APPLEWATCH_DIR,
    out_npz: Path = DEFAULT_OUT_NPZ,
    train_frac: float = 0.65,
) -> Dict[str, Any]:
    """Parses all Apple Watch SE CSVs, assigns workout-date-disjoint splits, and saves `.npz`."""
    csv_files = sorted(raw_dir.glob("*.csv"))
    records: List[Dict[str, Any]] = []
    skipped: List[str] = []

    for p in csv_files:
        rec = parse_applewatch_csv(p)
        if rec is None:
            skipped.append(p.name)
        else:
            records.append(rec)

    train_dates, test_dates = make_applewatch_date_splits(
        [r["workout_date"] for r in records], train_frac=train_frac
    )
    for r in records:
        r["split"] = "train" if r["workout_date"] in train_dates else "test"

    # Strictly verify zero date overlap
    tr_seen = {r["workout_date"] for r in records if r["split"] == "train"}
    te_seen = {r["workout_date"] for r in records if r["split"] == "test"}
    assert tr_seen.isdisjoint(te_seen), f"Date leakage detected: {tr_seen & te_seen}"

    noise_bank, noise_dates = extract_train_noise_bank(records)
    assert set(noise_dates).issubset(tr_seen) and set(noise_dates).isdisjoint(te_seen)

    n = len(records)
    streams = np.empty(n, dtype=object)
    quats = np.empty(n, dtype=object)
    for i, r in enumerate(records):
        streams[i] = r["stream"]
        quats[i] = r["quat"]

    out_npz.parent.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(
        out_npz,
        streams=streams,
        quats=quats,
        datasets=np.array(["applewatch_se"] * n),
        subjects=np.array([r["subject"] for r in records]),
        workout_dates=np.array([r["workout_date"] for r in records]),
        splits=np.array([r["split"] for r in records]),
        exercise_ids=np.array([r["exercise_id"] for r in records]),
        raw_activities=np.array([r["raw_activity"] for r in records]),
        reps=np.array([r["reps"] for r in records], dtype=np.int32),
        reps_from_csv=np.array([r["reps_from_csv"] for r in records], dtype=bool),
        weights=np.array([r["weight"] for r in records], dtype=np.float32),
        set_nums=np.array([r["set_num"] for r in records], dtype=np.int32),
        filenames=np.array([r["filename"] for r in records]),
        has_gravity=np.ones(n, dtype=bool),
        unit_scaled_from_ms2=np.array([r["unit_scaled_from_ms2"] for r in records], dtype=bool),
        noise_residuals=noise_bank,
        noise_dates=np.array(noise_dates),
    )

    tr_cls = Counter(r["exercise_id"] for r in records if r["split"] == "train")
    te_cls = Counter(r["exercise_id"] for r in records if r["split"] == "test")
    by_date: Dict[str, int] = defaultdict(int)
    for r in records:
        by_date[r["workout_date"]] += 1

    max_gn_err = max(
        float(np.max(np.abs(np.linalg.norm(r["stream"][6:9], axis=0) - 1.0))) for r in records
    ) if records else 0.0

    summary = {
        "raw_csv_count": len(csv_files),
        "parsed_sets": n,
        "skipped_files": skipped,
        "unit_scaled_from_ms2_count": int(sum(1 for r in records if r["unit_scaled_from_ms2"])),
        "explicit_csv_reps_count": int(sum(1 for r in records if r["reps_from_csv"])),
        "train_dates": sorted(tr_seen, key=_date_sort_key),
        "test_dates": sorted(te_seen, key=_date_sort_key),
        "date_overlap_count": len(tr_seen & te_seen),
        "train_sets": int(sum(1 for r in records if r["split"] == "train")),
        "test_sets": int(sum(1 for r in records if r["split"] == "test")),
        "train_classes": dict(sorted(tr_cls.items())),
        "test_classes": dict(sorted(te_cls.items())),
        "max_gravity_norm_error": round(max_gn_err, 6),
        "noise_bank_chunks": int(len(noise_bank)),
        "noise_bank_dates": noise_dates,
        "out_npz": str(out_npz),
    }
    return summary


def load_applewatch_gym_records(
    npz_path: Path = DEFAULT_OUT_NPZ,
    split_filter: Optional[str] = None,
) -> Tuple[List[Dict[str, Any]], np.ndarray, List[str]]:
    """Loads cached Apple Watch SE `.npz` records, plus train-only MEMS noise bank & dates."""
    z = np.load(npz_path, allow_pickle=True)
    streams = z["streams"]
    n = len(streams)
    records: List[Dict[str, Any]] = []
    for i in range(n):
        sp = str(z["splits"][i])
        if split_filter is not None and sp != split_filter:
            continue
        records.append({
            "dataset": str(z["datasets"][i]),
            "subject": str(z["subjects"][i]),
            "workout_date": str(z["workout_dates"][i]),
            "split": sp,
            "exercise_id": str(z["exercise_ids"][i]),
            "raw_activity": str(z["raw_activities"][i]),
            "reps": int(z["reps"][i]),
            "reps_from_csv": bool(z["reps_from_csv"][i]),
            "weight": float(z["weights"][i]),
            "set_num": int(z["set_nums"][i]),
            "filename": str(z["filenames"][i]),
            "has_gravity": bool(z["has_gravity"][i]),
            "stream": streams[i].astype(np.float32),
        })
    noise_bank = z["noise_residuals"].astype(np.float32) if "noise_residuals" in z else np.zeros((0, 6, 256), dtype=np.float32)
    noise_dates = [str(d) for d in z["noise_dates"]] if "noise_dates" in z else []
    return records, noise_bank, noise_dates


def main() -> None:
    parser = argparse.ArgumentParser(description="Parse Apple Watch SE Whales1and2 gym CSVs into V5 .npz cache")
    parser.add_argument("--raw-dir", type=Path, default=RAW_APPLEWATCH_DIR)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT_NPZ)
    parser.add_argument("--train-frac", type=float, default=0.65)
    args = parser.parse_args()

    summary = build_applewatch_gym_dataset(args.raw_dir, args.out, train_frac=args.train_frac)
    print(json.dumps(summary, indent=2), flush=True)


if __name__ == "__main__":
    main()
