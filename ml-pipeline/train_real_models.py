#!/usr/bin/env python3
"""
V2 Thermos-Hardened M4 MPS Training & CoreML/ONNX Export Pipeline for OpenMotra.

Trained 100% on real human wrist-IMU data from:
  - Microsoft RecoFit (CDLA-Permissive-2.0): 94 subjects, dual arms, 75 exact labels
  - MM-Fit (MIT License): 21 workouts, official Strömbäck et al. subject-disjoint split

Key V2 Upgrades:
  - Strict 3-way subject-disjoint Train / Val / Unseen-Test split (zero leakage!)
  - OpenExerciseClassifier V2: 12-ch (userAccel, gyro, gravity, |a|, |g|, a_vert), L=160 (3.2 s),
    Multi-Scale Stem + SE-ResTCN + Mean/Std/Max Stats Pooling + Sub-Center CosFace (K=2) +
    18 pure real classes (17 lifts + non_exercise), temperature calibrated on Val, EMA weights.
  - OpenRepCounter V2: 8-ch (userAccel, gyro, |a|, |g|), L=256 (5.12 s), 1D Multi-Scale U-Net
    outputting [sin, cos, peak_prob, rep_density, active_prob], trained with full 360-deg SO(3)
    rotation + tempo warping (0.6x-1.65x) + rest-splicing + CenterNet Gaussian Focal BCE +
    Full/Sub-Window Density-Map Integral Count Loss, stitched with 50% overlap Hann weighting.
  - CoreML watchOS 10+ FP16 internal / FP32 I/O export with real unseen-test parity assertions.
"""

from __future__ import annotations

import argparse
import copy
import json
import math
import time
from collections import Counter
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset

from export.export_coreml_v2 import export_and_verify_coreml
from features import (
    CLS_WINDOW,
    HANN_W,
    MMFIT_TEST_WORKOUTS,
    MMFIT_TRAIN_WORKOUTS,
    MMFIT_VAL_WORKOUTS,
    REP_WINDOW,
    build_rep_window_slices,
    count_reps_from_stitched,
    extract_set_windows_for_cls,
    stitch_rep_predictions,
    stream6_to_rep8,
    stream9_to_cls12,
)
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter


def select_device() -> torch.device:
    if torch.backends.mps.is_available():
        return torch.device("mps")
    if torch.cuda.is_available():
        return torch.device("cuda")
    return torch.device("cpu")


def make_3way_subject_splits(subjects: np.ndarray, seed: int = 42) -> Tuple[set, set, set]:
    recofit_subjs = sorted({str(s) for s in subjects if str(s).startswith("recofit_")})
    rng = np.random.default_rng(seed)
    perm = rng.permutation(recofit_subjs).tolist()
    n_r = len(perm)
    n_test = max(8, int(round(n_r * 0.16)))
    n_val = max(8, int(round(n_r * 0.14)))

    test_s = set(perm[:n_test]) | MMFIT_TEST_WORKOUTS
    val_s = set(perm[n_test:n_test + n_val]) | MMFIT_VAL_WORKOUTS
    train_s = set(perm[n_test + n_val:]) | MMFIT_TRAIN_WORKOUTS
    assert train_s.isdisjoint(val_s) and train_s.isdisjoint(test_s) and val_s.isdisjoint(test_s)
    return train_s, val_s, test_s


def random_so3(rng: np.random.Generator, max_deg: float) -> np.ndarray:
    if max_deg >= 180.0:
        # Uniform random Haar rotation in SO(3) via QR decomposition
        q, r = np.linalg.qr(rng.normal(size=(3, 3)))
        q = q @ np.diag(np.sign(np.diag(r)))
        if np.linalg.det(q) < 0:
            q[:, 0] = -q[:, 0]
        return q.astype(np.float32)
    a = rng.uniform(-math.radians(max_deg), math.radians(max_deg), size=3)
    cx, cy, cz = np.cos(a)
    sx, sy, sz = np.sin(a)
    rx = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]], dtype=np.float32)
    ry = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]], dtype=np.float32)
    rz = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]], dtype=np.float32)
    return (rz @ ry @ rx).astype(np.float32)


