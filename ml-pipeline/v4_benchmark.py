"""
Shared A/B Benchmark Evaluation Harness for V3.1 vs V4 OpenMotra Models.

Evaluates any `(OpenExerciseClassifier, OpenRepCounter, classes, temperature)` checkpoint
identically across all 4 empirical benchmark pillars:
  (a) Unseen RecoFit + MM-Fit real humans (exact 3-way subject-disjoint test split)
  (b) Unseen UCI RecGym test subjects (shared 3 gym lifts, 3 leg-machine lifts, cardio/Null rejection)
  (c) Unseen UCI WISDM smartwatch test subjects (18 real-world ADLs, ghost-set FP rate at conf >= 0.50)
  (d) Unseen Continuous Multi-Set Gym Timelines (sliding-window set-detection & classification F1)
"""

from __future__ import annotations

import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np
import torch
import torch.nn.functional as F

ML_ROOT = Path(__file__).resolve().parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.continuous_timeline import ContinuousTimelineResult, simulate_continuous_gym_session
from features import (
    CLS_WINDOW,
    REP_WINDOW,
    extract_set_windows_for_cls,
    is_watch_ghost_rejected,
    stream9_to_cls12,
)
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter
from train_real_models import (
    evaluate_classifier_sets,
    evaluate_repcounter_sets,
    predict_set_reps_unet,
)

RECGYM_SHARED_3: Tuple[str, ...] = (
    "barbell_bench_press",
    "dumbbell_bicep_curl",
    "barbell_back_squat",
)
RECGYM_LEG_3: Tuple[str, ...] = (
    "leg_press",
    "seated_leg_curl",
    "hip_adductor_machine",
)

TIMELINE_EXERCISE_PAIRS: Tuple[Tuple[str, str], ...] = (
    ("dumbbell_bicep_curl", "barbell_bench_press"),
    ("overhead_press", "barbell_row"),
    ("lateral_raise", "barbell_back_squat"),
    ("preacher_curl", "tricep_pushdown"),
    ("machine_chest_press", "cable_v_handle_seated_row"),
    ("face_pull", "pull_up"),
    ("hammer_curl", "incline_dumbbell_press"),
    ("cable_chest_fly", "chest_supported_row"),
    ("skull_crusher", "overhead_tricep_extension"),
    ("machine_hammer_shoulder_press", "machine_tricep_press"),
    ("conventional_deadlift", "lat_pulldown"),
    ("push_up", "dumbbell_bicep_curl"),
)


def load_v4_npz_records(npz_path: Path, split_filter: Optional[str] = None) -> List[Dict[str, Any]]:
    """Loads processed V4 dataset `.npz` (RecGym or WISDM) into record dicts."""
    z = np.load(npz_path, allow_pickle=True)
    streams = z["streams"]
    datasets = z["datasets"]
    subjects = z["subjects"]
    splits = z["splits"]
    ex_ids = z["exercise_ids"]
    raw_acts = z["raw_activities"]
    has_grav = z["has_gravity"]
    out: List[Dict[str, Any]] = []
    for i in range(len(streams)):
        sp = str(splits[i])
        if split_filter is not None and sp != split_filter:
            continue
        out.append({
            "dataset": str(datasets[i]),
            "subject": str(subjects[i]),
            "split": sp,
            "exercise_id": str(ex_ids[i]),
            "raw_activity": str(raw_acts[i]),
            "has_gravity": bool(has_grav[i]),
            "stream": streams[i].astype(np.float32),
        })
    return out


def build_unseen_test_timelines(n_timelines: int = 12, base_seed: int = 9000) -> List[ContinuousTimelineResult]:
    """Generates deterministic unseen continuous multi-set gym timelines for A/B benchmarking."""
    timelines: List[ContinuousTimelineResult] = []
    for i in range(n_timelines):
        pair = TIMELINE_EXERCISE_PAIRS[i % len(TIMELINE_EXERCISE_PAIRS)]
        tl = simulate_continuous_gym_session(
            exercises=pair,
            sets_per_exercise=2,
            reps_range=(6, 10),
            rest_duration_s=(4.5, 7.5),
            walk_duration_s=4.0,
            adjust_duration_s=3.0,
            include_drop_set=(i % 2 == 0),
            seed=base_seed + i,
        )
        timelines.append(tl)
    return timelines


