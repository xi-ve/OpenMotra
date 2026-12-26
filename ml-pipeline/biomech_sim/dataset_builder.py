"""
Shared Multi-Subject Dual Apple Watch Synthetic Dataset Builder.

Used by both `biomech_sim/generate_and_audit.py` and `train_v3_hybrid.py`:
  - Parallel humanized subject simulation across CPU cores with worker-cached catalog specs
  - Strict unilateral arm routing: when `sim.active_arms` is "left" or "right", emits ONLY
    the moving arm (never labels an idle stabilizing arm with full reps/peaks!)
  - Per-arm target alignment for alternating exercises (`targets5` for left, `targets5_right` for right)
  - Shared active-span cropping and compressed `.npz` serialization
"""

from __future__ import annotations

import os
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from typing import Any, Dict, List, Mapping, Optional, Tuple

import numpy as np

from .catalog_compiler import load_full_catalog_specs
from .kinematics import HumanizationConfig, SimulationResult, simulate_exercise
from .rig import ExerciseSpec

_WORKER_SPECS: Optional[Mapping[str, ExerciseSpec]] = None


def _init_worker() -> None:
    global _WORKER_SPECS
    _WORKER_SPECS = load_full_catalog_specs()


def extract_active_crop(stream9: np.ndarray, active_mask: np.ndarray, min_frames: int = 80) -> np.ndarray:
    """Crops outer rest borders from a 9-ch stream while preserving active lifting frames."""
    st = stream9.astype(np.float32)
    idx = np.where(active_mask > 0.5)[0]
    if len(idx) >= min_frames:
        return st[:, idx[0]:idx[-1] + 1]
    return st


def sample_human_profile(rng: np.random.Generator, wide_randomization: bool = True) -> Dict[str, Any]:
    """Samples coherent per-subject anatomical & Watch-wear traits."""
    if wide_randomization:
        return {
            "arm_scale": float(rng.uniform(0.86, 1.16)),
            "tempo_bias": float(rng.uniform(0.78, 1.28)),
            "conc_bias": float(rng.uniform(0.30, 0.52)),
            "mount_std": float(rng.uniform(2.5, 16.0)),
            "asym": float(rng.uniform(0.12, 0.72)),
            "tremor": float(rng.uniform(0.15, 0.78)),
            "wobble": float(rng.uniform(0.12, 0.65)),
            "noise": float(rng.uniform(0.20, 0.85)),
            "l_crown_left": bool(rng.random() < 0.15),
            "r_crown_left": bool(rng.random() < 0.85),
        }
    return {
        "arm_scale": float(rng.uniform(0.88, 1.15)),
        "tempo_bias": float(rng.uniform(0.82, 1.24)),
        "conc_bias": float(rng.uniform(0.32, 0.50)),
        "mount_std": float(rng.uniform(2.0, 14.0)),
        "asym": float(rng.uniform(0.10, 0.65)),
        "tremor": float(rng.uniform(0.12, 0.70)),
        "wobble": float(rng.uniform(0.10, 0.60)),
        "noise": float(rng.uniform(0.15, 0.70)),
        "l_crown_left": bool(rng.random() < 0.15),
        "r_crown_left": bool(rng.random() < 0.85),
    }


def build_exercise_config(
    spec: ExerciseSpec,
    profile: Dict[str, Any],
    rng: np.random.Generator,
    seed: int,
) -> HumanizationConfig:
    """Builds a randomized `HumanizationConfig` for one set of `spec`."""
    is_neg = spec.category == "non_exercise"
    reps = 0 if is_neg else int(rng.integers(6, 16))
    unilateral_side = None
    if spec.active_arms in ("left", "right"):
        unilateral_side = "left" if rng.random() < 0.5 else "right"

    return HumanizationConfig(
        exercise_id=spec.exercise_id,
        reps=reps,
        tempo_s=float(np.clip(spec.default_tempo_s * profile["tempo_bias"] * rng.uniform(0.82, 1.22), 1.0, 5.2)),
        concentric_ratio=float(np.clip(profile["conc_bias"] + rng.normal(0, 0.045), 0.25, 0.60)),
        pause_top_s=float(rng.uniform(0.04, 0.36)),
        pause_bottom_s=float(rng.uniform(0.04, 0.40)),
        tempo_jitter=float(rng.uniform(0.05, 0.22)),
        fatigue_slowdown=float(rng.uniform(0.06, 0.58)),
        fatigue_rom_decay=float(rng.uniform(0.02, 0.20)),
        load_tremor=profile["tremor"],
        strap_wobble=profile["wobble"],
        mount_offset_deg=profile["mount_std"],
        bilateral_asymmetry=profile["asym"],
        stack_clank=float(rng.uniform(0.15, 0.85)) if spec.has_weight_stack else 0.0,
        sensor_noise=profile["noise"],
        lead_rest_s=float(rng.uniform(0.7, 2.2)),
        trail_rest_s=float(rng.uniform(0.7, 2.4)),
        left_crown_left=profile["l_crown_left"],
        right_crown_left=profile["r_crown_left"],
        arm_length_scale=profile["arm_scale"],
        unilateral_side=unilateral_side,
        seed=seed,
    )


