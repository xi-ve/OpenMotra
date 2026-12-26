#!/usr/bin/env python3
"""
6-Pillar Empirical A/B Benchmark Harness: Production Baseline (V4.0 Cls + V3.1 Rep) vs V5.0.

Evaluates any `(classifier, rep_counter, classes, temperature)` checkpoint identically across:
  (a) Unseen RecoFit + MM-Fit real humans (exact 778 cls / 587 rep subject-disjoint test split)
  (b) Unseen Real Apple Watch SE Held-Out Dates (5 unseen future workout dates, 56 sets)
  (c) Unseen UCI RecGym (shared 3 lifts, 3 leg machines, cardio/Null ghost FP + L1 grav==0 safety)
  (d) Unseen UCI WISDM Smartwatch 18 ADLs (ghost FP conf >= 0.50 & combined watch gate ghost FP)
  (e) Unseen Continuous Multi-Set Timelines (12 timelines: set-detection F1, ghost FP, rep MAE)
  (f) +/-35 deg Strap-Twist Robustness Stress Test (unseen RecoFit+MM-Fit & Apple Watch SE) +
      Dead-Zero Silence RepCounter Hallucination Check (`dens_sum < 0.10`, `rep_pred == 0`)
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Dict, List, Sequence, Tuple

import numpy as np
import torch
import torch.nn as nn

ML_ROOT = Path(__file__).resolve().parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.continuous_timeline import ContinuousTimelineResult
from datasets.fetch_applewatch_gym import DEFAULT_OUT_NPZ as AW_DEFAULT_NPZ
from datasets.fetch_applewatch_gym import load_applewatch_gym_records
from features import CLS_WINDOW, REP_WINDOW, is_watch_ghost_rejected
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter
from models_v5_arch import OpenExerciseClassifierV5, OpenRepCounterV5
from train_real_models import (
    build_classifier_splits,
    build_rep_splits,
    make_3way_subject_splits,
    predict_set_reps_unet,
    select_device,
)
from v4_benchmark import (
    _f1_for_class,
    _infer_classifier_probs_batch,
    build_unseen_test_timelines,
    evaluate_full_ab_suite,
    load_v4_npz_records,
)

# Classes 0..16 were real RecoFit/MM-Fit classes in V2..V4; classes 17..33 were previously sim-only
PREVIOUSLY_SIM_ONLY_CLASSES = frozenset({
    "machine_tricep_press",
    "preacher_curl",
    "cable_v_handle_seated_row",
    "machine_chest_press",
    "cable_lat_pulldown_wide_hammer",
    "cable_lat_pulldown_v_grip",
    "dumbbell_forearm_curl",
    "dumbbell_reverse_forearm_curl",
    "machine_hammer_shoulder_press",
    "chest_supported_row",
    "tricep_pushdown",
    "face_pull",
    "cable_chest_fly",
    "hammer_curl",
    "incline_dumbbell_press",
    "conventional_deadlift",
    "pull_up",
})


def apply_forearm_strap_twist(stream9: np.ndarray, angle_deg: float) -> np.ndarray:
    """
    Rotates all 3 triads (acc, gyro, gravity) by `angle_deg` around the Watch forearm X-axis.
    Exact physical simulation of a Watch strap twisted around the wrist by `+/- angle_deg`.
    """
    rad = math.radians(float(angle_deg))
    c, s = math.cos(rad), math.sin(rad)
    rx = np.array([[1.0, 0.0, 0.0], [0.0, c, -s], [0.0, s, c]], dtype=np.float32)
    out = stream9.astype(np.float32).copy()
    out[0:3] = rx @ out[0:3]
    out[3:6] = rx @ out[3:6]
    out[6:9] = rx @ out[6:9]
    return out


def evaluate_applewatch_unseen(
    classifier: nn.Module,
    rep_counter: nn.Module,
    classes: List[str],
    temperature: float,
    aw_test_records: Sequence[Dict[str, Any]],
    device: torch.device,
) -> Dict[str, Any]:
    """Pillar (b): Unseen future-date real Apple Watch SE classification & rep counting."""
    if not aw_test_records:
        return {"sets": 0}

    streams = [r["stream"] for r in aw_test_records]
    probs = _infer_classifier_probs_batch(classifier, streams, device, temperature, n_windows=5)
    non_ex_idx = len(classes) - 1

    pred_idx = probs.argmax(axis=1)
    pred_names = [classes[int(i)] for i in pred_idx]
    true_names = [r["exercise_id"] for r in aw_test_records]
    top3_idx = np.argsort(probs, axis=1)[:, -3:]

    hits1 = [pred_names[i] == true_names[i] for i in range(len(aw_test_records))]
    hits3 = [
        true_names[i] in {classes[int(k)] for k in top3_idx[i]}
        for i in range(len(aw_test_records))
    ]
    raw_ghost_rej = [pred_names[i] == "non_exercise" for i in range(len(aw_test_records))]

    sim_only_mask = [t in PREVIOUSLY_SIM_ONLY_CLASSES for t in true_names]
    real_shared_mask = [not m for m in sim_only_mask]

    rep_errs: List[int] = []
    rep_signed: List[int] = []
    watch_gate_rej: List[bool] = []
    rep_counter.eval()
    for i, r in enumerate(aw_test_records):
        pred_reps, dens_sum, _ = predict_set_reps_unet(rep_counter, r["stream"][0:6], device)
        gt_reps = int(r["reps"])
        if gt_reps > 0:
            rep_errs.append(abs(pred_reps - gt_reps))
            rep_signed.append(pred_reps - gt_reps)
        non_ex_p = float(probs[i, non_ex_idx])
        watch_gate_rej.append(is_watch_ghost_rejected(non_ex_p, pred_reps, dens_sum))

    present = sorted(set(true_names))
    per_class: Dict[str, Dict[str, Any]] = {}
    for c in present:
        f1, sup = _f1_for_class(true_names, pred_names, c)
        rec = sum(1 for yt, yp in zip(true_names, pred_names) if yt == c and yp == c) / max(1, sup)
        wrong_top = Counter(
            yp for yt, yp in zip(true_names, pred_names) if yt == c and yp != c
        ).most_common(2)
        per_class[c] = {
            "f1": f1,
            "recall": round(float(rec), 4),
            "support": sup,
            "top_confusions": wrong_top,
        }

    return {
        "sets": len(aw_test_records),
        "test_dates": sorted({str(r["workout_date"]) for r in aw_test_records}),
        "top1": round(float(np.mean(hits1)), 4),
        "top3": round(float(np.mean(hits3)), 4),
        "macro_f1": round(float(np.mean([per_class[c]["f1"] for c in present])), 4),
        "previously_sim_only_top1": round(
            float(np.mean([h for h, m in zip(hits1, sim_only_mask) if m])), 4
        ) if any(sim_only_mask) else None,
        "real_shared_top1": round(
            float(np.mean([h for h, m in zip(hits1, real_shared_mask) if m])), 4
        ) if any(real_shared_mask) else None,
        "false_ghost_rejection_rate": round(float(np.mean(raw_ghost_rej)), 4),
        "watch_gate_false_rejection_rate": round(float(np.mean(watch_gate_rej)), 4),
        "rep_sets": len(rep_errs),
        "rep_mae": round(float(np.mean(rep_errs)), 3) if rep_errs else None,
        "rep_oboa_within_1": round(float(np.mean([e <= 1 for e in rep_errs])), 4) if rep_errs else None,
        "rep_median_abs_err": round(float(np.median(rep_errs)), 2) if rep_errs else None,
        "rep_mean_bias": round(float(np.mean(rep_signed)), 3) if rep_signed else None,
        "per_class": per_class,
    }


def evaluate_l1_grav0_safety(
    classifier: nn.Module,
    classes: List[str],
    temperature: float,
    device: torch.device,
) -> Dict[str, Any]:
    """Pillar (c-L1): Dead-zero & quiet `grav == 0` RecGym-Null shortcut safety verification."""
    rng = np.random.default_rng(2026)
    dead_zero = np.zeros((9, CLS_WINDOW), dtype=np.float32)
    quiet_wins: List[np.ndarray] = []
    for k in range(50):
        acc_s = float(rng.uniform(0.002, 0.025))
        gyr_s = float(rng.uniform(0.005, 0.050))
        st9 = np.zeros((9, CLS_WINDOW), dtype=np.float32)
        st9[0:3] = rng.normal(0.0, acc_s, size=(3, CLS_WINDOW)).astype(np.float32)
        st9[3:6] = rng.normal(0.0, gyr_s, size=(3, CLS_WINDOW)).astype(np.float32)
        # grav strictly == 0.0 (tests L1 hip_adductor_machine shortcut directly!)
        quiet_wins.append(st9)

    probs = _infer_classifier_probs_batch(
        classifier, [dead_zero] + quiet_wins, device, temperature, n_windows=1
    )
    non_ex_idx = len(classes) - 1
    dz_probs = probs[0]
    q_probs = probs[1:]
    q_preds = q_probs.argmax(axis=1)

    return {
        "dead_zero_non_ex_prob": round(float(dz_probs[non_ex_idx]), 4),
        "dead_zero_pred_class": classes[int(dz_probs.argmax())],
        "quiet_grav0_windows": len(quiet_wins),
        "quiet_grav0_mean_non_ex_prob": round(float(np.mean(q_probs[:, non_ex_idx])), 4),
        "quiet_grav0_rejection_acc": round(float(np.mean(q_preds == non_ex_idx)), 4),
        "quiet_grav0_top_preds": Counter(classes[int(i)] for i in q_preds).most_common(3),
    }


def evaluate_strap_twist_stress(
    classifier: nn.Module,
    classes: List[str],
    temperature: float,
    real_cls_test: Sequence[Dict[str, Any]],
    aw_test_records: Sequence[Dict[str, Any]],
    device: torch.device,
    twist_deg: float = 35.0,
) -> Dict[str, Any]:
    """
    Pillar (f-1): +/-35 deg Forearm Strap-Twist Stress Test on unseen real active sets
    (RecoFit + MM-Fit active sets AND unseen Apple Watch SE future-date sets).
    """
    rng = np.random.default_rng(5050)

    def _eval_pair(items: Sequence[Tuple[np.ndarray, str]]) -> Tuple[float, float, float]:
        if not items:
            return 0.0, 0.0, 0.0
        clean_streams = [st for st, _ in items]
        twisted_streams = [
            apply_forearm_strap_twist(st, float(rng.choice([-1.0, 1.0]) * twist_deg))
            for st, _ in items
        ]
        trues = [ex for _, ex in items]
        p_clean = _infer_classifier_probs_batch(classifier, clean_streams, device, temperature, n_windows=5)
        p_twist = _infer_classifier_probs_batch(classifier, twisted_streams, device, temperature, n_windows=5)
        c_top1 = float(np.mean([classes[int(p_clean[i].argmax())] == trues[i] for i in range(len(trues))]))
        t_top1 = float(np.mean([classes[int(p_twist[i].argmax())] == trues[i] for i in range(len(trues))]))
        return round(c_top1, 4), round(t_top1, 4), round(c_top1 - t_top1, 4)

    real_active = [
        (x["stream"], x["exercise"])
        for x in real_cls_test
        if x["exercise"] != "non_exercise"
    ]
    aw_active = [(r["stream"], r["exercise_id"]) for r in aw_test_records]

    rf_c, rf_t, rf_d = _eval_pair(real_active)
    aw_c, aw_t, aw_d = _eval_pair(aw_active)
    all_items = real_active + aw_active
    all_c, all_t, all_d = _eval_pair(all_items)

    return {
        "twist_deg": float(twist_deg),
        "recofit_mmfit_active_sets": len(real_active),
        "recofit_mmfit_clean_top1": rf_c,
        "recofit_mmfit_twist35_top1": rf_t,
        "recofit_mmfit_drop": rf_d,
        "applewatch_sets": len(aw_active),
        "applewatch_clean_top1": aw_c,
        "applewatch_twist35_top1": aw_t,
        "applewatch_drop": aw_d,
        "combined_clean_top1": all_c,
        "combined_twist35_top1": all_t,
        "combined_drop": all_d,
    }


def evaluate_dead_zero_silence_rep(
    rep_counter: nn.Module,
    device: torch.device,
) -> Dict[str, Any]:
    """Pillar (f-2): Exact dead-zero & micro-noise silence RepCounter hallucination check."""
    rep_counter.eval()
    z6 = np.zeros((6, REP_WINDOW), dtype=np.float32)
    dz_pred, dz_dens, dz_pk = predict_set_reps_unet(rep_counter, z6, device)

    rng = np.random.default_rng(7070)
    micro_dens: List[float] = []
    micro_fps = 0
    for _ in range(50):
        s6 = np.vstack([
            rng.normal(0.0, float(rng.uniform(0.001, 0.012)), size=(3, REP_WINDOW)),
            rng.normal(0.0, float(rng.uniform(0.002, 0.025)), size=(3, REP_WINDOW)),
        ]).astype(np.float32)
        pr, ds, _ = predict_set_reps_unet(rep_counter, s6, device)
        micro_dens.append(ds)
        if pr > 0:
            micro_fps += 1

    return {
        "dead_zero_rep_pred": int(dz_pred),
        "dead_zero_dens_sum": round(float(dz_dens), 5),
        "dead_zero_peak_count": int(dz_pk),
        "passes_dead_zero_gate": bool(dz_dens < 0.10 and dz_pred == 0),
        "micro_noise_windows": len(micro_dens),
        "micro_noise_mean_dens_sum": round(float(np.mean(micro_dens)), 5),
        "micro_noise_fp_rate": round(micro_fps / max(1, len(micro_dens)), 4),
    }


def evaluate_full_v5_6pillar_suite(
    model_name: str,
    classifier: nn.Module,
    rep_counter: nn.Module,
    classes: List[str],
    temperature: float,
    real_cls_test: List[dict],
    real_rep_test: List[dict],
    real_rest_test: List[np.ndarray],
    aw_test_records: List[Dict[str, Any]],
    recgym_test: List[Dict[str, Any]],
    wisdm_test: List[Dict[str, Any]],
    test_timelines: Sequence[ContinuousTimelineResult],
    device: torch.device,
) -> Dict[str, Any]:
    """Runs all 6 empirical benchmark pillars identically for baseline or candidate models."""
    classifier = classifier.to(device).eval()
    rep_counter = rep_counter.to(device).eval()

    base = evaluate_full_ab_suite(
        model_name=model_name,
        classifier=classifier,
        rep_counter=rep_counter,
        classes=classes,
        temperature=temperature,
        real_cls_test=real_cls_test,
        real_rep_test=real_rep_test,
        real_rest_test=real_rest_test,
        recgym_test=recgym_test,
        wisdm_test=wisdm_test,
        test_timelines=test_timelines,
        device=device,
    )
    base["applewatch_se_unseen"] = evaluate_applewatch_unseen(
        classifier, rep_counter, classes, temperature, aw_test_records, device
    )
    base["recgym_unseen"]["l1_grav0_safety"] = evaluate_l1_grav0_safety(
        classifier, classes, temperature, device
    )
    base["stress_tests"] = {
        "strap_twist_35deg": evaluate_strap_twist_stress(
            classifier, classes, temperature, real_cls_test, aw_test_records, device, twist_deg=35.0
        ),
        "dead_zero_silence_rep": evaluate_dead_zero_silence_rep(rep_counter, device),
    }
    return base


def load_production_baseline(
    v4_cls_path: Path = ML_ROOT / "models_v4" / "classifier_v4.pt",
    v31_rep_path: Path = ML_ROOT / "artifacts" / "repcounter_v3.pt",
) -> Tuple[OpenExerciseClassifier, OpenRepCounter, List[str], float]:
    """Loads current production baseline: V4.0 38-class Classifier + V3.1 RepCounter."""
    cblob = torch.load(v4_cls_path, map_location="cpu", weights_only=True)
    rblob = torch.load(v31_rep_path, map_location="cpu", weights_only=True)
    classes = list(cblob["classes"])
    temp = float(cblob.get("temperature", 1.0))

    cls_m = OpenExerciseClassifier(
        num_classes=len(classes), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0
    )
    cls_m.load_state_dict(cblob["state_dict"])
    cls_m.eval()

    rep_m = OpenRepCounter(in_channels=8)
    rep_m.load_state_dict(rblob["state_dict"])
    rep_m.eval()
    return cls_m, rep_m, classes, temp


def load_v5_candidate(
    v5_dir: Path = ML_ROOT / "models_v5",
) -> Tuple[OpenExerciseClassifierV5, OpenRepCounterV5, List[str], float]:
    """Loads staged V5.0 Classifier + V5.0 RepCounter checkpoints."""
    cblob = torch.load(v5_dir / "classifier_v5.pt", map_location="cpu", weights_only=True)
    rblob = torch.load(v5_dir / "repcounter_v5.pt", map_location="cpu", weights_only=True)
    classes = list(cblob["classes"])
    temp = float(cblob.get("temperature", 1.0))
    sub_centers = int(cblob.get("sub_centers", 3))

    cls_m = OpenExerciseClassifierV5(
        num_classes=len(classes), in_channels=12, embedding_dim=64, sub_centers=sub_centers, cos_scale=16.0
    )
    cls_m.load_state_dict(cblob["state_dict"])
    cls_m.eval()

    rep_m = OpenRepCounterV5(in_channels=8)
    rep_m.load_state_dict(rblob["state_dict"])
    rep_m.eval()
    return cls_m, rep_m, classes, temp


def main() -> None:
    parser = argparse.ArgumentParser(description="Run standalone 6-pillar V4.0+V3.1 vs V5.0 A/B benchmark")
    parser.add_argument("--v5-dir", type=Path, default=ML_ROOT / "models_v5")
    parser.add_argument("--real-npz", type=Path, default=ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz")
    parser.add_argument("--aw-npz", type=Path, default=AW_DEFAULT_NPZ)
    parser.add_argument("--recgym-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "recgym_v4.npz")
    parser.add_argument("--wisdm-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "wisdm_watch_v4.npz")
    parser.add_argument("--out-json", type=Path, default=None)
    args = parser.parse_args()

    device = select_device()
    real_cache = np.load(args.real_npz, allow_pickle=True)
    real_classes = [str(c) for c in real_cache["classes"]]
    train_s, val_s, test_s = make_3way_subject_splits(real_cache["subjects"], seed=42)
    _, _, r_cls_test = build_classifier_splits(real_cache, train_s, val_s, test_s, real_classes)
    _, _, _, _, r_rep_test, r_rest_test = build_rep_splits(real_cache, train_s, val_s, test_s)
    aw_test, _, _ = load_applewatch_gym_records(args.aw_npz, split_filter="test")
    rg_test = load_v4_npz_records(args.recgym_npz, split_filter="test")
    wi_test = load_v4_npz_records(args.wisdm_npz, split_filter="test")
    timelines = build_unseen_test_timelines(n_timelines=12, base_seed=9000)

    b_cls, b_rep, b_classes, b_temp = load_production_baseline()
    baseline_res = evaluate_full_v5_6pillar_suite(
        "V4.0-Cls+V3.1-Rep", b_cls, b_rep, b_classes, b_temp,
        r_cls_test, r_rep_test, r_rest_test, aw_test, rg_test, wi_test, timelines, device,
    )
    report: Dict[str, Any] = {"baseline_v4_cls_v31_rep": baseline_res}

    if (args.v5_dir / "classifier_v5.pt").exists() and (args.v5_dir / "repcounter_v5.pt").exists():
        v5_cls, v5_rep, v5_classes, v5_temp = load_v5_candidate(args.v5_dir)
        report["v5_candidate"] = evaluate_full_v5_6pillar_suite(
            "V5.0-hybrid", v5_cls, v5_rep, v5_classes, v5_temp,
            r_cls_test, r_rep_test, r_rest_test, aw_test, rg_test, wi_test, timelines, device,
        )

    out_path = args.out_json or (args.v5_dir / "v5_standalone_benchmark.json")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"Saved 6-pillar benchmark -> {out_path}", flush=True)


if __name__ == "__main__":
    main()
