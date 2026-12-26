#!/usr/bin/env python3
"""
High-Throughput Dual Apple Watch Synthetic Dataset Generator & Scientific Quality/Usability Audit.

1. Generates a multi-subject, dual-wrist 50 Hz dataset across flagship lifts via shared
   `biomech_sim/dataset_builder.py` -> `data/synthetic/biomech_sim_v1.npz`.
2. Runs a 4-Pillar Quality & Usability Audit:
   - Pillar 1: Signal Physics & Symmetry (zero NaNs, |g|=1.000, Left vs Right canonical mirror fidelity)
   - Pillar 2: Distribution Fidelity vs Real Humans (MM-Fit / RecoFit gravity, accel RMS, gyro RMS)
   - Pillar 3: Zero-Shot Real-Trained V2 Model Evaluation (`model_version="v2"`, strictly non-circular!)
   - Pillar 4: Sim-to-Real Transfer Benchmarks on M4 MPS
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Tuple

import numpy as np

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.dataset_builder import extract_active_crop, generate_parallel_sim_npz
from biomech_sim.evaluator import LiveKineticEvaluator
from biomech_sim.exercises import ALL_SPECS, EXERCISE_SPECS
from features import REP_WINDOW
from train_real_models import (
    build_classifier_splits,
    build_rep_splits,
    evaluate_classifier_sets,
    evaluate_repcounter_sets,
    make_3way_subject_splits,
    select_device,
    train_classifier_v2,
    train_repcounter_v2,
)


def audit_zeroshot_v2_and_distributions(sim_npz: Path, max_per_class: int = 24) -> Dict[str, Any]:
    """
    Pillar 2 & 3:
      - Evaluates real-trained V2 models (`model_version="v2"`) strictly zero-shot on synthetic sets.
      - Compares synthetic vs real MM-Fit/RecoFit feature distributions on overlapping classes.
    """
    t0 = time.time()
    z = np.load(sim_npz, allow_pickle=True)
    streams = z["streams"]
    ex_ids = z["exercise_ids"]
    active_masks = z["active_masks"]
    reps = z["reps"]

    # Explicit model_version="v2" avoids circular evaluation against V3 hybrid checkpoints!
    ev = LiveKineticEvaluator(model_version="v2")
    per_ex_rep_err: Dict[str, List[float]] = defaultdict(list)
    per_ex_cls_hit: Dict[str, List[float]] = defaultdict(list)
    per_ex_cls_top3: Dict[str, List[float]] = defaultdict(list)
    rest_preds: List[float] = []
    dist_compare: Dict[str, Any] = {}

    by_ex: Dict[str, List[int]] = defaultdict(list)
    for i, e in enumerate(ex_ids):
        by_ex[str(e)].append(i)

    for spec in ALL_SPECS:
        eid = spec.exercise_id
        idxs = by_ex[eid][:max_per_class]
        if not idxs:
            continue
        sim_active_streams = []
        for idx in idxs:
            st = streams[idx].astype(np.float32)
            am = active_masks[idx].astype(np.float32)
            out = ev.infer_stream(st, am)
            gt_r = int(reps[idx])
            if spec.category == "non_exercise":
                rest_preds.append(float(out["predicted_reps_float"]))
            else:
                per_ex_rep_err[eid].append(abs(float(out["predicted_reps_float"]) - gt_r))
                if spec.real_dataset_match:
                    t3 = [x["class_id"] for x in out["top3"]]
                    per_ex_cls_hit[eid].append(1.0 if t3[0] == spec.real_dataset_match else 0.0)
                    per_ex_cls_top3[eid].append(1.0 if spec.real_dataset_match in t3 else 0.0)
            mask = am > 0.5
            sim_active_streams.append(st[:, mask] if np.sum(mask) >= 25 else st)

        if spec.real_dataset_match and spec.real_dataset_match in ev.real_stats_by_class:
            s_st = ev._compute_group_stats(sim_active_streams, "sim")
            r_st = ev.real_stats_by_class[spec.real_dataset_match]
            g_cos = float(np.dot(s_st["grav_mean"], r_st["grav_mean"]) / (
                max(1e-6, np.linalg.norm(s_st["grav_mean"]) * np.linalg.norm(r_st["grav_mean"]))
            ))
            dist_compare[eid] = {
                "real_class": spec.real_dataset_match,
                "real_dataset": r_st["dataset"],
                "sim_acc_rms": s_st["acc_mag_rms"],
                "real_acc_rms": r_st["acc_mag_rms"],
                "sim_gyr_rms": s_st["gyr_mag_rms"],
                "real_gyr_rms": r_st["gyr_mag_rms"],
                "gravity_cosine_sim": round(g_cos, 3),
                "zeroshot_v2_rep_mae": round(float(np.mean(per_ex_rep_err[eid])), 3) if per_ex_rep_err[eid] else None,
                "zeroshot_v2_cls_top1": round(float(np.mean(per_ex_cls_hit[eid])), 3) if per_ex_cls_hit[eid] else None,
                "zeroshot_v2_cls_top3": round(float(np.mean(per_ex_cls_top3[eid])), 3) if per_ex_cls_top3[eid] else None,
            }

    all_errs = [e for lst in per_ex_rep_err.values() for e in lst]
    per_ex_rep_summary = {
        eid: {
            "mae": round(float(np.mean(errs)), 3),
            "oboa_within_1": round(float(np.mean([e <= 1.0 for e in errs])), 4),
        }
        for eid, errs in per_ex_rep_err.items()
    }
    return {
        "evaluated_model_version": ev.model_version,
        "evaluated_streams": int(len(all_errs) + len(rest_preds)),
        "zeroshot_v2_rep_mae_all_lifts": round(float(np.mean(all_errs)), 3) if all_errs else None,
        "zeroshot_v2_rep_oboa_within_1": round(float(np.mean([e <= 1.0 for e in all_errs])), 4) if all_errs else None,
        "zeroshot_v2_rep_within_2": round(float(np.mean([e <= 2.0 for e in all_errs])), 4) if all_errs else None,
        "zeroshot_v2_rest_mean_false_reps": round(float(np.mean(rest_preds)), 3) if rest_preds else 0.0,
        "zeroshot_v2_rest_fp_gt1_rate": round(float(np.mean([x >= 1.5 for x in rest_preds])), 4) if rest_preds else 0.0,
        "per_exercise_rep_zeroshot": per_ex_rep_summary,
        "real_vs_sim_distribution_alignment": dist_compare,
        "seconds": round(time.time() - t0, 1),
    }


def run_sim_to_real_transfer_experiments(
    sim_npz: Path,
    real_npz: Path,
    epochs_rep: int = 16,
    epochs_cls: int = 18,
) -> Dict[str, Any]:
    """Pillar 4: Sim-Only & Hybrid Sim-to-Real Transfer Benchmarks on M4 MPS."""
    device = select_device()
    print(f"[Transfer] Running Sim-to-Real Transfer Benchmarks on {device}...", flush=True)

    real_cache = np.load(real_npz, allow_pickle=True)
    real_classes = [str(c) for c in real_cache["classes"]]
    train_s, val_s, test_s = make_3way_subject_splits(real_cache["subjects"], seed=42)

    r_cls_tr, r_cls_val, r_cls_test = build_classifier_splits(real_cache, train_s, val_s, test_s, real_classes)
    r_rep_tr, r_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test = build_rep_splits(real_cache, train_s, val_s, test_s)

    sim_z = np.load(sim_npz, allow_pickle=True)
    sim_streams, sim_targets, sim_masks = sim_z["streams"], sim_z["targets5"], sim_z["active_masks"]
    sim_subjs = [str(s) for s in sim_z["subjects"]]
    sim_eids = [str(e) for e in sim_z["exercise_ids"]]
    sim_reps = sim_z["reps"]
    uniq_sim_s = sorted(set(sim_subjs))
    n_u = len(uniq_sim_s)
    sim_test_s = set(uniq_sim_s[:max(4, n_u // 8)])
    sim_val_s = set(uniq_sim_s[max(4, n_u // 8):max(8, n_u // 4)])
    sim_train_s = set(uniq_sim_s) - sim_test_s - sim_val_s

    s_rep_tr: List[Tuple[np.ndarray, np.ndarray]] = []
    s_neg_tr: List[np.ndarray] = []
    s_rep_test: List[dict] = []
    for i in range(len(sim_streams)):
        s, eid = sim_subjs[i], sim_eids[i]
        st = sim_streams[i].astype(np.float32)
        t5 = sim_targets[i].astype(np.float32)
        if EXERCISE_SPECS[eid].category == "non_exercise":
            if s in sim_train_s and st.shape[1] >= REP_WINDOW:
                s_neg_tr.append(st[0:6, :REP_WINDOW])
            continue
        if s in sim_train_s:
            s_rep_tr.append((st[0:6], t5))
        elif s in sim_test_s:
            s_rep_test.append({"stream6": st[0:6], "reps": int(sim_reps[i]), "dataset": "sim", "exercise": eid})
    s_neg_arr = np.stack(s_neg_tr, axis=0) if s_neg_tr else np.zeros((1, 6, REP_WINDOW), dtype=np.float32)

    sim_only_rep_model, sim_only_rep_report = train_repcounter_v2(
        s_rep_tr[:3600], s_neg_arr, r_rep_val, r_rest_val, r_rep_test, r_rest_test,
        epochs=epochs_rep, device=device,
    )
    sim_only_on_sim = evaluate_repcounter_sets(sim_only_rep_model.to(device), s_rep_test[:200], [], device)

    rng = np.random.default_rng(77)
    sim_sub_idx = rng.choice(len(s_rep_tr), size=min(1800, len(s_rep_tr)), replace=False)
    hyb_rep_tr = list(r_rep_tr) + [s_rep_tr[i] for i in sim_sub_idx]
    hyb_neg_tr = np.concatenate([r_neg_tr, s_neg_arr[:min(400, len(s_neg_arr))]], axis=0)
    hyb_rep_model, hyb_rep_report = train_repcounter_v2(
        hyb_rep_tr, hyb_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test,
        epochs=epochs_rep, device=device,
    )
    hyb_rep_on_sim = evaluate_repcounter_sets(hyb_rep_model.to(device), s_rep_test[:200], [], device)

    new_sim_classes = [s.exercise_id for s in ALL_SPECS if s.exercise_id not in real_classes and s.category != "non_exercise"]
    hybrid_classes = [c for c in real_classes if c != "non_exercise"] + new_sim_classes + ["non_exercise"]
    cls_to_idx = {c: i for i, c in enumerate(hybrid_classes)}
    real_non_idx = len(real_classes) - 1
    hyb_non_idx = len(hybrid_classes) - 1

    def remap_real_idx(old_lbl: int) -> int:
        return hyb_non_idx if old_lbl == real_non_idx else cls_to_idx[real_classes[old_lbl]]

    h_cls_tr: List[Tuple[np.ndarray, int]] = [(st, remap_real_idx(lbl)) for st, lbl in r_cls_tr]
    h_cls_val = [dict(x, label=remap_real_idx(x["label"])) for x in r_cls_val]
    h_cls_test_real = [dict(x, label=remap_real_idx(x["label"])) for x in r_cls_test]
    h_cls_test_sim_new: List[dict] = []

    per_cls_cap: Counter = Counter()
    for i in range(len(sim_streams)):
        s, eid = sim_subjs[i], sim_eids[i]
        st = extract_active_crop(sim_streams[i], sim_masks[i])
        if EXERCISE_SPECS[eid].category == "non_exercise":
            if s in sim_train_s and per_cls_cap["non_exercise"] < 260:
                h_cls_tr.append((st, hyb_non_idx))
                per_cls_cap["non_exercise"] += 1
            continue
        if eid not in cls_to_idx:
            continue
        lbl = cls_to_idx[eid]
        is_new_machine = eid in new_sim_classes
        if s in sim_train_s:
            cap = 160 if is_new_machine else 40
            if per_cls_cap[eid] < cap:
                h_cls_tr.append((st, lbl))
                per_cls_cap[eid] += 1
        elif s in sim_test_s and is_new_machine:
            h_cls_test_sim_new.append({"stream": st, "label": lbl, "dataset": "sim", "exercise": eid})

    hyb_cls_model, hyb_temp, hyb_cls_report = train_classifier_v2(
        h_cls_tr, h_cls_val, h_cls_test_real, hybrid_classes, epochs=epochs_cls, device=device
    )
    hyb_cls_on_new_sim, _, _ = evaluate_classifier_sets(
        hyb_cls_model.to(device), h_cls_test_sim_new, device, len(hybrid_classes), temperature=hyb_temp
    )

    return {
        "device": str(device),
        "sim_split": {"train_subjects": len(sim_train_s), "val_subjects": len(sim_val_s), "test_subjects": len(sim_test_s)},
        "exp_a_sim_only_repcounter_on_real_unseen": sim_only_rep_report["unseen_test_metrics"],
        "exp_a_sim_only_repcounter_on_sim_unseen": sim_only_on_sim,
        "exp_b_hybrid_repcounter_on_real_unseen": hyb_rep_report["unseen_test_metrics"],
        "exp_b_hybrid_repcounter_on_sim_unseen": hyb_rep_on_sim,
        "exp_c_hybrid_classifier_classes": len(hybrid_classes),
        "exp_c_new_machine_cable_classes": new_sim_classes,
        "exp_c_hybrid_classifier_on_real_unseen_778": hyb_cls_report["unseen_test_metrics"],
        "exp_c_hybrid_classifier_on_unseen_sim_machines": hyb_cls_on_new_sim,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate dual-Watch synthetic dataset & run quality audit")
    parser.add_argument("--subjects", type=int, default=64)
    parser.add_argument("--sets-per-ex", type=int, default=1)
    parser.add_argument("--rep-epochs", type=int, default=16)
    parser.add_argument("--cls-epochs", type=int, default=18)
    parser.add_argument("--out", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v1.npz")
    parser.add_argument("--report", type=Path, default=ML_ROOT / "artifacts" / "biomech_sim_quality_report.json")
    args = parser.parse_args()

    real_npz = ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz"
    physics = generate_parallel_sim_npz(
        n_subjects=args.subjects,
        activity_ids=[s.exercise_id for s in ALL_SPECS],
        out_npz=args.out,
        sets_per_ex=args.sets_per_ex,
        seed=2026,
        subj_prefix="sim",
        wide_randomization=False,
    )
    zeroshot = audit_zeroshot_v2_and_distributions(args.out)
    transfer = run_sim_to_real_transfer_experiments(args.out, real_npz, epochs_rep=args.rep_epochs, epochs_cls=args.cls_epochs)

    report = {
        "pillar_1_generation_and_physics": physics,
        "pillar_2_3_zeroshot_v2_and_distributions": zeroshot,
        "pillar_4_sim_to_real_transfer": transfer,
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"\n=== BIOMECH SIM QUALITY & USABILITY AUDIT COMPLETE -> {args.report} ===", flush=True)


if __name__ == "__main__":
    main()
