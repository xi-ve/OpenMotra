#!/usr/bin/env python3
"""
V4 Hybrid Real + Public Datasets (RecGym + WISDM) + BiomechSim + Pose-to-IMU + Continuous Timeline
Training, A/B Benchmarking (V3.1 vs V4), and Candidate CoreML Export Pipeline.

Exports candidate V4 models into `ml-pipeline/models_v4/` and optionally promotes verified
packages to `Apps/SharedResources/Models/` ONLY when `--install-to-app` is passed AND all
promotion safety gates pass.

Combines:
  - 100% of real RecoFit + MM-Fit training split (strict 3-way subject-disjoint, zero test leakage)
  - Real UCI RecGym train subjects (`recgym_01..07`, wrist-only): `barbell_bench_press`,
    `dumbbell_bicep_curl`, `barbell_back_squat`, `leg_press`, `seated_leg_curl`,
    `hip_adductor_machine`, plus real gym cardio & Null hard negatives
  - Real UCI WISDM Smartwatch train subjects (35 unseen humans, 18 real smartwatch ADLs -> `non_exercise`)
  - BiomechSim V3.1 (72 humanized subjects) + V4 leg-machine sims + continuous-timeline transition
    hard negatives + Pose-to-IMU (`mediapipe33`, `coco17`, `smpl24`) augmented clips
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Tuple

import numpy as np
import torch

ML_ROOT = Path(__file__).resolve().parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.continuous_timeline import ContinuousTimelineResult, simulate_continuous_gym_session
from biomech_sim.dataset_builder import extract_active_crop, generate_parallel_sim_npz
from biomech_sim.kinematics import HumanizationConfig, simulate_exercise
from biomech_sim.pose_to_watch_imu import SUPPORTED_LAYOUTS, pose_sequence_to_watch_imu, sim_joints19_to_layout
from export.export_coreml_v2 import export_and_verify_coreml
from features import CLS_WINDOW, REP_WINDOW
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter
from train_real_models import (
    ClassifierDataset,
    build_classifier_splits,
    build_rep_splits,
    make_3way_subject_splits,
    select_device,
    train_classifier_v2,
    train_repcounter_v2,
)
from train_v3_hybrid import V3_CLASSES_35
from v4_benchmark import (
    TIMELINE_EXERCISE_PAIRS,
    build_unseen_test_timelines,
    evaluate_full_ab_suite,
    load_v4_npz_records,
)

MODEL_VERSION = "4.0-hybrid"

# 38 Exact OpenMotra Catalog Classes: V3.1's 34 strength classes + 3 real RecGym leg-machine lifts + non_exercise
V4_NEW_LEG_CLASSES: List[str] = [
    "leg_press",
    "seated_leg_curl",
    "hip_adductor_machine",
]
V4_CLASSES_38: List[str] = list(V3_CLASSES_35[:-1]) + V4_NEW_LEG_CLASSES + ["non_exercise"]

LEG_SIM_CLASS_MAP: Dict[str, str] = {c: c for c in V4_NEW_LEG_CLASSES}


class V4BalancedClassifierDataset(ClassifierDataset):
    """
    Domain-balanced dynamic full-stream classifier dataset with epoch-level pool resampling.

    Rotates cleanly through large negative pools (WISDM 18 ADLs, RecGym cardio/Null, continuous
    timeline transitions) every epoch while keeping RecoFit + MM-Fit + gym lifts balanced and
    delegating window extraction & augmentation (with gravity_drop_p=0.15) to `ClassifierDataset`.
    """

    def __init__(
        self,
        fixed_entries: List[Tuple[np.ndarray, int]],
        dynamic_pools: List[Tuple[List[Tuple[np.ndarray, int]], int]],
        seed: int = 42,
        gravity_drop_p: float = 0.15,
    ) -> None:
        self.fixed_entries = fixed_entries
        self.dynamic_pools = dynamic_pools
        super().__init__([], augment=True, seed=seed, gravity_drop_p=gravity_drop_p)
        self.resample_epoch(0)

    def resample_epoch(self, epoch: int) -> None:
        ep_rng = np.random.default_rng(10007 + epoch * 97)
        sampled = list(self.fixed_entries)
        for pool, quota in self.dynamic_pools:
            if not pool or quota <= 0:
                continue
            n_p = len(pool)
            idxs = ep_rng.choice(n_p, size=quota, replace=(quota > n_p))
            for idx in idxs:
                sampled.append(pool[int(idx)])
        self.entries = sampled


@dataclass
class V4DatasetBundle:
    r_cls_test: List[dict]
    v4_cls_test_real: List[dict]
    r_rep_val: List[dict]
    r_rest_val: List[np.ndarray]
    r_rep_test: List[dict]
    r_rest_test: List[np.ndarray]
    rg_test: List[Dict[str, Any]]
    wi_test: List[Dict[str, Any]]
    test_timelines: List[ContinuousTimelineResult]
    v4_dataset: V4BalancedClassifierDataset
    combined_val: List[dict]
    val_breakdown: Dict[str, int]
    v4_rep_tr: List[Tuple[np.ndarray, np.ndarray]]
    v4_neg_tr: np.ndarray
    real_rep_neg_count: int


def build_pose_to_imu_augmented_clips(
    cls_to_idx: Dict[str, int],
    n_clips_per_layout: int = 24,
    seed: int = 4400,
) -> List[Tuple[np.ndarray, int]]:
    """
    Generates realistic 3D pose-to-Watch-IMU augmented training clips across `mediapipe33`,
    `coco17`, and `smpl24` layouts (25 Hz source pose -> 50 Hz canonical Watch IMU).
    """
    rng = np.random.default_rng(seed)
    target_exercises = [
        "dumbbell_bicep_curl", "barbell_bench_press", "overhead_press", "lateral_raise",
        "barbell_row", "barbell_back_squat", "preacher_curl", "tricep_pushdown",
        "machine_chest_press", "cable_v_handle_seated_row", "face_pull", "hammer_curl",
    ]
    clips: List[Tuple[np.ndarray, int]] = []
    for l_idx, layout in enumerate(SUPPORTED_LAYOUTS):
        for k in range(n_clips_per_layout):
            ex_id = target_exercises[k % len(target_exercises)]
            sim = simulate_exercise(HumanizationConfig(
                exercise_id=ex_id,
                reps=int(rng.integers(5, 9)),
                tempo_s=float(rng.uniform(1.8, 3.2)),
                seed=seed + l_idx * 500 + k,
            ))
            # Subsample 50 Hz 3D joints to 25 Hz (simulating real camera pose FPS) and map into layout
            J = sim_joints19_to_layout(sim.joints[::2], layout, include_hand_landmarks=False)
            side = "left" if (k % 2 == 0) else "right"
            res = pose_sequence_to_watch_imu(
                J,
                layout=layout,
                fps=25.0,
                side=side,
                is_crown_left=(side == "right"),
                humanize=True,
                seed=seed + l_idx * 500 + k + 7,
            )
            st = extract_active_crop(res.canonical9, sim.active_mask[:res.canonical9.shape[1]])
            if st.shape[1] >= CLS_WINDOW and np.all(np.isfinite(st)):
                clips.append((st.astype(np.float32), cls_to_idx[ex_id]))
    return clips


def build_timeline_train_negatives(
    n_timelines: int = 28,
    base_seed: int = 1000,
) -> Tuple[List[np.ndarray], List[np.ndarray]]:
    """
    Extracts continuous-timeline non-set transition / walk / adjust / rest hard-negative windows
    (strictly train-only seeds `1000..1027`, zero overlap with unseen test seeds `9000..9011`!).
    Returns `(cls_neg_streams, rep_neg_streams_6x256)`.
    """
    cls_negs: List[np.ndarray] = []
    rep_negs: List[np.ndarray] = []
    for i in range(n_timelines):
        pair = TIMELINE_EXERCISE_PAIRS[i % len(TIMELINE_EXERCISE_PAIRS)]
        tl = simulate_continuous_gym_session(
            exercises=pair,
            sets_per_exercise=1,
            reps_range=(5, 7),
            rest_duration_s=(4.0, 6.0),
            walk_duration_s=3.5,
            adjust_duration_s=3.0,
            include_drop_set=False,
            seed=base_seed + i,
        )
        st9 = tl.left_watch.canonical9
        for seg in tl.segments:
            if seg.exercise_id != "non_exercise":
                continue
            seg_st = st9[:, seg.start_frame:seg.end_frame]
            if seg_st.shape[1] >= CLS_WINDOW and np.all(np.isfinite(seg_st)):
                cls_negs.append(seg_st.astype(np.float32))
            if seg_st.shape[1] >= REP_WINDOW and np.all(np.isfinite(seg_st)) and seg.phase == "rest_phone":
                s6 = seg_st[0:6, :REP_WINDOW].astype(np.float32)
                if float(np.std(s6[0:3])) <= 0.08 and float(np.std(s6[3:6])) <= 0.15:
                    rep_negs.append(s6)
        # Also harvest transition-straddling boundary windows (half transition + half walk/rest)
        for seg in tl.segments:
            if seg.phase == "transition":
                center = (seg.start_frame + seg.end_frame) // 2
                s0 = max(0, center - CLS_WINDOW // 2)
                s1 = s0 + CLS_WINDOW
                if s1 <= st9.shape[1]:
                    ex_slice = tl.frame_exercise_id[s0:s1]
                    if sum(1 for x in ex_slice if x == "non_exercise") >= int(0.70 * CLS_WINDOW):
                        cls_negs.append(st9[:, s0:s1].astype(np.float32))
    return cls_negs, rep_negs


def _load_v3_baseline(artifacts_dir: Path) -> Tuple[OpenExerciseClassifier, OpenRepCounter, List[str], float]:
    cls_blob = torch.load(artifacts_dir / "classifier_v3.pt", map_location="cpu", weights_only=True)
    rep_blob = torch.load(artifacts_dir / "repcounter_v3.pt", map_location="cpu", weights_only=True)
    classes = list(cls_blob["classes"])
    temp = float(cls_blob.get("temperature", 1.0))

    cls_m = OpenExerciseClassifier(num_classes=len(classes), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0)
    cls_m.load_state_dict(cls_blob["state_dict"])
    cls_m.eval()

    rep_m = OpenRepCounter(in_channels=8)
    rep_m.load_state_dict(rep_blob["state_dict"])
    rep_m.eval()
    return cls_m, rep_m, classes, temp


def _inspect_app_v3_coreml_metadata(app_models_dir: Path) -> Dict[str, Any]:
    """Read-only inspection of current deployed V3.1 CoreML package metadata."""
    pkg = app_models_dir / "OpenExerciseClassifier.mlpackage"
    if not pkg.exists():
        return {"present": False}
    try:
        import coremltools as ct
        m = ct.models.MLModel(str(pkg))
        udm = dict(m.user_defined_metadata)
        cls_list = json.loads(udm.get("class_labels", "[]"))
        return {
            "present": True,
            "model_version": udm.get("model_version"),
            "num_classes": len(cls_list),
            "calibrated_temperature": udm.get("calibrated_temperature"),
        }
    except Exception as exc:
        return {"present": True, "inspect_error": str(exc)}


def _load_eval_splits(args: argparse.Namespace) -> Dict[str, Any]:
    """Loads RecoFit + MM-Fit, RecGym, WISDM splits and unseen continuous test timelines."""
    real_cache = np.load(args.real_npz, allow_pickle=True)
    real_classes = [str(c) for c in real_cache["classes"]]
    train_s, val_s, test_s = make_3way_subject_splits(real_cache["subjects"], seed=42)
    r_cls_tr, r_cls_val, r_cls_test = build_classifier_splits(real_cache, train_s, val_s, test_s, real_classes)
    r_rep_tr, r_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test = build_rep_splits(
        real_cache, train_s, val_s, test_s
    )

    rg_train = load_v4_npz_records(args.recgym_npz, split_filter="train")
    rg_val = load_v4_npz_records(args.recgym_npz, split_filter="val")
    rg_test = load_v4_npz_records(args.recgym_npz, split_filter="test")

    wi_train = load_v4_npz_records(args.wisdm_npz, split_filter="train") if args.wisdm_npz.exists() else []
    wi_val = load_v4_npz_records(args.wisdm_npz, split_filter="val") if args.wisdm_npz.exists() else []
    wi_test = load_v4_npz_records(args.wisdm_npz, split_filter="test") if args.wisdm_npz.exists() else []

    print(
        f"[Data] RecoFit+MM-Fit test={len(r_cls_test)} | RecGym tr/va/te={len(rg_train)}/{len(rg_val)}/{len(rg_test)} "
        f"| WISDM tr/va/te={len(wi_train)}/{len(wi_val)}/{len(wi_test)}",
        flush=True,
    )
    return {
        "real_classes": real_classes,
        "r_cls_tr": r_cls_tr,
        "r_cls_val": r_cls_val,
        "r_cls_test": r_cls_test,
        "r_rep_tr": r_rep_tr,
        "r_neg_tr": r_neg_tr,
        "r_rep_val": r_rep_val,
        "r_rest_val": r_rest_val,
        "r_rep_test": r_rep_test,
        "r_rest_test": r_rest_test,
        "rg_train": rg_train,
        "rg_val": rg_val,
        "rg_test": rg_test,
        "wi_train": wi_train,
        "wi_val": wi_val,
        "wi_test": wi_test,
        "test_timelines": build_unseen_test_timelines(n_timelines=12, base_seed=9000),
    }


def build_v4_datasets(args: argparse.Namespace, splits: Dict[str, Any]) -> V4DatasetBundle:
    """Assembles domain-balanced V4 classifier & rep-counter training/validation datasets."""
    if not (args.reuse_sim and args.sim_leg_npz.exists()):
        generate_parallel_sim_npz(
            n_subjects=40,
            activity_ids=V4_NEW_LEG_CLASSES,
            out_npz=args.sim_leg_npz,
            class_map=LEG_SIM_CLASS_MAP,
            sets_per_ex=2,
            seed=2041,
            subj_prefix="simv4leg",
            wide_randomization=True,
        )

    real_classes: List[str] = splits["real_classes"]
    cls_to_idx = {c: i for i, c in enumerate(V4_CLASSES_38)}
    real_non_idx = len(real_classes) - 1
    v4_non_idx = len(V4_CLASSES_38) - 1
    real_set = set(real_classes)
    v3_new_classes = [c for c in V3_CLASSES_35 if c not in real_set]

    def remap_real(old_lbl: int) -> int:
        return v4_non_idx if old_lbl == real_non_idx else cls_to_idx[real_classes[old_lbl]]

    fixed_entries: List[Tuple[np.ndarray, int]] = []
    real_neg_pool: List[Tuple[np.ndarray, int]] = []
    for st, old_lbl in splits["r_cls_tr"]:
        nl = remap_real(old_lbl)
        if nl == v4_non_idx:
            real_neg_pool.append((st, nl))
        else:
            fixed_entries.append((st, nl))

    # BiomechSim V3.1 17 gym classes (strictly train subjects)
    sz = np.load(args.sim_v3_npz, allow_pickle=True)
    s_streams, s_targets, s_masks = sz["streams"], sz["targets5"], sz["active_masks"]
    s_subjs = [str(x) for x in sz["subjects"]]
    s_v3cls = [str(x) for x in sz["v3_classes"]]
    s_negs = sz["is_negs"]
    uniq_s = sorted(set(s_subjs))
    sim_test_s = set(uniq_s[:max(6, len(uniq_s) // 10)])
    sim_val_s = set(uniq_s[max(6, len(uniq_s) // 10):max(12, len(uniq_s) // 5)])
    sim_train_s = set(uniq_s) - sim_test_s - sim_val_s

    sim_cap: Counter = Counter()
    sim_neg_pool: List[Tuple[np.ndarray, int]] = []
    v4_val_sim_new: List[dict] = []
    for i in range(len(s_streams)):
        subj, vc = s_subjs[i], s_v3cls[i]
        if not vc or vc not in cls_to_idx:
            continue
        lbl = cls_to_idx[vc]
        is_neg, is_new = bool(s_negs[i]), (vc in v3_new_classes)
        st = extract_active_crop(s_streams[i], s_masks[i])
        if subj in sim_train_s:
            if is_neg:
                sim_neg_pool.append((st, v4_non_idx))
            elif sim_cap[vc] < (220 if is_new else 40):
                fixed_entries.append((st, lbl))
                sim_cap[vc] += 1
        elif subj in sim_val_s and is_new:
            v4_val_sim_new.append({"stream": st, "label": lbl, "dataset": "sim", "exercise": vc})

    # BiomechSim V4 leg-machine classes (with real unit gravity ||g||=1.0)
    slz = np.load(args.sim_leg_npz, allow_pickle=True)
    sl_streams, sl_masks = slz["streams"], slz["active_masks"]
    sl_subjs = [str(x) for x in slz["subjects"]]
    sl_cls = [str(x) for x in slz["v3_classes"]]
    sl_val_s = set(sorted(set(sl_subjs))[:4])
    sl_train_s = set(sl_subjs) - sl_val_s
    leg_sim_cap: Counter = Counter()
    for i in range(len(sl_streams)):
        vc = sl_cls[i]
        if vc not in cls_to_idx:
            continue
        st = extract_active_crop(sl_streams[i], sl_masks[i])
        if sl_subjs[i] in sl_train_s and leg_sim_cap[vc] < 130:
            fixed_entries.append((st, cls_to_idx[vc]))
            leg_sim_cap[vc] += 1
        elif sl_subjs[i] in sl_val_s:
            v4_val_sim_new.append({"stream": st, "label": cls_to_idx[vc], "dataset": "sim_leg", "exercise": vc})

    pose_clips = build_pose_to_imu_augmented_clips(cls_to_idx, n_clips_per_layout=24, seed=4400)
    fixed_entries.extend(pose_clips)
    print(f"[V4 Pose-to-IMU] Added {len(pose_clips)} augmented 3D pose-to-Watch clips (mediapipe33/coco17/smpl24)", flush=True)

    # Real RecGym train active lifts + dynamic cardio/Null negative pools
    rg_active_by_cls: Dict[str, List[np.ndarray]] = defaultdict(list)
    rg_cardio_neg_pool: List[Tuple[np.ndarray, int]] = []
    rg_null_neg_pool: List[Tuple[np.ndarray, int]] = []
    for r in splits["rg_train"]:
        ex = r["exercise_id"]
        if ex == "non_exercise":
            (rg_null_neg_pool if r["raw_activity"] == "Null" else rg_cardio_neg_pool).append((r["stream"], v4_non_idx))
        elif ex in cls_to_idx:
            rg_active_by_cls[ex].append(r["stream"])

    for ex, st_list in sorted(rg_active_by_cls.items()):
        quota = 260 if ex in V4_NEW_LEG_CLASSES else 160
        lbl = cls_to_idx[ex]
        for k in range(quota):
            fixed_entries.append((st_list[k % len(st_list)], lbl))

    wisdm_by_act: Dict[str, List[Tuple[np.ndarray, int]]] = defaultdict(list)
    for r in splits["wi_train"]:
        wisdm_by_act[r["raw_activity"]].append((r["stream"], v4_non_idx))

    tl_cls_negs, tl_rep_negs = build_timeline_train_negatives(n_timelines=28, base_seed=1000)
    tl_neg_pool = [(st, v4_non_idx) for st in tl_cls_negs]

    dynamic_pools: List[Tuple[List[Tuple[np.ndarray, int]], int]] = [
        (real_neg_pool, 950),
        (rg_cardio_neg_pool, 260),
        (rg_null_neg_pool, 180),
        (sim_neg_pool, 240),
        (tl_neg_pool, 240),
    ] + [(wisdm_by_act[act], 52) for act in sorted(wisdm_by_act)]

    rng = np.random.default_rng(42)
    v4_val_real = [dict(x, label=remap_real(x["label"])) for x in splits["r_cls_val"]]
    v4_val_rg = [
        {"stream": r["stream"], "label": cls_to_idx[r["exercise_id"]], "dataset": "recgym", "exercise": r["exercise_id"]}
        for r in splits["rg_val"] if r["exercise_id"] in cls_to_idx
    ]
    wi_val = splits["wi_val"]
    wi_val_pick = [
        {"stream": wi_val[i]["stream"], "label": v4_non_idx, "dataset": "wisdm", "exercise": "non_exercise"}
        for i in rng.choice(len(wi_val), size=min(180, len(wi_val)), replace=False)
    ] if wi_val else []
    sim_val_pick = [
        v4_val_sim_new[i]
        for i in rng.choice(len(v4_val_sim_new), size=min(180, len(v4_val_sim_new)), replace=False)
    ] if v4_val_sim_new else []
    combined_val = v4_val_real + v4_val_rg[:220] + wi_val_pick + sim_val_pick

    # Hybrid RepCounter splits (active + strictly non-periodic quiet rest negatives)
    s_rep_tr: List[Tuple[np.ndarray, np.ndarray]] = []
    s_neg_tr: List[np.ndarray] = []
    for i in range(len(s_streams)):
        if s_subjs[i] not in sim_train_s:
            continue
        st, t5 = s_streams[i].astype(np.float32), s_targets[i].astype(np.float32)
        if bool(s_negs[i]):
            if st.shape[1] >= REP_WINDOW:
                s_neg_tr.extend([st[0:6, :REP_WINDOW], st[0:6, -REP_WINDOW:]])
        else:
            s_rep_tr.append((st[0:6], t5))

    sim_rep_pick = [s_rep_tr[i] for i in rng.choice(len(s_rep_tr), size=min(2200, len(s_rep_tr)), replace=False)]
    r_neg_tr = splits["r_neg_tr"]
    neg_blocks = [r_neg_tr]
    if s_neg_tr:
        arr_s = np.stack(s_neg_tr, axis=0)
        neg_blocks.append(arr_s[rng.choice(len(arr_s), size=min(750, len(arr_s)), replace=False)])
    wi_rep_negs = [
        r["stream"][0:6, :REP_WINDOW].astype(np.float32)
        for r in splits["wi_train"]
        if r["raw_activity"] in ("D", "E")
        and r["stream"].shape[1] >= REP_WINDOW
        and float(np.std(r["stream"][0:3, :REP_WINDOW])) <= 0.08
        and float(np.std(r["stream"][3:6, :REP_WINDOW])) <= 0.15
    ]
    if wi_rep_negs:
        arr_w = np.stack(wi_rep_negs, axis=0)
        neg_blocks.append(arr_w[rng.choice(len(arr_w), size=min(200, len(arr_w)), replace=False)])
    if tl_rep_negs:
        arr_t = np.stack(tl_rep_negs, axis=0)
        neg_blocks.append(arr_t[rng.choice(len(arr_t), size=min(100, len(arr_t)), replace=False)])

    return V4DatasetBundle(
        r_cls_test=splits["r_cls_test"],
        v4_cls_test_real=[dict(x, label=remap_real(x["label"])) for x in splits["r_cls_test"]],
        r_rep_val=splits["r_rep_val"],
        r_rest_val=splits["r_rest_val"],
        r_rep_test=splits["r_rep_test"],
        r_rest_test=splits["r_rest_test"],
        rg_test=splits["rg_test"],
        wi_test=splits["wi_test"],
        test_timelines=splits["test_timelines"],
        v4_dataset=V4BalancedClassifierDataset(fixed_entries, dynamic_pools, seed=42, gravity_drop_p=0.15),
        combined_val=combined_val,
        val_breakdown={
            "real": len(v4_val_real),
            "recgym": min(220, len(v4_val_rg)),
            "wisdm": len(wi_val_pick),
            "sim": len(sim_val_pick),
        },
        v4_rep_tr=list(splits["r_rep_tr"]) + sim_rep_pick,
        v4_neg_tr=np.concatenate(neg_blocks, axis=0),
        real_rep_neg_count=len(r_neg_tr),
    )


def train_v4_models(
    args: argparse.Namespace,
    bundle: V4DatasetBundle,
    device: torch.device,
) -> Tuple[OpenExerciseClassifier, float, Dict[str, Any], OpenRepCounter, Dict[str, Any]]:
    """Trains (or reloads) the V4 38-class classifier and hybrid rep counter via shared trainers."""
    cls_ckpt = args.out / "classifier_v4.pt"
    if args.reuse_cls and cls_ckpt.exists():
        print(f"\n[Classifier V{MODEL_VERSION}] Reusing trained checkpoint {cls_ckpt}", flush=True)
        cblob = torch.load(cls_ckpt, map_location="cpu", weights_only=True)
        v4_cls = OpenExerciseClassifier(
            num_classes=len(V4_CLASSES_38), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0
        )
        v4_cls.load_state_dict(cblob["state_dict"])
        v4_cls.eval()
        v4_temp = float(cblob["temperature"])
        v4_cls_train_info: Dict[str, Any] = {"reused_checkpoint": str(cls_ckpt), "calibrated_temperature": v4_temp}
    else:
        vb = bundle.val_breakdown
        print(
            f"\n[Classifier V{MODEL_VERSION}] {len(bundle.v4_dataset):,} train crops/ep | val={len(bundle.combined_val)} "
            f"(real={vb['real']}, recgym={vb['recgym']}, wisdm={vb['wisdm']}, sim={vb['sim']})",
            flush=True,
        )
        v4_cls, v4_temp, v4_cls_train_info = train_classifier_v2(
            [],
            bundle.combined_val,
            bundle.v4_cls_test_real,
            V4_CLASSES_38,
            epochs=args.cls_epochs,
            device=device,
            dataset=bundle.v4_dataset,
            val_score_fn=lambda m: 0.50 * m["macro_f1"] + 0.35 * m["top1"] + 0.15 * m["non_exercise_rejection_acc"],
            lr=1.5e-3,
            eval_every=4,
            log_tag="Classifier V4",
        )
        torch.save({
            "model_version": MODEL_VERSION,
            "state_dict": v4_cls.state_dict(),
            "temperature": float(v4_temp),
            "classes": V4_CLASSES_38,
        }, cls_ckpt)

    print(
        f"\n[RepCounter V{MODEL_VERSION}] {len(bundle.v4_rep_tr):,} active + {len(bundle.v4_neg_tr):,} neg "
        f"(real={bundle.real_rep_neg_count}, sim<=750, wisdm_quiet<=200, timeline_quiet<=100)...",
        flush=True,
    )
    v4_rep, v4_rep_train_info = train_repcounter_v2(
        bundle.v4_rep_tr,
        bundle.v4_neg_tr,
        bundle.r_rep_val,
        bundle.r_rest_val,
        bundle.r_rep_test,
        bundle.r_rest_test,
        epochs=args.rep_epochs,
        device=device,
    )
    torch.save({
        "model_version": MODEL_VERSION,
        "state_dict": v4_rep.state_dict(),
    }, args.out / "repcounter_v4.pt")
    return v4_cls, v4_temp, v4_cls_train_info, v4_rep, v4_rep_train_info


def _install_verified_packages_to_app(src_dir: Path, app_models_dir: Path) -> None:
    app_models_dir.mkdir(parents=True, exist_ok=True)
    for pkg_name in ("OpenExerciseClassifier.mlpackage", "OpenRepCounter.mlpackage"):
        src_pkg = src_dir / pkg_name
        dst_pkg = app_models_dir / pkg_name
        if dst_pkg.exists():
            shutil.rmtree(dst_pkg)
        shutil.copytree(src_pkg, dst_pkg)
    print(f"Installed verified V{MODEL_VERSION} CoreML packages -> {app_models_dir}", flush=True)


def evaluate_and_export_v4(
    args: argparse.Namespace,
    bundle: V4DatasetBundle,
    v3_bench: Dict[str, Any],
    app_meta: Dict[str, Any],
    v4_cls: OpenExerciseClassifier,
    v4_temp: float,
    v4_cls_train_info: Dict[str, Any],
    v4_rep: OpenRepCounter,
    v4_rep_train_info: Dict[str, Any],
    device: torch.device,
) -> None:
    """Runs A/B benchmarks, exports CoreML packages, evaluates safety gates, and optionally promotes."""
    v4_bench = evaluate_full_ab_suite(
        model_name="V4.0-hybrid",
        classifier=v4_cls,
        rep_counter=v4_rep,
        classes=V4_CLASSES_38,
        temperature=v4_temp,
        real_cls_test=bundle.r_cls_test,
        real_rep_test=bundle.r_rep_test,
        real_rest_test=bundle.r_rest_test,
        recgym_test=bundle.rg_test,
        wisdm_test=bundle.wi_test,
        test_timelines=bundle.test_timelines,
        device=device,
    )

    export_info = export_and_verify_coreml(
        classifier=v4_cls.cpu().eval(),
        temperature=v4_temp,
        rep_counter=v4_rep.cpu().eval(),
        classes=V4_CLASSES_38,
        test_cls_sets=bundle.v4_cls_test_real,
        test_rep_sets=bundle.r_rep_test,
        test_rest=bundle.r_rest_test,
        out_dir=args.out,
        app_models_dir=None,
        model_version=MODEL_VERSION,
        cls_description=(
            f"OpenMotra V4.0 {len(V4_CLASSES_38)}-class wrist-IMU CosFace classifier + 64-D embedding "
            f"(12-ch, 3.2s, hybrid RecoFit + MM-Fit + RecGym + WISDM + BiomechSim V4)"
        ),
        rep_description=(
            "OpenMotra V4.0 1D GroupNorm U-Net wrist-IMU density-integral & peak rep counter "
            "(8-ch, 5.12s, hybrid RecoFit + MM-Fit + WISDM + BiomechSim V4)"
        ),
        training_data="RecoFit (CDLA-Permissive-2.0) + MM-Fit (MIT) + RecGym (MIT) + WISDM (UCI) + BiomechSim V4",
    )

    v3_real_top1 = v3_bench["recofit_mmfit_unseen"]["classifier"]["top1"]
    v4_real_top1 = v4_bench["recofit_mmfit_unseen"]["classifier"]["top1"]
    v4_mm_mae = v4_bench["recofit_mmfit_unseen"]["rep_counter"]["per_dataset"]["mmfit"]["mae"]
    v3_wisdm_fp = v3_bench["wisdm_unseen"].get("confident_ghost_fp_rate_050")
    v4_wisdm_fp = v4_bench["wisdm_unseen"].get("confident_ghost_fp_rate_050")
    v3_rg_f1 = v3_bench["recgym_unseen"]["shared_3_macro_f1"]
    v4_rg_f1 = v4_bench["recgym_unseen"]["shared_3_macro_f1"]
    coreml_p = export_info["coreml_fp16_parity_on_real_test"]

    gate_checks = {
        "real_top1_ge_093": bool(v4_real_top1 >= 0.93),
        "real_top1_no_material_regression": bool(v4_real_top1 >= v3_real_top1 - 0.015),
        "mmfit_rep_mae_le_058": bool(v4_mm_mae <= 0.58),
        "recgym_shared_f1_improved": bool(v4_rg_f1 > v3_rg_f1),
        "wisdm_ghost_fp_improved": bool(
            v4_wisdm_fp is not None and v3_wisdm_fp is not None and v4_wisdm_fp < v3_wisdm_fp
        ),
        "coreml_zero_nans": bool(
            coreml_p["cls_nans"] == 0 and coreml_p["rep_nans"] == 0 and coreml_p["cls_zero_input_finite"]
        ),
    }
    passes_gate = all(gate_checks.values())
    promoted = False
    if args.install_to_app:
        if passes_gate:
            _install_verified_packages_to_app(args.out, ML_ROOT.parent / "Apps" / "SharedResources" / "Models")
            promoted = True
        else:
            print(f"[V4 Safety Gate] Refusing --install-to-app because safety gate failed: {gate_checks}", flush=True)

    metadata = {
        "model_version": MODEL_VERSION,
        "num_classes": len(V4_CLASSES_38),
        "classes": V4_CLASSES_38,
        "new_v4_leg_classes": V4_NEW_LEG_CLASSES,
        "calibrated_temperature": float(v4_temp),
        "classifier_mlpackage": "OpenExerciseClassifier.mlpackage",
        "repcounter_mlpackage": "OpenRepCounter.mlpackage",
        "classifier_mlpackage_kb": export_info["classifier_mlpackage_kb"],
        "repcounter_mlpackage_kb": export_info["repcounter_mlpackage_kb"],
        "combined_mlpackage_kb": export_info["combined_mlpackage_kb"],
        "passes_safety_gate": passes_gate,
        "safety_gate_checks": gate_checks,
        "promoted_to_app": promoted,
    }
    (args.out / "v4_metadata.json").write_text(json.dumps(metadata, indent=2), encoding="utf-8")

    benchmark_report = {
        "model_version": MODEL_VERSION,
        "device": str(device),
        "deployed_app_v3_metadata": app_meta,
        "v3_baseline": v3_bench,
        "v4_candidate": v4_bench,
        "v4_classifier_training": v4_cls_train_info,
        "v4_repcounter_training": v4_rep_train_info,
        "export": export_info,
        "passes_safety_gate": passes_gate,
        "safety_gate_checks": gate_checks,
        "promoted_to_app": promoted,
    }
    rep_path = args.out / "v4_benchmark_report.json"
    rep_path.write_text(json.dumps(benchmark_report, indent=2), encoding="utf-8")
    print(f"\n=== V4 SAFETY GATE PASS={passes_gate} PROMOTED={promoted} {gate_checks} ===", flush=True)
    print(f"=== V4 BENCHMARK & CANDIDATE EXPORT COMPLETE -> {rep_path} ===", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Train & A/B benchmark OpenMotra V4 Hybrid vs V3.1")
    parser.add_argument("--cls-epochs", type=int, default=32)
    parser.add_argument("--rep-epochs", type=int, default=24)
    parser.add_argument("--real-npz", type=Path, default=ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz")
    parser.add_argument("--sim-v3-npz", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v3.npz")
    parser.add_argument("--sim-leg-npz", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v4_legs.npz")
    parser.add_argument("--recgym-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "recgym_v4.npz")
    parser.add_argument("--wisdm-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "wisdm_watch_v4.npz")
    parser.add_argument("--out", type=Path, default=ML_ROOT / "models_v4")
    parser.add_argument("--benchmark-v3-only", action="store_true")
    parser.add_argument("--reuse-sim", action="store_true")
    parser.add_argument("--reuse-cls", action="store_true")
    parser.add_argument("--install-to-app", action="store_true", help="Promote verified CoreML packages to app if gate passes")
    args = parser.parse_args()

    device = select_device()
    args.out.mkdir(parents=True, exist_ok=True)
    print(f"[V{MODEL_VERSION}] Device={device} | Classes={len(V4_CLASSES_38)} | Output={args.out}", flush=True)

    splits = _load_eval_splits(args)

    v3_cls, v3_rep, v3_classes, v3_temp = _load_v3_baseline(ML_ROOT / "artifacts")
    app_meta = _inspect_app_v3_coreml_metadata(ML_ROOT.parent / "Apps" / "SharedResources" / "Models")
    print(f"[Baseline V3.1] Deployed App CoreML metadata: {app_meta}", flush=True)
    v3_bench = evaluate_full_ab_suite(
        model_name="V3.1-hybrid",
        classifier=v3_cls,
        rep_counter=v3_rep,
        classes=v3_classes,
        temperature=v3_temp,
        real_cls_test=splits["r_cls_test"],
        real_rep_test=splits["r_rep_test"],
        real_rest_test=splits["r_rest_test"],
        recgym_test=splits["rg_test"],
        wisdm_test=splits["wi_test"],
        test_timelines=splits["test_timelines"],
        device=device,
    )
    print(
        f"[V3.1 Baseline] RecoFit+MM-Fit top1={v3_bench['recofit_mmfit_unseen']['classifier']['top1']:.4f} "
        f"mmfit_MAE={v3_bench['recofit_mmfit_unseen']['rep_counter']['per_dataset']['mmfit']['mae']:.3f} | "
        f"RecGym shared_top1={v3_bench['recgym_unseen']['shared_3_top1']:.4f} "
        f"shared_F1={v3_bench['recgym_unseen']['shared_3_macro_f1']:.4f} "
        f"neg_ghost50={v3_bench['recgym_unseen']['neg_ghost_fp_rate_050']:.4f} | "
        f"WISDM ghost50={v3_bench['wisdm_unseen'].get('confident_ghost_fp_rate_050')} | "
        f"Timelines detF1={v3_bench['continuous_timelines_unseen']['set_detection_f1']:.4f} "
        f"clsF1={v3_bench['continuous_timelines_unseen']['window_multiclass_macro_f1']:.4f}",
        flush=True,
    )
    if args.benchmark_v3_only:
        (args.out / "v3_baseline_benchmark.json").write_text(json.dumps(v3_bench, indent=2), encoding="utf-8")
        return

    bundle = build_v4_datasets(args, splits)
    v4_cls, v4_temp, v4_cls_train_info, v4_rep, v4_rep_train_info = train_v4_models(args, bundle, device)
    evaluate_and_export_v4(
        args, bundle, v3_bench, app_meta, v4_cls, v4_temp, v4_cls_train_info, v4_rep, v4_rep_train_info, device
    )


if __name__ == "__main__":
    main()