def emit_watch_records(sim: SimulationResult) -> List[Tuple[str, np.ndarray, np.ndarray, np.ndarray]]:
    """
    Returns emitted Watch records `(side, canonical9_fp16, targets5_fp16, active_mask_fp16)`
    strictly respecting `sim.active_arms`:
      - "left":        ONLY Left Watch (never labels idle right arm!)
      - "right":       ONLY Right Watch (never labels idle left arm!)
      - "alternating": Left Watch with `targets5`, Right Watch with `targets5_right`
      - "both":        Both Left and Right Watches with `targets5`
    """
    t5_l = sim.targets5.astype(np.float16)
    am_l = sim.active_mask.astype(np.float16)

    if sim.category != "non_exercise" and sim.active_arms == "left":
        return [("left", sim.left_watch.canonical9.astype(np.float16), t5_l, am_l)]
    if sim.category != "non_exercise" and sim.active_arms == "right":
        return [("right", sim.right_watch.canonical9.astype(np.float16), t5_l, am_l)]

    t5_r = (sim.targets5_right if sim.targets5_right is not None else sim.targets5).astype(np.float16)
    am_r = (t5_r[4] if sim.active_arms == "alternating" else sim.active_mask).astype(np.float16)
    return [
        ("left", sim.left_watch.canonical9.astype(np.float16), t5_l, am_l),
        ("right", sim.right_watch.canonical9.astype(np.float16), t5_r, am_r),
    ]


def _generate_subject_chunk(
    args: Tuple[int, List[str], Dict[str, str], int, int, str, bool]
) -> List[Dict[str, Any]]:
    subj_idx, activity_ids, class_map, sets_per_ex, base_seed, subj_prefix, wide_rand = args
    specs = _WORKER_SPECS or load_full_catalog_specs()
    rng = np.random.default_rng(base_seed + subj_idx * 1009)
    subj_id = f"{subj_prefix}_s{subj_idx:03d}"
    profile = sample_human_profile(rng, wide_randomization=wide_rand)

    records: List[Dict[str, Any]] = []
    for a_idx, eid in enumerate(activity_ids):
        spec = specs[eid]
        is_neg = spec.category == "non_exercise"
        for run_idx in range(sets_per_ex):
            cfg = build_exercise_config(
                spec, profile, rng, seed=int(base_seed + subj_idx * 20000 + a_idx * 131 + run_idx)
            )
            sim = simulate_exercise(cfg, spec=spec)

            grav_cos = None
            gyro_corr = None
            if sim.active_arms == "both" and not is_neg:
                gL, gR = sim.left_watch.canonical9[6:9], sim.right_watch.canonical9[6:9]
                grav_cos = float(np.mean(np.sum(gL * gR, axis=0)))
                wL, wR = sim.left_watch.canonical9[3:6].ravel(), sim.right_watch.canonical9[3:6].ravel()
                if np.std(wL) > 1e-4 and np.std(wR) > 1e-4:
                    gyro_corr = float(np.corrcoef(wL, wR)[0, 1])

            v3_cls = "non_exercise" if is_neg else class_map.get(eid, "")
            for side, st16, t5_16, am16 in emit_watch_records(sim):
                records.append({
                    "subject": subj_id,
                    "sim_id": eid,
                    "v3_class": v3_cls,
                    "real_match": spec.real_dataset_match or "",
                    "side": side,
                    "is_neg": is_neg,
                    "reps": int(round(float(np.sum(t5_16[3].astype(np.float32))))) if not is_neg else 0,
                    "stream": st16,
                    "targets5": t5_16,
                    "active_mask": am16,
                    "grav_cos_lr": grav_cos,
                    "gyro_corr_lr": gyro_corr,
                })
    return records