def augment_and_extract_window(
    full_st: np.ndarray,
    rng: np.random.Generator,
    *,
    augment: bool = True,
    gravity_drop_p: float = 0.08,
) -> np.ndarray:
    """
    Extracts a 12-ch `CLS_WINDOW` crop from a 9-ch stream with optional tempo-warp,
    3D SO(3) tilt, crown-flip, sagittal mirror, noise, and gravity-dropout augmentation.
    """
    T = full_st.shape[1]
    if not augment:
        if T >= CLS_WINDOW:
            off = (T - CLS_WINDOW) // 2
            st = full_st[:, off:off + CLS_WINDOW].copy()
        else:
            pad_l = (CLS_WINDOW - T) // 2
            st = np.pad(full_st, ((0, 0), (pad_l, CLS_WINDOW - T - pad_l)), mode="edge")
        return stream9_to_cls12(st)

    speed = float(rng.uniform(0.80, 1.25)) if rng.random() < 0.55 else 1.0
    need_len = max(64, int(round(CLS_WINDOW * speed)))
    if T > need_len:
        margin = min(15, (T - need_len) // 8)
        start = int(rng.integers(margin, max(margin + 1, T - need_len - margin + 1)))
        raw_crop = full_st[:, start:start + need_len].copy()
    elif T == need_len:
        raw_crop = full_st.copy()
    else:
        pad_l = (need_len - T) // 2
        raw_crop = np.pad(full_st, ((0, 0), (pad_l, need_len - T - pad_l)), mode="edge")

    if raw_crop.shape[1] != CLS_WINDOW:
        old_x = np.linspace(0.0, 1.0, raw_crop.shape[1], dtype=np.float32)
        new_x = np.linspace(0.0, 1.0, CLS_WINDOW, dtype=np.float32)
        st = np.empty((9, CLS_WINDOW), dtype=np.float32)
        for c in range(9):
            st[c] = np.interp(new_x, old_x, raw_crop[c])
        gn = np.sqrt(np.sum(st[6:9] ** 2, axis=0, keepdims=True))
        st[6:9] = np.where(gn > 0.2, st[6:9] / np.maximum(gn, 1e-6), 0.0)
    else:
        st = raw_crop

    rot = random_so3(rng, max_deg=20.0)
    st[0:3] = rot @ st[0:3]
    st[3:6] = rot @ st[3:6]
    st[6:9] = rot @ st[6:9]
    if rng.random() < 0.20:
        st[[0, 1, 3, 4, 6, 7]] *= -1.0
    if rng.random() < 0.20:
        st[[0, 6, 4, 5]] *= -1.0
    st[0:3] = st[0:3] * float(rng.uniform(0.84, 1.18)) + rng.normal(0, 0.015, (3, CLS_WINDOW)).astype(np.float32)
    st[3:6] = st[3:6] * float(rng.uniform(0.84, 1.18)) + rng.normal(0, 0.030, (3, CLS_WINDOW)).astype(np.float32)
    st[0:3] += rng.uniform(-0.025, 0.025, (3, 1)).astype(np.float32)
    if gravity_drop_p > 0.0 and rng.random() < gravity_drop_p:
        st[6:9] = 0.0
    return stream9_to_cls12(st)


class ClassifierDataset(Dataset):
    """Full-stream random-crop + tempo-warp + SO(3) + crown-flip + sagittal-mirror dataset."""

    def __init__(
        self,
        entries: List[Tuple[np.ndarray, int]],
        augment: bool,
        seed: int = 42,
        gravity_drop_p: float = 0.08,
    ):
        self.entries = entries
        self.augment = augment
        self.gravity_drop_p = float(gravity_drop_p)
        self.rng = np.random.default_rng(seed)

    def __len__(self) -> int:
        return len(self.entries)

    def __getitem__(self, idx: int):
        full_st, lbl = self.entries[idx]
        x12 = augment_and_extract_window(
            full_st, self.rng, augment=self.augment, gravity_drop_p=self.gravity_drop_p
        )
        return torch.from_numpy(x12), torch.tensor(int(lbl), dtype=torch.long)


class RepCounterDataset(Dataset):
    """
    Dynamic full-set random-crop training dataset for OpenRepCounter V2 with:
      - Direct dynamic cropping from full training sets (balanced RecoFit + MM-Fit, zero fixed-stride memorization!)
      - Tempo time-warping (0.65x..1.55x) pulling real frames with exact density-integral conservation
      - Full uniform 360-deg SO(3) 3D rotation invariance
      - 25% temporal rest-splicing onto active windows using low/moderate rest chunks
    """

    def __init__(
        self,
        active_entries: List[Tuple[np.ndarray, np.ndarray]],
        neg_X6: np.ndarray,
        augment: bool,
        seed: int = 101,
    ):
        self.active_entries = active_entries
        self.neg_X6 = neg_X6
        self.augment = augment
        self.rng = np.random.default_rng(seed)
        self.n_active = len(active_entries)
        self.n_neg = len(neg_X6)

    def __len__(self) -> int:
        return self.n_active + self.n_neg

    def __getitem__(self, idx: int):
        if idx >= self.n_active:
            x6 = self.neg_X6[idx - self.n_active].copy()
            y5 = np.zeros((5, REP_WINDOW), dtype=np.float32)
            if self.augment:
                rot = random_so3(self.rng, max_deg=180.0)
                x6[0:3] = rot @ x6[0:3] * float(self.rng.uniform(0.75, 1.25))
                x6[3:6] = rot @ x6[3:6] * float(self.rng.uniform(0.75, 1.25))
            return torch.from_numpy(stream6_to_rep8(x6)), torch.from_numpy(y5)

        full_x6, full_y5 = self.active_entries[idx]
        T = full_x6.shape[1]

        if self.augment:
            # 1. Dynamic full-set crop + tempo warp (0.65x..1.55x) with exact density conservation!
            speed = float(self.rng.uniform(0.65, 1.55)) if self.rng.random() < 0.65 else 1.0
            need_len = max(96, int(round(REP_WINDOW * speed)))
            if T > need_len:
                start = int(self.rng.integers(0, T - need_len + 1))
                cx6 = full_x6[:, start:start + need_len].copy()
                cy5 = full_y5[:, start:start + need_len].copy()
            else:
                cx6 = full_x6.copy()
                cy5 = full_y5.copy()

            if cx6.shape[1] != REP_WINDOW:
                actual_ratio = cx6.shape[1] / float(REP_WINDOW)
                old_x = np.linspace(0.0, 1.0, cx6.shape[1], dtype=np.float32)
                new_x = np.linspace(0.0, 1.0, REP_WINDOW, dtype=np.float32)
                x6 = np.empty((6, REP_WINDOW), dtype=np.float32)
                y5 = np.empty((5, REP_WINDOW), dtype=np.float32)
                for c in range(6):
                    x6[c] = np.interp(new_x, old_x, cx6[c])
                for c in range(5):
                    y5[c] = np.interp(new_x, old_x, cy5[c])
                x6[3:6] *= math.sqrt(max(0.5, actual_ratio))
                # Exact integral conservation: resampling `cx6.shape[1]` frames into `REP_WINDOW` frames
                # scales per-frame density by `actual_ratio = old_len / new_len`!
                y5[3] = np.clip(y5[3] * actual_ratio, 0.0, 2.0)
                y5[2] = np.clip(y5[2], 0.0, 1.0)
                y5[4] = (y5[4] > 0.5).astype(np.float32)
            else:
                x6 = cx6
                y5 = cy5

            # 2. Temporal rest-splicing on 25% of active windows (teaches crisp onset/offset boundaries!)
            if self.n_neg > 0 and self.rng.random() < 0.25:
                neg_x = self.neg_X6[int(self.rng.integers(0, self.n_neg))]
                cut = int(self.rng.integers(56, REP_WINDOW - 56))
                if self.rng.random() < 0.5:
                    x6[:, :cut] = neg_x[:, :cut]
                    y5[:, :cut] = 0.0
                else:
                    x6[:, cut:] = neg_x[:, cut:]
                    y5[:, cut:] = 0.0

            # 3. Full uniform 360-deg SO(3) rotation (100% placement/orientation invariant!)
            rot = random_so3(self.rng, max_deg=180.0)
            x6[0:3] = rot @ x6[0:3]
            x6[3:6] = rot @ x6[3:6]

            # 4. Amplitude scale & realistic sensor noise
            x6[0:3] = x6[0:3] * float(self.rng.uniform(0.78, 1.25)) + self.rng.normal(0, 0.015, (3, REP_WINDOW)).astype(np.float32)
            x6[3:6] = x6[3:6] * float(self.rng.uniform(0.78, 1.25)) + self.rng.normal(0, 0.030, (3, REP_WINDOW)).astype(np.float32)
        else:
            if T >= REP_WINDOW:
                off = (T - REP_WINDOW) // 2
                x6 = full_x6[:, off:off + REP_WINDOW].copy()
                y5 = full_y5[:, off:off + REP_WINDOW].copy()
            else:
                pad = REP_WINDOW - T
                x6 = np.pad(full_x6, ((0, 0), (0, pad)), mode="constant")
                y5 = np.pad(full_y5, ((0, 0), (0, pad)), mode="constant")

        return torch.from_numpy(stream6_to_rep8(x6)), torch.from_numpy(y5)


def build_classifier_splits(cache: dict, train_s: set, val_s: set, test_s: set, classes: List[str], seed: int = 42):
    label_to_idx = {c: i for i, c in enumerate(classes)}
    non_ex_idx = label_to_idx["non_exercise"]

    streams = cache["streams"]
    subjects = cache["subjects"]
    ex_ids = cache["exercise_ids"]
    datasets = cache["datasets"]
    neg_streams = cache["neg_streams"]
    neg_subjects = cache["neg_subjects"]
    neg_datasets = cache["neg_datasets"]

    tr_by_cls: Dict[int, List[np.ndarray]] = {}
    val_sets, test_sets = [], []

    for i in range(len(streams)):
        ex = str(ex_ids[i])
        if ex not in label_to_idx:
            continue
        lbl = label_to_idx[ex]
        subj = str(subjects[i])
        ds = str(datasets[i])
        st = streams[i].astype(np.float32)
        if st.shape[1] < 100 or not np.all(np.isfinite(st)):
            continue

        if subj in train_s:
            tr_by_cls.setdefault(lbl, []).append(st)
        elif subj in val_s:
            val_sets.append({"dataset": ds, "subject": subj, "label": lbl, "exercise": ex, "stream": st})
        elif subj in test_s:
            test_sets.append({"dataset": ds, "subject": subj, "label": lbl, "exercise": ex, "stream": st})

    # Add real non_exercise full chunks from neg_streams
    rng = np.random.default_rng(seed)
    tr_neg_idxs = [i for i in range(len(neg_streams)) if str(neg_subjects[i]) in train_s]
    va_neg_idxs = [i for i in range(len(neg_streams)) if str(neg_subjects[i]) in val_s]
    te_neg_idxs = [i for i in range(len(neg_streams)) if str(neg_subjects[i]) in test_s]

    rng.shuffle(tr_neg_idxs)
    for i in tr_neg_idxs[:1100]:
        st = neg_streams[i].astype(np.float32)
        if st.shape[1] >= CLS_WINDOW and np.all(np.isfinite(st)):
            tr_by_cls.setdefault(non_ex_idx, []).append(st)

    for split_idxs, split_list in ((va_neg_idxs[:200], val_sets), (te_neg_idxs[:250], test_sets)):
        for i in split_idxs:
            st = neg_streams[i].astype(np.float32)
            if st.shape[1] >= CLS_WINDOW and np.all(np.isfinite(st)):
                split_list.append({
                    "dataset": str(neg_datasets[i]),
                    "subject": str(neg_subjects[i]),
                    "label": non_ex_idx,
                    "exercise": "non_exercise",
                    "stream": st,
                })

    # Balanced per-epoch virtual entries: rare classes get ~350 dynamic crops/epoch, large classes capped at 1000
    train_entries: List[Tuple[np.ndarray, int]] = []
    for lbl, st_list in sorted(tr_by_cls.items()):
        n_sets = len(st_list)
        target = 1050 if lbl == non_ex_idx else int(min(1000, max(360, n_sets * 5)))
        for k in range(target):
            train_entries.append((st_list[k % n_sets], lbl))

    return train_entries, val_sets, test_sets


def build_rep_splits(cache: dict, train_s: set, val_s: set, test_s: set, seed: int = 101):
    streams = cache["streams"]
    subjects = cache["subjects"]
    targets = cache["aligned_targets"]
    reps_arr = cache["reps"]
    datasets = cache["datasets"]
    neg_streams = cache["neg_streams"]
    neg_subjects = cache["neg_subjects"]

    tr_recofit: List[Tuple[np.ndarray, np.ndarray]] = []
    tr_mmfit: List[Tuple[np.ndarray, np.ndarray]] = []
    val_sets, test_sets = [], []

    for i in range(len(streams)):
        subj = str(subjects[i])
        ds = str(datasets[i])
        st = streams[i].astype(np.float32)
        st6 = st[0:6, :]
        tgt = targets[i]
        r_cnt = int(reps_arr[i])
        if not np.all(np.isfinite(st6)):
            continue

        if subj in val_s:
            if r_cnt >= 3 and st6.shape[1] >= 120:
                val_sets.append({"dataset": ds, "subject": subj, "reps": r_cnt, "stream6": st6})
            continue
        if subj in test_s:
            if r_cnt >= 3 and st6.shape[1] >= 120:
                test_sets.append({"dataset": ds, "subject": subj, "reps": r_cnt, "stream6": st6})
            continue

        if tgt is None or st6.shape[1] < 100:
            continue
        entry = (st6, tgt.astype(np.float32))
        if ds == "mmfit":
            tr_mmfit.append(entry)
        else:
            tr_recofit.append(entry)

    # Dynamic balanced active entries per epoch (~12,500 crops/epoch, balancing RecoFit & MM-Fit cleanly!)
    active_entries: List[Tuple[np.ndarray, np.ndarray]] = []
    for entry in tr_recofit:
        for _ in range(5):
            active_entries.append(entry)
    for entry in tr_mmfit:
        for _ in range(6):
            active_entries.append(entry)

    rng = np.random.default_rng(seed)
    # For the 360°-SO(3)-invariant RepCounter, keep genuine rest/fidget/static negatives
    # (acc_std <= 0.24) and leave high-energy rhythmic cardio (rowing/running/jump-rope)
    # to the gravity-aware 12-ch OpenExerciseClassifier `non_exercise` rejection head!
    tr_neg = []
    for i in range(len(neg_streams)):
        if str(neg_subjects[i]) in train_s and neg_streams[i].shape[1] >= REP_WINDOW and np.all(np.isfinite(neg_streams[i])):
            seg6 = neg_streams[i][0:6, :REP_WINDOW].astype(np.float32)
            if float(np.std(seg6[0:3])) <= 0.24:
                tr_neg.append(seg6)
    va_neg = [neg_streams[i][0:6, :REP_WINDOW].astype(np.float32)
              for i in range(len(neg_streams))
              if str(neg_subjects[i]) in val_s and neg_streams[i].shape[1] >= REP_WINDOW and np.all(np.isfinite(neg_streams[i])) and float(np.std(neg_streams[i][0:3, :REP_WINDOW])) <= 0.24]
    te_neg = [neg_streams[i][0:6, :REP_WINDOW].astype(np.float32)
              for i in range(len(neg_streams))
              if str(neg_subjects[i]) in test_s and neg_streams[i].shape[1] >= REP_WINDOW and np.all(np.isfinite(neg_streams[i])) and float(np.std(neg_streams[i][0:3, :REP_WINDOW])) <= 0.24]

    rng.shuffle(tr_neg)
    target_neg = min(len(tr_neg), max(1200, int(len(active_entries) * 0.18)))
    neg_X_tr = np.stack(tr_neg[:target_neg])
    return active_entries, neg_X_tr, val_sets, va_neg[:250], test_sets, te_neg[:300]


@torch.no_grad()
def predict_set_reps_unet(model: OpenRepCounter, stream6: np.ndarray, device: torch.device) -> Tuple[int, float, int]:
    """
    50%-overlap (stride=128) Hann-blended + right-aligned tail stitching (NEVER zero-pads a mid-set tail!).
    Returns (final_rep_count, density_integral, peak_count).
    """
    T = stream6.shape[1]
    starts, batch_np = build_rep_window_slices(stream6, rep_window=REP_WINDOW)
    out = model(torch.from_numpy(batch_np).to(device)).cpu().numpy()
    peak_p, density, _ = stitch_rep_predictions(starts, out, T, rep_window=REP_WINDOW, hann_w=HANN_W)
    return count_reps_from_stitched(peak_p, density, min_spacing=24, threshold=0.40)


@torch.no_grad()
def evaluate_classifier_sets(
    model: OpenExerciseClassifier,
    eval_sets: List[dict],
    device: torch.device,
    num_classes: int,
    temperature: float = 1.0,
) -> Tuple[dict, np.ndarray, np.ndarray]:
    """Production-faithful multi-window set-level evaluation (averages logits across 5 windows/set)."""
    model.eval()
    all_logits = []
    all_labels = []
    for item in eval_sets:
        wins9 = extract_set_windows_for_cls(item["stream"], n_windows=5)
        wins12 = np.stack([stream9_to_cls12(w) for w in wins9])
        x_t = torch.from_numpy(wins12).to(device)
        logits, _ = model.forward_with_embedding(x_t, temperature=temperature)
        mean_logit = logits.mean(dim=0).cpu().numpy()
        all_logits.append(mean_logit)
        all_labels.append(item["label"])

    logits_np = np.stack(all_logits)
    labels_np = np.array(all_labels, dtype=np.int64)
    probs = F.softmax(torch.from_numpy(logits_np), dim=1).numpy()
    preds = probs.argmax(axis=1)

    top1 = float((preds == labels_np).mean())
    top3_idx = np.argsort(probs, axis=1)[:, -3:]
    top3 = float(np.mean([labels_np[i] in top3_idx[i] for i in range(len(labels_np))]))

    # Macro F1 + per-class F1 across classes present in eval_sets
    f1s = []
    per_class_f1 = {}
    for c in sorted(set(labels_np.tolist())):
        tp = float(np.sum((preds == c) & (labels_np == c)))
        fp = float(np.sum((preds == c) & (labels_np != c)))
        fn = float(np.sum((preds != c) & (labels_np == c)))
        f1 = (2.0 * tp) / max(1e-6, 2.0 * tp + fp + fn)
        f1s.append(f1)
        ex_name = next((x["exercise"] for x in eval_sets if x["label"] == c), str(c))
        per_class_f1[ex_name] = {
            "f1": round(f1, 4),
            "support": int(np.sum(labels_np == c)),
        }
    macro_f1 = float(np.mean(f1s))

    # Exercise-only (excluding non_exercise) accuracy + template-narrowed 4-lift / 7-lift accuracy
    non_ex_idx = num_classes - 1
    ex_mask = labels_np != non_ex_idx
    ex_top1 = float((preds[ex_mask] == labels_np[ex_mask]).mean()) if ex_mask.any() else 0.0
    neg_acc = float((preds[~ex_mask] == non_ex_idx).mean()) if (~ex_mask).any() else 0.0

    rng = np.random.default_rng(7)
    ex_classes = sorted(set(labels_np[ex_mask].tolist()))
    t4, t7 = [], []
    for i in np.where(ex_mask)[0]:
        tc = int(labels_np[i])
        others = [c for c in ex_classes if c != tc]
        for sz, lst in ((4, t4), (7, t7)):
            if len(others) >= sz - 1:
                cands = [tc] + rng.choice(others, size=sz - 1, replace=False).tolist()
                best_c = max(cands, key=lambda c: logits_np[i, c])
                lst.append(1.0 if best_c == tc else 0.0)

    per_ds = {}
    for ds in ("recofit", "mmfit"):
        m = np.array([x["dataset"] == ds for x in eval_sets], dtype=bool)
        if m.any():
            per_ds[ds] = {
                "sets": int(m.sum()),
                "top1": round(float((preds[m] == labels_np[m]).mean()), 4),
                "top3": round(float(np.mean([labels_np[k] in top3_idx[k] for k in np.where(m)[0]])), 4),
            }

    return {
        "sets": int(len(labels_np)),
        "top1": round(top1, 4),
        "top3": round(top3, 4),
        "macro_f1": round(macro_f1, 4),
        "exercise_only_top1": round(ex_top1, 4),
        "non_exercise_rejection_acc": round(neg_acc, 4),
        "template_4_lift_acc": round(float(np.mean(t4)), 4) if t4 else None,
        "template_7_lift_acc": round(float(np.mean(t7)), 4) if t7 else None,
        "per_dataset": per_ds,
        "per_class_f1": per_class_f1,
    }, logits_np, labels_np


def fit_temperature(val_logits: np.ndarray, val_labels: np.ndarray) -> float:
    """Fits scalar temperature T minimizing NLL on validation set for calibrated softmax."""
    logits_t = torch.from_numpy(val_logits).float()
    labels_t = torch.from_numpy(val_labels).long()
    best_t, best_nll = 1.0, 1e9
    for t in np.linspace(0.5, 2.5, 41):
        nll = float(F.cross_entropy(logits_t / float(t), labels_t).item())
        if nll < best_nll:
            best_nll = nll
            best_t = float(t)
    return round(best_t, 3)


def update_ema(ema_model: nn.Module, model: nn.Module, decay: float = 0.992) -> None:
    with torch.no_grad():
        for ep, p in zip(ema_model.parameters(), model.parameters()):
            ep.mul_(decay).add_(p, alpha=1.0 - decay)
        for eb, b in zip(ema_model.buffers(), model.buffers()):
            eb.copy_(b)


def train_classifier_v2(
    train_entries: List[Tuple[np.ndarray, int]],
    val_sets: List[dict],
    test_sets: List[dict],
    classes: List[str],
    epochs: int,
    device: torch.device,
    *,
    dataset: Optional[ClassifierDataset] = None,
    val_score_fn: Optional[Callable[[dict], float]] = None,
    lr: float = 1.5e-3,
    eval_every: int = 5,
    log_tag: str = "Classifier V2",
) -> Tuple[OpenExerciseClassifier, float, dict]:
    t0 = time.time()
    torch.manual_seed(42)
    num_classes = len(classes)
    ds = dataset if dataset is not None else ClassifierDataset(train_entries, augment=True, seed=42)
    score_fn = val_score_fn or (lambda m: float(m["macro_f1"]))

    counts = Counter(lbl for _, lbl in ds.entries)
    max_c = max(counts.values())
    cls_weights = torch.tensor(
        [min(2.5, math.sqrt(max_c / max(1, counts.get(i, 1)))) for i in range(num_classes)],
        dtype=torch.float32,
        device=device,
    )
    loader = DataLoader(ds, batch_size=128, shuffle=True, drop_last=False)

    model = OpenExerciseClassifier(num_classes=num_classes, in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0).to(device)
    ema_model = copy.deepcopy(model).eval()
    opt = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=1e-2)
    loss_fn = nn.CrossEntropyLoss(weight=cls_weights, label_smoothing=0.03)

    best_score, best_state = -1.0, None
    for epoch in range(1, epochs + 1):
        if hasattr(ds, "resample_epoch"):
            ds.resample_epoch(epoch)
            loader = DataLoader(ds, batch_size=128, shuffle=True, drop_last=False)
        if epoch <= 3:
            cur_lr = lr * (epoch / 3.0)
        else:
            prog = (epoch - 3) / max(1, epochs - 3)
            cur_lr = 1e-5 + 0.5 * (lr - 1e-5) * (1.0 + math.cos(math.pi * prog))
        for pg in opt.param_groups:
            pg["lr"] = cur_lr

        model.train()
        total_loss, nb = 0.0, 0
        for bx, by in loader:
            bx, by = bx.to(device), by.to(device)
            opt.zero_grad()
            logits, _ = model.forward_train(bx, by, margin=0.15)
            loss = loss_fn(logits, by)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
            opt.step()
            update_ema(ema_model, model, decay=0.992)
            total_loss += float(loss.item())
            nb += 1

        if epoch == 1 or epoch == epochs or epoch % eval_every == 0:
            val_m, _, _ = evaluate_classifier_sets(ema_model, val_sets, device, num_classes)
            score = float(score_fn(val_m))
            if score >= best_score:
                best_score = score
                best_state = {k: v.cpu().clone() for k, v in ema_model.state_dict().items()}
            print(
                f"[{log_tag}] Epoch {epoch:02d}/{epochs} | loss={total_loss / max(1, nb):.4f} "
                f"| val_top1={val_m['top1']:.4f} | val_macroF1={val_m['macro_f1']:.4f} | neg_acc={val_m['non_exercise_rejection_acc']:.4f}",
                flush=True,
            )

    if best_state is not None:
        ema_model.load_state_dict(best_state)
    ema_model = ema_model.to(device).eval()

    val_metrics, val_logits, val_labels = evaluate_classifier_sets(ema_model, val_sets, device, num_classes)
    temperature = fit_temperature(val_logits, val_labels)
    test_metrics, _, _ = evaluate_classifier_sets(ema_model, test_sets, device, num_classes, temperature=temperature)

    return ema_model.cpu().eval(), temperature, {
        "train_windows_per_epoch": int(len(ds)),
        "calibrated_temperature": temperature,
        "val_metrics": val_metrics,
        "unseen_test_metrics": test_metrics,
        "train_seconds": round(time.time() - t0, 1),
    }