@torch.no_grad()
def _infer_classifier_probs_batch(
    classifier: OpenExerciseClassifier,
    streams: Sequence[np.ndarray],
    device: torch.device,
    temperature: float,
    n_windows: int = 3,
    batch_size: int = 256,
) -> np.ndarray:
    """Fast batched set/window inference returning `(N, num_classes)` calibrated softmax probabilities."""
    classifier.eval()
    all_wins: List[np.ndarray] = []
    counts: List[int] = []
    for st in streams:
        wins9 = extract_set_windows_for_cls(st, n_windows=n_windows)
        wins12 = np.stack([stream9_to_cls12(w) for w in wins9], axis=0)
        all_wins.append(wins12)
        counts.append(len(wins12))

    if not all_wins:
        return np.zeros((0, classifier.num_classes), dtype=np.float32)

    cat = np.concatenate(all_wins, axis=0)
    logits_chunks: List[np.ndarray] = []
    for s in range(0, len(cat), batch_size):
        bx = torch.from_numpy(cat[s:s + batch_size]).to(device)
        lg, _ = classifier.forward_with_embedding(bx, temperature=temperature)
        logits_chunks.append(lg.cpu().numpy())
    flat_logits = np.concatenate(logits_chunks, axis=0)

    mean_logits = np.empty((len(streams), classifier.num_classes), dtype=np.float32)
    cur = 0
    for i, c in enumerate(counts):
        mean_logits[i] = flat_logits[cur:cur + c].mean(axis=0)
        cur += c
    return F.softmax(torch.from_numpy(mean_logits), dim=1).numpy()


def _f1_for_class(y_true: Sequence[str], y_pred: Sequence[str], target: str) -> Tuple[float, int]:
    tp = sum(1 for yt, yp in zip(y_true, y_pred) if yt == target and yp == target)
    fp = sum(1 for yt, yp in zip(y_true, y_pred) if yt != target and yp == target)
    fn = sum(1 for yt, yp in zip(y_true, y_pred) if yt == target and yp != target)
    sup = tp + fn
    f1 = (2.0 * tp) / max(1e-6, 2.0 * tp + fp + fn)
    return round(float(f1), 4), int(sup)


def evaluate_recgym_unseen(
    classifier: OpenExerciseClassifier,
    classes: List[str],
    temperature: float,
    recgym_test_records: List[Dict[str, Any]],
    device: torch.device,
) -> Dict[str, Any]:
    """Benchmarks unseen RecGym test subjects (shared lifts, leg machines, and cardio/Null rejection)."""
    streams = [r["stream"] for r in recgym_test_records]
    probs = _infer_classifier_probs_batch(classifier, streams, device, temperature, n_windows=3)
    pred_idx = probs.argmax(axis=1)
    pred_conf = probs.max(axis=1)
    pred_names = [classes[int(i)] for i in pred_idx]
    true_names = [r["exercise_id"] for r in recgym_test_records]

    per_class: Dict[str, Dict[str, Any]] = {}
    all_7 = list(RECGYM_SHARED_3) + list(RECGYM_LEG_3) + ["non_exercise"]
    for cname in all_7:
        f1, sup = _f1_for_class(true_names, pred_names, cname)
        rec_hits = sum(1 for yt, yp in zip(true_names, pred_names) if yt == cname and yp == cname)
        per_class[cname] = {
            "f1": f1,
            "recall": round(rec_hits / max(1, sup), 4),
            "support": sup,
        }

    shared_idx = [i for i, yt in enumerate(true_names) if yt in RECGYM_SHARED_3]
    leg_idx = [i for i, yt in enumerate(true_names) if yt in RECGYM_LEG_3]
    neg_idx = [i for i, yt in enumerate(true_names) if yt == "non_exercise"]

    shared_acc = float(np.mean([pred_names[i] == true_names[i] for i in shared_idx])) if shared_idx else 0.0
    shared_f1 = float(np.mean([per_class[c]["f1"] for c in RECGYM_SHARED_3]))
    leg_supported = all(c in classes for c in RECGYM_LEG_3)
    leg_acc = float(np.mean([pred_names[i] == true_names[i] for i in leg_idx])) if leg_idx else 0.0
    leg_f1 = float(np.mean([per_class[c]["f1"] for c in RECGYM_LEG_3]))

    neg_rej = float(np.mean([pred_names[i] == "non_exercise" for i in neg_idx])) if neg_idx else 0.0
    neg_ghost_050 = float(
        np.mean([(pred_names[i] != "non_exercise" and pred_conf[i] >= 0.50) for i in neg_idx])
    ) if neg_idx else 0.0

    per_raw_neg: Dict[str, Dict[str, Any]] = {}
    neg_by_raw: Dict[str, List[int]] = defaultdict(list)
    for i in neg_idx:
        neg_by_raw[recgym_test_records[i]["raw_activity"]].append(i)
    for raw_a, idxs in sorted(neg_by_raw.items()):
        fp50 = sum(1 for i in idxs if pred_names[i] != "non_exercise" and pred_conf[i] >= 0.50)
        per_raw_neg[raw_a] = {
            "count": len(idxs),
            "rejection_acc": round(sum(1 for i in idxs if pred_names[i] == "non_exercise") / len(idxs), 4),
            "ghost_fp_rate_050": round(fp50 / len(idxs), 4),
        }

    return {
        "total_windows": len(recgym_test_records),
        "shared_3_top1": round(shared_acc, 4),
        "shared_3_macro_f1": round(shared_f1, 4),
        "leg_3_supported": leg_supported,
        "leg_3_top1": round(leg_acc, 4),
        "leg_3_macro_f1": round(leg_f1, 4),
        "neg_rejection_acc": round(neg_rej, 4),
        "neg_ghost_fp_rate_050": round(neg_ghost_050, 4),
        "overall_7class_macro_f1": round(float(np.mean([per_class[c]["f1"] for c in all_7])), 4),
        "per_class": per_class,
        "per_raw_negative": per_raw_neg,
    }