def generate_parallel_sim_npz(
    n_subjects: int,
    activity_ids: List[str],
    out_npz: Path,
    class_map: Optional[Dict[str, str]] = None,
    sets_per_ex: int = 1,
    seed: int = 2027,
    subj_prefix: str = "simv3",
    wide_randomization: bool = True,
) -> Dict[str, Any]:
    """Generates a parallel humanized dual-Watch synthetic dataset and saves compressed `.npz`."""
    t0 = time.time()
    cmap = class_map or {}
    workers = min(os.cpu_count() or 4, 8)
    print(
        f"[Sim Builder] Generating {n_subjects} humanized subjects x {len(activity_ids)} activities "
        f"x {sets_per_ex} sets ({workers} workers)...",
        flush=True,
    )
    tasks = [
        (i, activity_ids, cmap, sets_per_ex, seed, subj_prefix, wide_randomization)
        for i in range(n_subjects)
    ]
    all_records: List[Dict[str, Any]] = []
    with ProcessPoolExecutor(max_workers=workers, initializer=_init_worker) as ex:
        for chunk in ex.map(_generate_subject_chunk, tasks):
            all_records.extend(chunk)

    n_tot = len(all_records)
    streams = np.empty(n_tot, dtype=object)
    targets = np.empty(n_tot, dtype=object)
    masks = np.empty(n_tot, dtype=object)
    subjects, sim_ids, v3_classes, real_matches, sides, is_negs, reps = [], [], [], [], [], [], []
    grav_cos_list, gyro_corr_list, grav_norm_devs = [], [], []
    total_frames, total_reps, nan_count = 0, 0, 0

    for k, r in enumerate(all_records):
        st = r["stream"].astype(np.float32)
        if not np.all(np.isfinite(st)):
            nan_count += 1
        gn = np.linalg.norm(st[6:9], axis=0)
        grav_norm_devs.append(float(np.max(np.abs(gn - 1.0))))
        if r["grav_cos_lr"] is not None:
            grav_cos_list.append(r["grav_cos_lr"])
        if r["gyro_corr_lr"] is not None:
            gyro_corr_list.append(r["gyro_corr_lr"])

        streams[k] = r["stream"]
        targets[k] = r["targets5"]
        masks[k] = r["active_mask"]
        subjects.append(r["subject"])
        sim_ids.append(r["sim_id"])
        v3_classes.append(r["v3_class"])
        real_matches.append(r["real_match"])
        sides.append(r["side"])
        is_negs.append(r["is_neg"])
        reps.append(r["reps"])
        total_frames += st.shape[1]
        total_reps += r["reps"]

    out_npz.parent.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(
        out_npz,
        streams=streams,
        targets5=targets,
        active_masks=masks,
        subjects=np.array(subjects),
        exercise_ids=np.array(sim_ids),
        sim_ids=np.array(sim_ids),
        v3_classes=np.array(v3_classes),
        real_matches=np.array(real_matches),
        sides=np.array(sides),
        is_negs=np.array(is_negs, dtype=bool),
        reps=np.array(reps, dtype=np.int32),
        activities=np.array(activity_ids),
    )

    elapsed = time.time() - t0
    size_mb = out_npz.stat().st_size / (1024 * 1024)
    hours = total_frames / (50.0 * 3600.0)
    summary = {
        "n_subjects": n_subjects,
        "n_activities": len(activity_ids),
        "n_watch_streams": n_tot,
        "total_reps": int(total_reps),
        "total_watch_hours": round(hours, 2),
        "file_size_mb": round(size_mb, 2),
        "seconds": round(elapsed, 1),
        "nan_or_inf_streams": int(nan_count),
        "max_gravity_norm_error": round(float(max(grav_norm_devs)) if grav_norm_devs else 0.0, 5),
        "mean_lr_canonical_gravity_cosine": round(float(np.mean(grav_cos_list)) if grav_cos_list else 0.0, 4),
        "mean_lr_canonical_gyro_corr": round(float(np.mean(gyro_corr_list)) if gyro_corr_list else 0.0, 4),
    }
    print(
        f"[Sim Builder] Done in {elapsed:.1f}s -> {out_npz} ({size_mb:.1f} MB, {n_tot:,} streams, "
        f"{total_reps:,} reps, {hours:.1f} Watch-hours)",
        flush=True,
    )
    return summary