def centernet_gaussian_focal_loss(logits: torch.Tensor, target: torch.Tensor, alpha: float = 2.0, beta: float = 4.0) -> torch.Tensor:
    """CenterNet-style focal BCE on continuous Gaussian peak targets (zero bias inflation on rest!)."""
    prob = torch.sigmoid(logits).clamp(1e-5, 1.0 - 1e-5)
    pos_mask = (target >= 0.85).float()
    neg_mask = 1.0 - pos_mask
    pos_loss = -torch.pow(1.0 - prob, alpha) * torch.log(prob) * pos_mask
    neg_weights = torch.pow(1.0 - target, beta)
    neg_loss = -neg_weights * torch.pow(prob, alpha) * torch.log(1.0 - prob) * neg_mask
    n_pos = pos_mask.sum().clamp(min=1.0)
    return (pos_loss.sum() + neg_loss.sum()) / n_pos


def evaluate_repcounter_sets(model: OpenRepCounter, eval_sets: List[dict], eval_rest: List[np.ndarray], device: torch.device) -> dict:
    model.eval()
    errs, peak_errs = [], []
    per_ds: Dict[str, List[int]] = {}
    for item in eval_sets:
        pred_reps, dens_sum, pk_cnt = predict_set_reps_unet(model, item["stream6"], device)
        e = abs(pred_reps - item["reps"])
        errs.append(e)
        peak_errs.append(abs(pk_cnt - item["reps"]))
        per_ds.setdefault(item["dataset"], []).append(e)

    rest_fps = 0
    for rs in eval_rest:
        pr, _, _ = predict_set_reps_unet(model, rs, device)
        if pr > 0:
            rest_fps += 1

    return {
        "sets": len(eval_sets),
        "rest_chunks": len(eval_rest),
        "mae_reps": round(float(np.mean(errs)), 3) if errs else None,
        "oboa_within_1_rep": round(float(np.mean([e <= 1 for e in errs])), 4) if errs else None,
        "within_2_reps": round(float(np.mean([e <= 2 for e in errs])), 4) if errs else None,
        "peak_only_mae": round(float(np.mean(peak_errs)), 3) if peak_errs else None,
        "rest_false_positive_rate": round(rest_fps / max(1, len(eval_rest)), 4),
        "per_dataset": {
            ds: {
                "sets": len(el),
                "mae": round(float(np.mean(el)), 3),
                "oboa_within_1": round(float(np.mean([x <= 1 for x in el])), 4),
            }
            for ds, el in per_ds.items()
        },
    }