def evaluate_wisdm_unseen(
    classifier: OpenExerciseClassifier,
    rep_counter: Optional[OpenRepCounter],
    classes: List[str],
    temperature: float,
    wisdm_test_records: List[Dict[str, Any]],
    device: torch.device,
) -> Dict[str, Any]:
    """Benchmarks unseen WISDM smartwatch test subjects across all 18 real-world ADLs."""
    if not wisdm_test_records:
        return {"windows": 0}
    streams = [r["stream"] for r in wisdm_test_records]
    probs = _infer_classifier_probs_batch(classifier, streams, device, temperature, n_windows=3)
    non_ex_idx = len(classes) - 1
    pred_idx = probs.argmax(axis=1)
    pred_conf = probs.max(axis=1)
    non_ex_prob = probs[:, non_ex_idx]

    raw_fp = (pred_idx != non_ex_idx)
    ghost_050 = raw_fp & (pred_conf >= 0.50)

    rep_fp_count = 0
    combined_ghost_count = 0
    rep_eval_n = min(len(wisdm_test_records), 400)
    if rep_counter is not None:
        rep_counter.eval()
        step = max(1, len(wisdm_test_records) // rep_eval_n)
        rep_idxs = list(range(0, len(wisdm_test_records), step))[:rep_eval_n]
        for i in rep_idxs:
            st6 = wisdm_test_records[i]["stream"][0:6, :REP_WINDOW]
            if st6.shape[1] < REP_WINDOW:
                st6 = np.pad(st6, ((0, 0), (0, REP_WINDOW - st6.shape[1])), mode="constant")
            rep_pred, dens_sum, _ = predict_set_reps_unet(rep_counter, st6, device)
            if rep_pred > 0:
                rep_fp_count += 1
            if not is_watch_ghost_rejected(float(non_ex_prob[i]), rep_pred, dens_sum):
                combined_ghost_count += 1
    else:
        rep_idxs = []

    per_act: Dict[str, Dict[str, Any]] = {}
    by_act: Dict[str, List[int]] = defaultdict(list)
    for i, r in enumerate(wisdm_test_records):
        by_act[r["raw_activity"]].append(i)
    for act, idxs in sorted(by_act.items()):
        fp_raw_a = float(np.mean([raw_fp[i] for i in idxs]))
        fp_50_a = float(np.mean([ghost_050[i] for i in idxs]))
        top_wrong = Counter(classes[int(pred_idx[i])] for i in idxs if ghost_050[i]).most_common(2)
        per_act[act] = {
            "count": len(idxs),
            "raw_fp_rate": round(fp_raw_a, 4),
            "ghost_fp_rate_050": round(fp_50_a, 4),
            "top_false_classes": top_wrong,
        }

    return {
        "windows": len(wisdm_test_records),
        "subjects": len({r["subject"] for r in wisdm_test_records}),
        "raw_fp_rate": round(float(np.mean(raw_fp)), 4),
        "confident_ghost_fp_rate_050": round(float(np.mean(ghost_050)), 4),
        "non_exercise_acc": round(float(np.mean(~raw_fp)), 4),
        "repcounter_eval_windows": len(rep_idxs),
        "repcounter_rest_fp_rate": round(rep_fp_count / max(1, len(rep_idxs)), 4) if rep_idxs else None,
        "combined_watch_ghost_fp_rate": round(combined_ghost_count / max(1, len(rep_idxs)), 4) if rep_idxs else None,
        "per_activity": per_act,
    }


def evaluate_continuous_timelines(
    classifier: OpenExerciseClassifier,
    rep_counter: Optional[OpenRepCounter],
    classes: List[str],
    temperature: float,
    timelines: Sequence[ContinuousTimelineResult],
    device: torch.device,
    stride_frames: int = 50,
) -> Dict[str, Any]:
    """
    Sliding-window (3.2s window, 1.0s stride) set detection & multi-class classification benchmark
    plus continuous full-session rep counting MAE on unseen multi-set gym timelines.
    """
    win_streams: List[np.ndarray] = []
    win_true: List[str] = []
    rep_errs: List[int] = []

    for tl in timelines:
        st9 = tl.left_watch.canonical9
        T = st9.shape[1]
        for s in range(0, T - CLS_WINDOW + 1, stride_frames):
            win_streams.append(st9[:, s:s + CLS_WINDOW])
            ex_slice = tl.frame_exercise_id[s:s + CLS_WINDOW]
            c_ex = Counter(ex_slice)
            top_ex, top_n = c_ex.most_common(1)[0]
            if top_ex != "non_exercise" and (top_n / CLS_WINDOW) >= 0.60:
                win_true.append(top_ex)
            else:
                win_true.append("non_exercise")

        if rep_counter is not None:
            pred_reps, _, _ = predict_set_reps_unet(rep_counter, st9[0:6], device)
            rep_errs.append(abs(pred_reps - int(tl.metadata["total_reps"])))

    probs = _infer_classifier_probs_batch(classifier, win_streams, device, temperature, n_windows=1)
    pred_idx = probs.argmax(axis=1)
    pred_conf = probs.max(axis=1)
    pred_names = [classes[int(i)] for i in pred_idx]

    # Binary set-detection F1 (active set vs non_exercise)
    tp = sum(1 for yt, yp in zip(win_true, pred_names) if yt != "non_exercise" and yp != "non_exercise")
    fp = sum(1 for yt, yp in zip(win_true, pred_names) if yt == "non_exercise" and yp != "non_exercise")
    fn = sum(1 for yt, yp in zip(win_true, pred_names) if yt != "non_exercise" and yp == "non_exercise")
    det_prec = tp / max(1e-6, tp + fp)
    det_rec = tp / max(1e-6, tp + fn)
    det_f1 = (2.0 * det_prec * det_rec) / max(1e-6, det_prec + det_rec)

    present_classes = sorted(set(win_true))
    cls_f1s = [_f1_for_class(win_true, pred_names, c)[0] for c in present_classes]
    win_top1 = float(np.mean([yt == yp for yt, yp in zip(win_true, pred_names)]))

    non_set_idxs = [i for i, yt in enumerate(win_true) if yt == "non_exercise"]
    non_set_ghost_050 = float(
        np.mean([(pred_names[i] != "non_exercise" and pred_conf[i] >= 0.50) for i in non_set_idxs])
    ) if non_set_idxs else 0.0

    return {
        "n_timelines": len(timelines),
        "sliding_windows": len(win_true),
        "set_detection_f1": round(float(det_f1), 4),
        "set_detection_precision": round(float(det_prec), 4),
        "set_detection_recall": round(float(det_rec), 4),
        "window_multiclass_top1": round(win_top1, 4),
        "window_multiclass_macro_f1": round(float(np.mean(cls_f1s)), 4),
        "non_set_ghost_fp_rate_050": round(non_set_ghost_050, 4),
        "session_rep_mae": round(float(np.mean(rep_errs)), 3) if rep_errs else None,
    }


def evaluate_full_ab_suite(
    model_name: str,
    classifier: OpenExerciseClassifier,
    rep_counter: OpenRepCounter,
    classes: List[str],
    temperature: float,
    real_cls_test: List[dict],
    real_rep_test: List[dict],
    real_rest_test: List[np.ndarray],
    recgym_test: List[Dict[str, Any]],
    wisdm_test: List[Dict[str, Any]],
    test_timelines: Sequence[ContinuousTimelineResult],
    device: torch.device,
) -> Dict[str, Any]:
    """Runs all 4 A/B benchmarks identically for a candidate model (V3.1 or V4)."""
    classifier = classifier.to(device).eval()
    rep_counter = rep_counter.to(device).eval()

    cls_to_idx = {c: i for i, c in enumerate(classes)}
    non_ex_idx = len(classes) - 1
    remapped_real = [
        dict(x, label=(non_ex_idx if x["exercise"] == "non_exercise" else cls_to_idx[x["exercise"]]))
        for x in real_cls_test
    ]

    real_cls_m, _, _ = evaluate_classifier_sets(classifier, remapped_real, device, len(classes), temperature=temperature)
    real_rep_m = evaluate_repcounter_sets(rep_counter, real_rep_test, real_rest_test, device)
    recgym_m = evaluate_recgym_unseen(classifier, classes, temperature, recgym_test, device)
    wisdm_m = evaluate_wisdm_unseen(classifier, rep_counter, classes, temperature, wisdm_test, device)
    timeline_m = evaluate_continuous_timelines(classifier, rep_counter, classes, temperature, test_timelines, device)

    return {
        "model_name": model_name,
        "num_classes": len(classes),
        "temperature": float(temperature),
        "recofit_mmfit_unseen": {
            "classifier": real_cls_m,
            "rep_counter": real_rep_m,
        },
        "recgym_unseen": recgym_m,
        "wisdm_unseen": wisdm_m,
        "continuous_timelines_unseen": timeline_m,
    }
