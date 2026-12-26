#!/usr/bin/env python3
"""
V3.1 Hybrid Real + Right-Handed 3D Biomechanical Multi-Variation Training & CoreML Export Pipeline.

Combines:
  - 100% of real human wrist-IMU data (Microsoft RecoFit + MM-Fit, strict 3-way subject-disjoint split)
  - Right-handed 3D biomechanical dual Apple Watch simulations across:
      * 31 canonical flagship lifts + diverse parametric OpenMotra catalog variations
      * Strict unilateral single-arm emission & alternating per-arm target alignment
      * All 8 realistic gym hard-negative behaviors

Produces:
  - OpenExerciseClassifier V3.1 (35 exact OpenMotra catalog classes + 64-D L2 embedding, FP16 CoreML)
  - OpenRepCounter V3.1 (8-ch U-Net density-integral, FP16 CoreML)
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
import torch

ML_ROOT = Path(__file__).resolve().parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import load_full_catalog_specs
from biomech_sim.dataset_builder import extract_active_crop, generate_parallel_sim_npz
from export.export_coreml_v2 import export_and_verify_coreml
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

MODEL_VERSION = "3.1-hybrid"

# 35 Exact OpenMotra Catalog Classes (every strength ID exists verbatim in exercises.json!)
V3_CLASSES_35: List[str] = [
    # 17 Real RecoFit + MM-Fit anchored lifts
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
    # 17 New High-Value Gym Machine / Cable / Preacher / Forearm / Compound Lifts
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
    # Rejection / Hard-Negative Class (always final index)
    "non_exercise",
]

# Maps exact canonical OpenMotra catalog IDs (including parametric variations) -> V3.1 class ID
SIM_ID_TO_V3_CLASS: Dict[str, str] = {
    # 17 new flagship classes + verified catalog variations
    "machine_tricep_press": "machine_tricep_press",
    "preacher_curl": "preacher_curl",
    "machine_hammer_preacher_curl": "preacher_curl",
    "cable_v_handle_seated_row": "cable_v_handle_seated_row",
    "machine_chest_press": "machine_chest_press",
    "incline_machine_chest_press": "machine_chest_press",
    "cable_lat_pulldown_wide_hammer": "cable_lat_pulldown_wide_hammer",
    "cable_lat_pulldown_v_grip": "cable_lat_pulldown_v_grip",
    "cable_lat_pulldown_wide_grip": "lat_pulldown",
    "lat_pulldown": "lat_pulldown",
    "dumbbell_forearm_curl": "dumbbell_forearm_curl",
    "barbell_forearm_curl": "dumbbell_forearm_curl",
    "dumbbell_reverse_forearm_curl": "dumbbell_reverse_forearm_curl",
    "reverse_dumbbell_wrist_curl": "dumbbell_reverse_forearm_curl",
    "machine_hammer_shoulder_press": "machine_hammer_shoulder_press",
    "machine_shoulder_press": "machine_hammer_shoulder_press",
    "chest_supported_row": "chest_supported_row",
    "chest_supported_db_row": "chest_supported_row",
    "machine_hammer_row": "chest_supported_row",
    "tricep_pushdown": "tricep_pushdown",
    "single_arm_tricep_pushdown": "tricep_pushdown",
    "face_pull": "face_pull",
    "seated_cable_face_pull": "face_pull",
    "cable_chest_fly": "cable_chest_fly",
    "pec_deck": "cable_chest_fly",
    "low_to_high_cable_fly": "cable_chest_fly",
    "hammer_curl": "hammer_curl",
    "cross_body_dumbbell_hammer_curl": "hammer_curl",
    "incline_dumbbell_press": "incline_dumbbell_press",
    "incline_barbell_bench_press": "incline_dumbbell_press",
    "smith_incline_bench_press": "incline_dumbbell_press",
    "conventional_deadlift": "conventional_deadlift",
    "pull_up": "pull_up",
    "assisted_pull_up": "pull_up",
    # Shared real-class variations
    "dumbbell_bicep_curl": "dumbbell_bicep_curl",
    "ez_bar_curl": "dumbbell_bicep_curl",
    "barbell_bench_press": "barbell_bench_press",
    "dumbbell_bench_press": "barbell_bench_press",
    "close_grip_bench_press": "barbell_bench_press",
    "smith_bench_press": "barbell_bench_press",
    "overhead_press": "overhead_press",
    "dumbbell_shoulder_press": "overhead_press",
    "arnold_press": "overhead_press",
    "barbell_row": "barbell_row",
    "lateral_raise": "lateral_raise",
    "cable_lateral_raise": "lateral_raise",
    "rear_delt_fly": "rear_delt_fly",
    "overhead_tricep_extension": "overhead_tricep_extension",
    "cable_overhead_tricep_extension": "overhead_tricep_extension",
    "dumbbell_tricep_kickback": "dumbbell_tricep_kickback",
    "skull_crusher": "skull_crusher",
    "chest_dip": "chest_dip",
    "push_up": "push_up",
    "diamond_push_up": "push_up",
    "barbell_back_squat": "barbell_back_squat",
    "bodyweight_lunge": "bodyweight_lunge",
    "kettlebell_swing": "kettlebell_swing",
    "sit_up": "sit_up",
    "russian_twist": "russian_twist",
}

EXTRA_REP_DIVERSITY: List[str] = [
    "dumbbell_pullover", "dumbbell_chest_fly", "landmine_press", "push_press", "upright_row",
    "incline_dumbbell_fly", "decline_barbell_bench_press", "decline_dumbbell_press",
    "single_arm_cable_pullover", "single_arm_lat_pulldown", "seated_cable_chest_press",
    "machine_tricep_extension", "machine_seated_tricep_dip", "dumbbell_reverse_lunge",
]


def _select_v3_sim_activities() -> List[str]:
    specs = load_full_catalog_specs()
    chosen = [eid for eid in SIM_ID_TO_V3_CLASS if eid in specs]
    for eid in EXTRA_REP_DIVERSITY:
        if eid in specs and eid not in chosen:
            chosen.append(eid)
    for eid, sp in specs.items():
        if sp.category == "non_exercise" and eid not in chosen:
            chosen.append(eid)
    return chosen


def main() -> None:
    parser = argparse.ArgumentParser(description="Train & export V3.1 Hybrid 35-class OpenMotra CoreML Watch models")
    parser.add_argument("--subjects", type=int, default=72)
    parser.add_argument("--cls-epochs", type=int, default=30)
    parser.add_argument("--rep-epochs", type=int, default=24)
    parser.add_argument("--sim-npz", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v3.npz")
    parser.add_argument("--real-npz", type=Path, default=ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz")
    parser.add_argument("--out", type=Path, default=ML_ROOT / "artifacts")
    parser.add_argument("--install-to-app", action="store_true")
    parser.add_argument("--reuse-sim", action="store_true")
    args = parser.parse_args()

    device = select_device()
    print(f"[V{MODEL_VERSION}] Device: {device} | Classes: {len(V3_CLASSES_35)}", flush=True)

    if args.reuse_sim and args.sim_npz.exists():
        print(f"[V{MODEL_VERSION} Sim] Reusing cached {args.sim_npz}", flush=True)
        sim_meta = {"reused": True}
    else:
        activities = _select_v3_sim_activities()
        sim_meta = generate_parallel_sim_npz(
            n_subjects=args.subjects,
            activity_ids=activities,
            out_npz=args.sim_npz,
            class_map=SIM_ID_TO_V3_CLASS,
            sets_per_ex=1,
            seed=2031,
            subj_prefix="simv31",
            wide_randomization=True,
        )

    # 1. Load real RecoFit + MM-Fit 3-way subject-disjoint splits
    real_cache = np.load(args.real_npz, allow_pickle=True)
    real_classes = [str(c) for c in real_cache["classes"]]
    train_s, val_s, test_s = make_3way_subject_splits(real_cache["subjects"], seed=42)
    r_cls_tr, r_cls_val, r_cls_test = build_classifier_splits(real_cache, train_s, val_s, test_s, real_classes)
    r_rep_tr, r_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test = build_rep_splits(real_cache, train_s, val_s, test_s)

    cls_to_idx = {c: i for i, c in enumerate(V3_CLASSES_35)}
    real_set = set(real_classes)
    new_classes = [c for c in V3_CLASSES_35 if c not in real_set]
    real_non_idx = len(real_classes) - 1
    v3_non_idx = len(V3_CLASSES_35) - 1

    def remap_real(old_lbl: int) -> int:
        return v3_non_idx if old_lbl == real_non_idx else cls_to_idx[real_classes[old_lbl]]

    # 2. Load V3.1 synthetic dataset with strict subject-disjoint split (80% train / 10% val / 10% unseen test)
    sz = np.load(args.sim_npz, allow_pickle=True)
    s_streams, s_targets, s_masks = sz["streams"], sz["targets5"], sz["active_masks"]
    s_subjs = [str(x) for x in sz["subjects"]]
    s_v3cls = [str(x) for x in sz["v3_classes"]]
    s_negs = sz["is_negs"]
    s_reps = sz["reps"]
    uniq_s = sorted(set(s_subjs))
    n_u = len(uniq_s)
    sim_test_s = set(uniq_s[:max(6, n_u // 10)])
    sim_val_s = set(uniq_s[max(6, n_u // 10):max(12, n_u // 5)])
    sim_train_s = set(uniq_s) - sim_test_s - sim_val_s

    # 3. Build V3.1 Hybrid Classifier Splits
    v3_cls_tr: List[Tuple[np.ndarray, int]] = [(st, remap_real(lbl)) for st, lbl in r_cls_tr]
    v3_cls_val_real = [dict(x, label=remap_real(x["label"])) for x in r_cls_val]
    v3_cls_test_real = [dict(x, label=remap_real(x["label"])) for x in r_cls_test]
    v3_cls_val_sim_new: List[dict] = []
    v3_cls_test_sim_new: List[dict] = []
    v3_cls_test_hard_neg: List[dict] = []

    cls_cap: Counter = Counter()
    for i in range(len(s_streams)):
        subj = s_subjs[i]
        vc = s_v3cls[i]
        if not vc or vc not in cls_to_idx:
            continue
        lbl = cls_to_idx[vc]
        is_neg = bool(s_negs[i])
        is_new = vc in new_classes
        st = extract_active_crop(s_streams[i], s_masks[i])
        if subj in sim_train_s:
            cap = 450 if is_neg else (240 if is_new else 50)
            if cls_cap[vc] < cap:
                v3_cls_tr.append((st, lbl))
                cls_cap[vc] += 1
        elif subj in sim_val_s and is_new:
            v3_cls_val_sim_new.append({"stream": st, "label": lbl, "dataset": "sim", "exercise": vc})
        elif subj in sim_test_s:
            if is_new:
                v3_cls_test_sim_new.append({"stream": st, "label": lbl, "dataset": "sim", "exercise": vc})
            elif is_neg:
                v3_cls_test_hard_neg.append({"stream": st, "label": lbl, "dataset": "sim_neg", "exercise": "non_exercise"})

    rng = np.random.default_rng(42)
    val_sim_pick = [
        v3_cls_val_sim_new[i]
        for i in rng.choice(len(v3_cls_val_sim_new), size=min(170, len(v3_cls_val_sim_new)), replace=False)
    ] if v3_cls_val_sim_new else []
    combined_val_cls = v3_cls_val_real + val_sim_pick

    print(
        f"\n[Classifier V{MODEL_VERSION}] {len(v3_cls_tr):,} train crops/ep | "
        f"{len(v3_cls_val_real)} real val + {len(val_sim_pick)} new-sim val | "
        f"{len(v3_cls_test_real)} UNSEEN REAL test | {len(v3_cls_test_sim_new)} UNSEEN NEW-GYM test",
        flush=True,
    )
    classifier, temp, cls_report_real = train_classifier_v2(
        v3_cls_tr, combined_val_cls, v3_cls_test_real, V3_CLASSES_35, epochs=args.cls_epochs, device=device
    )
    cls_new_sim_metrics, _, _ = evaluate_classifier_sets(
        classifier.to(device), v3_cls_test_sim_new, device, len(V3_CLASSES_35), temperature=temp
    )
    cls_hard_neg_metrics, _, _ = evaluate_classifier_sets(
        classifier.to(device), v3_cls_test_hard_neg, device, len(V3_CLASSES_35), temperature=temp
    )
    classifier = classifier.cpu().eval()
    args.out.mkdir(parents=True, exist_ok=True)
    torch.save({
        "model_version": MODEL_VERSION,
        "state_dict": classifier.state_dict(),
        "temperature": float(temp),
        "classes": V3_CLASSES_35,
    }, args.out / "classifier_v3.pt")
    print(
        f"[Classifier V{MODEL_VERSION}] DONE -> UNSEEN REAL top1={cls_report_real['unseen_test_metrics']['top1']:.4f} "
        f"(ex_top1={cls_report_real['unseen_test_metrics']['exercise_only_top1']:.4f}, "
        f"t4={cls_report_real['unseen_test_metrics']['template_4_lift_acc']}) | "
        f"UNSEEN 17 NEW GYM top1={cls_new_sim_metrics['top1']:.4f} top3={cls_new_sim_metrics['top3']:.4f} | "
        f"UNSEEN 8 HARD-NEG acc={cls_hard_neg_metrics['top1']:.4f}",
        flush=True,
    )

    # 4. Build V3.1 Hybrid RepCounter Splits
    s_rep_tr: List[Tuple[np.ndarray, np.ndarray]] = []
    s_neg_tr: List[np.ndarray] = []
    s_rep_test: List[dict] = []
    s_rest_test: List[np.ndarray] = []
    for i in range(len(s_streams)):
        subj = s_subjs[i]
        st = s_streams[i].astype(np.float32)
        t5 = s_targets[i].astype(np.float32)
        if bool(s_negs[i]):
            if st.shape[1] >= REP_WINDOW:
                c1, c2 = st[0:6, :REP_WINDOW], st[0:6, -REP_WINDOW:]
                if subj in sim_train_s:
                    s_neg_tr.extend([c1, c2])
                elif subj in sim_test_s:
                    s_rest_test.append(c1)
            continue
        if subj in sim_train_s:
            s_rep_tr.append((st[0:6], t5))
        elif subj in sim_test_s:
            s_rep_test.append({"stream6": st[0:6], "reps": int(s_reps[i]), "dataset": "sim", "exercise": s_v3cls[i]})

    sim_rep_pick = [s_rep_tr[i] for i in rng.choice(len(s_rep_tr), size=min(2200, len(s_rep_tr)), replace=False)]
    sim_neg_arr = np.stack(s_neg_tr, axis=0)
    neg_pick_idx = rng.choice(len(sim_neg_arr), size=min(900, len(sim_neg_arr)), replace=False)
    v3_rep_tr = list(r_rep_tr) + sim_rep_pick
    v3_neg_tr = np.concatenate([r_neg_tr, sim_neg_arr[neg_pick_idx]], axis=0)

    print(
        f"\n[RepCounter V{MODEL_VERSION}] {len(v3_rep_tr):,} active ({len(r_rep_tr)} real + {len(sim_rep_pick)} sim) + "
        f"{len(v3_neg_tr):,} neg ({len(r_neg_tr)} real + {len(neg_pick_idx)} gym hard-neg)...",
        flush=True,
    )
    rep_counter, rep_report_real = train_repcounter_v2(
        v3_rep_tr, v3_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test,
        epochs=args.rep_epochs, device=device,
    )
    rep_sim_metrics = evaluate_repcounter_sets(
        rep_counter.to(device), s_rep_test[:280], s_rest_test[:120], device
    )
    rep_counter = rep_counter.cpu().eval()
    torch.save({
        "model_version": MODEL_VERSION,
        "state_dict": rep_counter.state_dict(),
    }, args.out / "repcounter_v3.pt")
    print(
        f"[RepCounter V{MODEL_VERSION}] DONE -> UNSEEN REAL MAE={rep_report_real['unseen_test_metrics']['mae_reps']:.3f} "
        f"OBOA={rep_report_real['unseen_test_metrics']['oboa_within_1_rep']:.4f} "
        f"(MM-Fit MAE={rep_report_real['unseen_test_metrics']['per_dataset']['mmfit']['mae']:.3f}) | "
        f"UNSEEN SIM GYM MAE={rep_sim_metrics['mae_reps']:.3f} OBOA={rep_sim_metrics['oboa_within_1_rep']:.4f} "
        f"HARD-NEG FP={rep_sim_metrics['rest_false_positive_rate']:.4f}",
        flush=True,
    )

    # 5. Safety Gate before installing into OpenMotra app bundle
    real_top1 = cls_report_real["unseen_test_metrics"]["top1"]
    mm_mae = rep_report_real["unseen_test_metrics"]["per_dataset"]["mmfit"]["mae"]
    passes_gate = (real_top1 >= 0.93) and (mm_mae <= 0.58)
    print(f"\n[V{MODEL_VERSION} Safety Gate] real_top1={real_top1:.4f} (>=0.93) | mmfit_mae={mm_mae:.3f} (<=0.58) -> PASS={passes_gate}", flush=True)

    app_models_dir = (ML_ROOT.parent / "Apps" / "SharedResources" / "Models") if (args.install_to_app and passes_gate) else None
    export_info = export_and_verify_coreml(
        classifier=classifier,
        temperature=temp,
        rep_counter=rep_counter,
        classes=V3_CLASSES_35,
        test_cls_sets=v3_cls_test_real,
        test_rep_sets=r_rep_test,
        test_rest=r_rest_test,
        out_dir=args.out,
        app_models_dir=app_models_dir,
        model_version=MODEL_VERSION,
        cls_description=(
            f"OpenMotra V3.1 {len(V3_CLASSES_35)}-class wrist-IMU CosFace classifier + 64-D embedding "
            f"(12-ch, 3.2s, hybrid RecoFit + MM-Fit + BiomechSim V3.1)"
        ),
        rep_description=(
            "OpenMotra V3.1 1D GroupNorm U-Net wrist-IMU density-integral & peak rep counter "
            "(8-ch, 5.12s, hybrid RecoFit + MM-Fit + BiomechSim V3.1)"
        ),
        training_data="Microsoft RecoFit (CDLA-Permissive-2.0) + MM-Fit (MIT) + OpenMotra BiomechSim V3.1",
    )

    final_report = {
        "model_version": MODEL_VERSION,
        "device": str(device),
        "classes": V3_CLASSES_35,
        "new_gym_classes": new_classes,
        "sim_generation": sim_meta,
        "passes_safety_gate": passes_gate,
        "installed_to_app": app_models_dir is not None,
        "exercise_classifier_real_unseen": cls_report_real,
        "exercise_classifier_new_gym_unseen": cls_new_sim_metrics,
        "exercise_classifier_hard_neg_unseen": cls_hard_neg_metrics,
        "rep_counter_real_unseen": rep_report_real,
        "rep_counter_sim_unseen": rep_sim_metrics,
        "export": export_info,
    }
    rep_path = args.out / "training_report_v3.json"
    rep_path.write_text(json.dumps(final_report, indent=2), encoding="utf-8")
    print(f"\n=== V{MODEL_VERSION} TRAINING & COREML EXPORT COMPLETE -> {rep_path} ===", flush=True)


if __name__ == "__main__":
    main()