def train_repcounter_v2(
    active_entries: List[Tuple[np.ndarray, np.ndarray]],
    neg_X_tr: np.ndarray,
    val_sets: List[dict],
    val_rest: List[np.ndarray],
    test_sets: List[dict],
    test_rest: List[np.ndarray],
    epochs: int,
    device: torch.device,
) -> Tuple[OpenRepCounter, dict]:
    t0 = time.time()
    torch.manual_seed(101)
    ds = RepCounterDataset(active_entries, neg_X_tr, augment=True, seed=101)
    loader = DataLoader(ds, batch_size=64, shuffle=True, drop_last=False)

    model = OpenRepCounter(in_channels=8).to(device)
    ema_model = copy.deepcopy(model).eval()
    opt = torch.optim.AdamW(model.parameters(), lr=1.2e-3, weight_decay=2e-2)

    best_score = -1e9
    best_state = None

    for epoch in range(1, epochs + 1):
        if epoch <= 3:
            lr = 1.2e-3 * (epoch / 3.0)
        else:
            prog = (epoch - 3) / max(1, epochs - 3)
            lr = 1e-5 + 0.5 * (1.2e-3 - 1e-5) * (1.0 + math.cos(math.pi * prog))
        for pg in opt.param_groups:
            pg["lr"] = lr

        model.train()
        total_loss = 0.0
        nb = 0
        for bx, by in loader:
            bx, by = bx.to(device), by.to(device)
            opt.zero_grad()
            raw = model.forward_raw(bx)

            sin_cos_pred = torch.tanh(raw[:, 0:2, :])
            peak_logit = raw[:, 2:3, :]
            dens_raw = raw[:, 3:4, :]
            active_logit = raw[:, 4:5, :]
            dens_pred = F.softplus(dens_raw)

            tgt_sc = by[:, 0:2, :]
            tgt_pk = by[:, 2:3, :]
            tgt_dens = by[:, 3:4, :]
            tgt_act = by[:, 4:5, :]

            # 1. Masked phase SmoothL1 on active regions
            phase_loss = (F.smooth_l1_loss(sin_cos_pred, tgt_sc, reduction="none") * tgt_act).mean()
            # 2. CenterNet Gaussian Focal BCE on peak logits
            peak_loss = centernet_gaussian_focal_loss(peak_logit, tgt_pk, alpha=2.0, beta=4.0)
            # 3. Active-frame BCE
            active_loss = F.binary_cross_entropy_with_logits(active_logit, tgt_act)
            # 4. Direct per-frame Huber + Full-window integral + 4x64-frame sub-window integral density loss!
            dens_frame = F.huber_loss(dens_pred, tgt_dens, delta=0.05)
            dens_full = F.smooth_l1_loss(dens_pred.sum(dim=-1), tgt_dens.sum(dim=-1))
            chunks_p = dens_pred.view(dens_pred.shape[0], 1, 4, 64).sum(dim=-1)
            chunks_t = tgt_dens.view(tgt_dens.shape[0], 1, 4, 64).sum(dim=-1)
            dens_sub = F.smooth_l1_loss(chunks_p, chunks_t)

            loss = 0.5 * phase_loss + 0.5 * peak_loss + 0.7 * active_loss + 6.0 * dens_frame + 1.5 * dens_full + 1.0 * dens_sub
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
            opt.step()
            update_ema(ema_model, model, decay=0.992)
            total_loss += float(loss.item())
            nb += 1

        if epoch == 1 or epoch == epochs or epoch % 3 == 0:
            vm = evaluate_repcounter_sets(ema_model, val_sets, val_rest, device)
            score = (vm["oboa_within_1_rep"] or 0.0) - 0.25 * (vm["mae_reps"] or 9.0) - 0.5 * (vm["rest_false_positive_rate"] or 1.0)
            if score >= best_score:
                best_score = score
                best_state = {k: v.cpu().clone() for k, v in ema_model.state_dict().items()}
            pds = vm["per_dataset"]
            rf_s = f"rf={pds['recofit']['mae']:.2f}/{pds['recofit']['oboa_within_1']:.2f}" if "recofit" in pds else ""
            mm_s = f"mm={pds['mmfit']['mae']:.2f}/{pds['mmfit']['oboa_within_1']:.2f}" if "mmfit" in pds else ""
            print(
                f"[RepCounter V2] Epoch {epoch:02d}/{epochs} | loss={total_loss / max(1, nb):.4f} "
                f"| val_MAE={vm['mae_reps']:.3f} | val_OBOA={vm['oboa_within_1_rep']:.4f} | pk_MAE={vm['peak_only_mae']:.3f} "
                f"| rest_FP={vm['rest_false_positive_rate']:.4f} | {rf_s} {mm_s}",
                flush=True,
            )

    if best_state is not None:
        ema_model.load_state_dict(best_state)
    ema_model = ema_model.to(device).eval()

    val_metrics = evaluate_repcounter_sets(ema_model, val_sets, val_rest, device)
    test_metrics = evaluate_repcounter_sets(ema_model, test_sets, test_rest, device)

    return ema_model.cpu().eval(), {
        "train_active_windows_per_epoch": int(len(active_entries)),
        "train_neg_windows": int(len(neg_X_tr)),
        "val_metrics": val_metrics,
        "unseen_test_metrics": test_metrics,
        "train_seconds": round(time.time() - t0, 1),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Train OpenMotra V2 clean-room models on M4 MPS")
    parser.add_argument("--cache", type=Path, default=Path("data/raw/real_imu_sets_v2.npz"))
    parser.add_argument("--out", type=Path, default=Path("artifacts"))
    parser.add_argument("--install-to-app", action="store_true")
    parser.add_argument("--cls-epochs", type=int, default=45)
    parser.add_argument("--rep-epochs", type=int, default=42)
    parser.add_argument("--resume-cls", action="store_true", help="Reuse cached artifacts/classifier_v2.pt if present")
    parser.add_argument("--resume-rep", action="store_true", help="Reuse cached artifacts/repcounter_v2.pt if present")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    device = select_device()
    print(f"=== OpenMotra V2 Training on {device} ===", flush=True)

    raw = np.load(args.cache, allow_pickle=True)
    cache = {k: raw[k] for k in raw.files}
    classes = [str(c) for c in cache["classes"]]

    train_s, val_s, test_s = make_3way_subject_splits(cache["subjects"], seed=42)
    print(
        f"Strict 3-way subject-disjoint split: train={len(train_s)}, val={len(val_s)}, UNSEEN TEST={len(test_s)}",
        flush=True,
    )

    train_entries, val_cls_sets, test_cls_sets = build_classifier_splits(cache, train_s, val_s, test_s, classes)
    cls_ckpt = args.out / "classifier_v2.pt"
    if args.resume_cls and cls_ckpt.exists():
        print(f"[Classifier V2] Loading cached checkpoint {cls_ckpt}", flush=True)
        blob = torch.load(cls_ckpt, map_location="cpu", weights_only=True)
        classifier = OpenExerciseClassifier(num_classes=len(classes), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0)
        classifier.load_state_dict(blob["state_dict"])
        classifier.eval()
        temp = float(blob["temperature"])
        cls_report = blob["report"]
    else:
        print(
            f"[Classifier V2] {len(train_entries)} dynamic train crops/epoch | {len(val_cls_sets)} val sets | {len(test_cls_sets)} UNSEEN test sets | {len(classes)} classes",
            flush=True,
        )
        classifier, temp, cls_report = train_classifier_v2(
            train_entries, val_cls_sets, test_cls_sets, classes, epochs=args.cls_epochs, device=device
        )
        torch.save({"state_dict": classifier.state_dict(), "temperature": temp, "report": cls_report}, cls_ckpt)
        print(f"[Classifier V2] Saved checkpoint -> {cls_ckpt} | UNSEEN TEST top1={cls_report['unseen_test_metrics']['top1']:.4f} macroF1={cls_report['unseen_test_metrics']['macro_f1']:.4f}", flush=True)

    active_entries, neg_X_tr, val_rep_sets, val_rest, test_rep_sets, test_rest = build_rep_splits(
        cache, train_s, val_s, test_s
    )
    rep_ckpt = args.out / "repcounter_v2.pt"
    if args.resume_rep and rep_ckpt.exists():
        print(f"[RepCounter V2] Loading cached checkpoint {rep_ckpt}", flush=True)
        blob = torch.load(rep_ckpt, map_location="cpu", weights_only=True)
        rep_counter = OpenRepCounter(in_channels=8)
        rep_counter.load_state_dict(blob["state_dict"])
        rep_counter.eval()
        rep_report = blob["report"]
    else:
        print(
            f"[RepCounter V2] {len(active_entries)} dynamic active + {len(neg_X_tr)} neg train windows/epoch | "
            f"val={len(val_rep_sets)} sets / {len(val_rest)} rest | UNSEEN TEST={len(test_rep_sets)} sets / {len(test_rest)} rest",
            flush=True,
        )
        rep_counter, rep_report = train_repcounter_v2(
            active_entries, neg_X_tr, val_rep_sets, val_rest, test_rep_sets, test_rest,
            epochs=args.rep_epochs, device=device,
        )
        torch.save({"state_dict": rep_counter.state_dict(), "report": rep_report}, rep_ckpt)
        print(f"[RepCounter V2] Saved checkpoint -> {rep_ckpt} | UNSEEN TEST MAE={rep_report['unseen_test_metrics']['mae_reps']:.3f} OBOA={rep_report['unseen_test_metrics']['oboa_within_1_rep']:.4f}", flush=True)

    app_models_dir = Path("../Apps/SharedResources/Models") if args.install_to_app else None
    export_info = export_and_verify_coreml(
        classifier=classifier,
        temperature=temp,
        rep_counter=rep_counter,
        classes=classes,
        test_cls_sets=test_cls_sets,
        test_rep_sets=test_rep_sets,
        test_rest=test_rest,
        out_dir=args.out,
        app_models_dir=app_models_dir,
    )

    report = {
        "model_version": "2.0",
        "device": str(device),
        "classes": classes,
        "splits": {
            "train_subjects": len(train_s),
            "val_subjects": len(val_s),
            "unseen_test_subjects": len(test_s),
        },
        "exercise_classifier": cls_report,
        "rep_counter": rep_report,
        "export": export_info,
    }
    report_path = args.out / "training_report_v2.json"
    report_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print("\n=== FINAL V2 UNSEEN-SUBJECT HELD-OUT BENCHMARK REPORT ===", flush=True)
    print(json.dumps(report, indent=2), flush=True)


if __name__ == "__main__":
    main()
