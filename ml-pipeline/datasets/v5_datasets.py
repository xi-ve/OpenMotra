"""
V5.0 Domain-Balanced Training Datasets & Anti-Shortcut IMU Augmentation Pipelines.

Eliminates:
  1. Sim-vs-Real texture shortcut: mixes BiomechSim symmetrically across ALL 34 strength classes
     and injects real Apple Watch SE train-date MEMS high-frequency noise residuals.
  2. Heavy-gym amplitude gap: bimodal heavy-gym downscaling (`0.25x..0.65x`) + normal jitter.
  3. Strap-twist sensitivity: `+/-35 deg` forearm-axis roll + 3D SO(3) mount tilt augmentation.
  4. L1 `grav == 0` RecGym Null shortcut: `gravity_drop_p=0.35` on negatives + explicit dead-zero
     & micro-noise silence pools for both classifier and rep counter.
"""

from __future__ import annotations

import math
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Tuple

import numpy as np
import torch
from torch.utils.data import Dataset

from biomech_sim.continuous_timeline import ContinuousTimelineResult
from biomech_sim.dataset_builder import extract_active_crop
from datasets.fetch_applewatch_gym import (
    build_applewatch_gym_dataset,
    load_applewatch_gym_records,
)
from features import CLS_WINDOW, REP_WINDOW, stream6_to_rep8, stream9_to_cls12
from train_real_models import (
    build_classifier_splits,
    build_rep_splits,
    make_3way_subject_splits,
    random_so3,
)
from train_v3_hybrid import V3_CLASSES_35
from train_v4_hybrid import (
    V4_CLASSES_38,
    V4_NEW_LEG_CLASSES,
    build_pose_to_imu_augmented_clips,
    build_timeline_train_negatives,
)
from v4_benchmark import build_unseen_test_timelines, load_v4_npz_records
from v5_benchmark import PREVIOUSLY_SIM_ONLY_CLASSES, apply_forearm_strap_twist

V5_CLASSES_38: List[str] = list(V4_CLASSES_38)


def sample_aw_mems_noise(
    noise_bank: np.ndarray,
    length: int,
    rng: np.random.Generator,
    scale_lo: float = 0.45,
    scale_hi: float = 1.25,
) -> np.ndarray:
    """Samples a randomly rotated `(6, length)` real Apple Watch SE train-date MEMS residual."""
    if len(noise_bank) == 0:
        return np.zeros((6, length), dtype=np.float32)
    chunk = noise_bank[int(rng.integers(0, len(noise_bank)))]
    c_len = chunk.shape[1]
    if c_len >= length:
        off = int(rng.integers(0, c_len - length + 1))
        seg = chunk[:, off:off + length].copy()
    else:
        reps = (length + c_len - 1) // c_len
        seg = np.tile(chunk, (1, reps))[:, :length].copy()
    rot = random_so3(rng, max_deg=180.0)
    sc = float(rng.uniform(scale_lo, scale_hi))
    seg[0:3] = (rot @ seg[0:3]) * sc
    seg[3:6] = (rot @ seg[3:6]) * sc
    return seg.astype(np.float32)


def make_silence_stream9(rng: np.random.Generator, zero_grav: bool) -> np.ndarray:
    """Generates exact dead-zero or quiet micro-noise `(9, CLS_WINDOW)` silence window."""
    st = np.zeros((9, CLS_WINDOW), dtype=np.float32)
    if rng.random() >= 0.35:
        acc_s = float(rng.uniform(0.001, 0.025))
        gyr_s = float(rng.uniform(0.002, 0.055))
        st[0:3] = rng.normal(0.0, acc_s, size=(3, CLS_WINDOW)).astype(np.float32)
        st[3:6] = rng.normal(0.0, gyr_s, size=(3, CLS_WINDOW)).astype(np.float32)
    if not zero_grav:
        g = rng.normal(0.0, 1.0, size=(3, 1)).astype(np.float32)
        g /= max(1e-6, float(np.linalg.norm(g)))
        st[6:9] = np.repeat(g, CLS_WINDOW, axis=1)
    return st


_FLOOR_NO_DOWNSCALE_IDS = frozenset({"push_up", "sit_up", "russian_twist"})


def augment_and_extract_window_v5(
    full_st: np.ndarray,
    domain: str,
    rng: np.random.Generator,
    noise_bank: np.ndarray,
    allow_heavy_downscale: bool = True,
) -> np.ndarray:
    """Domain-aware V5 window extraction & anti-shortcut augmentation returning `(12, 160)`."""
    if domain == "silence":
        return stream9_to_cls12(make_silence_stream9(rng, zero_grav=(rng.random() < 0.55)))

    T = full_st.shape[1]
    speed = float(rng.uniform(0.75, 1.35)) if rng.random() < 0.60 else 1.0
    need_len = max(64, int(round(CLS_WINDOW * speed)))
    if T > need_len:
        margin = min(20, (T - need_len) // 8)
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

    if rng.random() < 0.85:
        st = apply_forearm_strap_twist(st, float(rng.uniform(-35.0, 35.0)))
    rot = random_so3(rng, max_deg=18.0)
    st[0:3] = rot @ st[0:3]
    st[3:6] = rot @ st[3:6]
    st[6:9] = rot @ st[6:9]

    if rng.random() < 0.20:
        st[[0, 1, 3, 4, 6, 7]] *= -1.0
    if rng.random() < 0.20:
        st[[0, 6, 4, 5]] *= -1.0

    if domain in ("real", "sim"):
        if allow_heavy_downscale and rng.random() < 0.32:
            sc_a = float(rng.uniform(0.30, 0.68))
            sc_w = float(rng.uniform(0.35, 0.74))
        else:
            sc_a = float(rng.uniform(0.75, 1.18))
            sc_w = float(rng.uniform(0.75, 1.18))
    elif domain == "applewatch":
        sc_a = float(rng.uniform(0.72, 1.35))
        sc_w = float(rng.uniform(0.72, 1.35))
    else:
        sc_a = float(rng.uniform(0.75, 1.22))
        sc_w = float(rng.uniform(0.75, 1.22))

    st[0:3] *= sc_a
    st[3:6] *= sc_w

    noise_p = 0.60 if domain == "sim" else (0.10 if domain == "applewatch" else 0.25)
    if len(noise_bank) > 0 and rng.random() < noise_p:
        mems = sample_aw_mems_noise(noise_bank, CLS_WINDOW, rng)
        st[0:3] += mems[0:3]
        st[3:6] += mems[3:6]

    st[0:3] += rng.normal(0.0, 0.012, (3, CLS_WINDOW)).astype(np.float32)
    st[3:6] += rng.normal(0.0, 0.025, (3, CLS_WINDOW)).astype(np.float32)
    st[0:3] += rng.uniform(-0.020, 0.020, (3, 1)).astype(np.float32)

    grav_drop_p = 0.35 if domain == "neg" else (0.12 if domain == "wisdm" else 0.08)
    if rng.random() < grav_drop_p:
        st[6:9] = 0.0

    return stream9_to_cls12(st)


class V5BalancedClassifierDataset(Dataset):
    """Domain-balanced V5 full-stream classifier dataset with epoch-level pool resampling."""

    def __init__(
        self,
        fixed_entries: List[Tuple[np.ndarray, int, str]],
        dynamic_pools: List[Tuple[List[Tuple[np.ndarray, int, str]], int]],
        noise_bank: np.ndarray,
        silence_quota: int = 260,
        non_ex_idx: int = 37,
        seed: int = 42,
    ) -> None:
        self.fixed_entries = fixed_entries
        self.dynamic_pools = dynamic_pools
        self.noise_bank = noise_bank
        self.silence_quota = int(silence_quota)
        self.non_ex_idx = int(non_ex_idx)
        self.rng = np.random.default_rng(seed)
        self._dummy_silence = np.zeros((9, CLS_WINDOW), dtype=np.float32)
        self.entries: List[Tuple[np.ndarray, int, str]] = []
        self.resample_epoch(0)

    def resample_epoch(self, epoch: int) -> None:
        ep_rng = np.random.default_rng(20011 + epoch * 131)
        sampled = list(self.fixed_entries)
        for pool, quota in self.dynamic_pools:
            if not pool or quota <= 0:
                continue
            n_p = len(pool)
            idxs = ep_rng.choice(n_p, size=quota, replace=(quota > n_p))
            for idx in idxs:
                sampled.append(pool[int(idx)])
        for _ in range(self.silence_quota):
            sampled.append((self._dummy_silence, self.non_ex_idx, "silence"))
        self.entries = sampled

    def __len__(self) -> int:
        return len(self.entries)

    def __getitem__(self, idx: int):
        full_st, lbl, domain = self.entries[idx]
        allow_down = (V5_CLASSES_38[int(lbl)] not in _FLOOR_NO_DOWNSCALE_IDS) if 0 <= int(lbl) < len(V5_CLASSES_38) else True
        x12 = augment_and_extract_window_v5(full_st, domain, self.rng, self.noise_bank, allow_heavy_downscale=allow_down)
        return torch.from_numpy(x12), torch.tensor(int(lbl), dtype=torch.long)


class V5RepCounterDataset(Dataset):
    """V5 RepCounter dataset with heavy-gym scaling, AW MEMS noise, and explicit silence windows."""

    def __init__(
        self,
        active_entries: List[Tuple[np.ndarray, np.ndarray]],
        neg_X6: np.ndarray,
        noise_bank: np.ndarray,
        silence_count: int = 520,
        seed: int = 101,
    ) -> None:
        self.active_entries = active_entries
        self.neg_X6 = neg_X6
        self.noise_bank = noise_bank
        self.n_active = len(active_entries)
        self.n_neg = len(neg_X6)
        self.n_silence = int(silence_count)
        self.rng = np.random.default_rng(seed)

    def __len__(self) -> int:
        return self.n_active + self.n_neg + self.n_silence

    def __getitem__(self, idx: int):
        if idx >= self.n_active + self.n_neg:
            y5 = np.zeros((5, REP_WINDOW), dtype=np.float32)
            if self.rng.random() < 0.40:
                x6 = np.zeros((6, REP_WINDOW), dtype=np.float32)
            else:
                acc_s = float(self.rng.uniform(0.0005, 0.022))
                gyr_s = float(self.rng.uniform(0.001, 0.045))
                x6 = np.vstack([
                    self.rng.normal(0.0, acc_s, (3, REP_WINDOW)),
                    self.rng.normal(0.0, gyr_s, (3, REP_WINDOW)),
                ]).astype(np.float32)
            return torch.from_numpy(stream6_to_rep8(x6)), torch.from_numpy(y5)

        if idx >= self.n_active:
            x6 = self.neg_X6[idx - self.n_active].copy()
            y5 = np.zeros((5, REP_WINDOW), dtype=np.float32)
            rot = random_so3(self.rng, max_deg=180.0)
            x6[0:3] = rot @ x6[0:3] * float(self.rng.uniform(0.60, 1.25))
            x6[3:6] = rot @ x6[3:6] * float(self.rng.uniform(0.60, 1.25))
            # Symmetric sensor & AW MEMS noise so added noise NEVER becomes an active-vs-rest shortcut!
            if len(self.noise_bank) > 0 and self.rng.random() < 0.25:
                x6 += sample_aw_mems_noise(self.noise_bank, REP_WINDOW, self.rng, scale_lo=0.25, scale_hi=0.80)
            x6[0:3] += self.rng.normal(0.0, 0.012, (3, REP_WINDOW)).astype(np.float32)
            x6[3:6] += self.rng.normal(0.0, 0.025, (3, REP_WINDOW)).astype(np.float32)
            return torch.from_numpy(stream6_to_rep8(x6)), torch.from_numpy(y5)

        full_x6, full_y5 = self.active_entries[idx]
        T = full_x6.shape[1]
        speed = float(self.rng.uniform(0.65, 1.65)) if self.rng.random() < 0.65 else 1.0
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
            y5[3] = np.clip(y5[3] * actual_ratio, 0.0, 2.0)
            y5[2] = np.clip(y5[2], 0.0, 1.0)
            y5[4] = (y5[4] > 0.5).astype(np.float32)
        else:
            x6, y5 = cx6, cy5

        if self.n_neg > 0 and self.rng.random() < 0.25:
            neg_x = self.neg_X6[int(self.rng.integers(0, self.n_neg))]
            cut = int(self.rng.integers(56, REP_WINDOW - 56))
            if self.rng.random() < 0.5:
                x6[:, :cut] = neg_x[:, :cut]
                y5[:, :cut] = 0.0
            else:
                x6[:, cut:] = neg_x[:, cut:]
                y5[:, cut:] = 0.0

        rot = random_so3(self.rng, max_deg=180.0)
        x6[0:3] = rot @ x6[0:3]
        x6[3:6] = rot @ x6[3:6]

        if self.rng.random() < 0.30:
            sc_a = float(self.rng.uniform(0.38, 0.72))
            sc_w = float(self.rng.uniform(0.42, 0.78))
        else:
            sc_a = float(self.rng.uniform(0.78, 1.25))
            sc_w = float(self.rng.uniform(0.78, 1.25))
        x6[0:3] *= sc_a
        x6[3:6] *= sc_w

        if len(self.noise_bank) > 0 and self.rng.random() < 0.25:
            x6 += sample_aw_mems_noise(self.noise_bank, REP_WINDOW, self.rng, scale_lo=0.25, scale_hi=0.80)

        x6[0:3] += self.rng.normal(0.0, 0.012, (3, REP_WINDOW)).astype(np.float32)
        x6[3:6] += self.rng.normal(0.0, 0.025, (3, REP_WINDOW)).astype(np.float32)
        return torch.from_numpy(stream6_to_rep8(x6)), torch.from_numpy(y5)


@dataclass
class V5DatasetBundle:
    r_cls_test: List[dict]
    v5_cls_test_real: List[dict]
    r_rep_val: List[dict]
    r_rest_val: List[np.ndarray]
    r_rep_test: List[dict]
    r_rest_test: List[np.ndarray]
    aw_train: List[Dict[str, Any]]
    aw_test: List[Dict[str, Any]]
    aw_rep_weak_train: List[Tuple[np.ndarray, int]]
    aw_noise_bank: np.ndarray
    rg_test: List[Dict[str, Any]]
    wi_test: List[Dict[str, Any]]
    test_timelines: List[ContinuousTimelineResult]
    v5_cls_dataset: V5BalancedClassifierDataset
    combined_val: List[dict]
    val_breakdown: Dict[str, int]
    v5_rep_tr: List[Tuple[np.ndarray, np.ndarray]]
    v5_neg_tr: np.ndarray


def build_v5_datasets(
    real_npz: Path,
    aw_npz: Path,
    sim_v3_npz: Path,
    sim_leg_npz: Path,
    recgym_npz: Path,
    wisdm_npz: Path,
) -> V5DatasetBundle:
    """Loads all datasets with strict subject/date disjointness and builds V5 balanced splits."""
    if not aw_npz.exists():
        build_applewatch_gym_dataset(out_npz=aw_npz)

    real_cache = np.load(real_npz, allow_pickle=True)
    real_classes = [str(c) for c in real_cache["classes"]]
    train_s, val_s, test_s = make_3way_subject_splits(real_cache["subjects"], seed=42)
    r_cls_tr, r_cls_val, r_cls_test = build_classifier_splits(real_cache, train_s, val_s, test_s, real_classes)
    r_rep_tr, r_neg_tr, r_rep_val, r_rest_val, r_rep_test, r_rest_test = build_rep_splits(
        real_cache, train_s, val_s, test_s
    )

    aw_train, aw_noise_bank, aw_noise_dates = load_applewatch_gym_records(aw_npz, split_filter="train")
    aw_test, _, _ = load_applewatch_gym_records(aw_npz, split_filter="test")
    tr_aw_dates = {r["workout_date"] for r in aw_train}
    te_aw_dates = {r["workout_date"] for r in aw_test}
    assert tr_aw_dates.isdisjoint(te_aw_dates) and set(aw_noise_dates).isdisjoint(te_aw_dates)

    rg_train = load_v4_npz_records(recgym_npz, split_filter="train")
    rg_val = load_v4_npz_records(recgym_npz, split_filter="val")
    rg_test = load_v4_npz_records(recgym_npz, split_filter="test")
    wi_train = load_v4_npz_records(wisdm_npz, split_filter="train")
    wi_val = load_v4_npz_records(wisdm_npz, split_filter="val")
    wi_test = load_v4_npz_records(wisdm_npz, split_filter="test")

    cls_to_idx = {c: i for i, c in enumerate(V5_CLASSES_38)}
    real_non_idx = len(real_classes) - 1
    v5_non_idx = len(V5_CLASSES_38) - 1

    def remap_real(old_lbl: int) -> int:
        return v5_non_idx if old_lbl == real_non_idx else cls_to_idx[real_classes[old_lbl]]

    fixed_entries: List[Tuple[np.ndarray, int, str]] = []
    real_neg_pool: List[Tuple[np.ndarray, int, str]] = []
    for st, old_lbl in r_cls_tr:
        nl = remap_real(old_lbl)
        if nl == v5_non_idx:
            real_neg_pool.append((st, nl, "neg"))
        else:
            fixed_entries.append((st, nl, "real"))

    aw_by_cls: Dict[str, List[np.ndarray]] = defaultdict(list)
    aw_rep_weak_train: List[Tuple[np.ndarray, int]] = []
    for r in aw_train:
        ex = r["exercise_id"]
        if ex in cls_to_idx:
            aw_by_cls[ex].append(r["stream"])
        reps_gt = int(r["reps"])
        dur_s = r["stream"].shape[1] / 50.0
        if reps_gt >= 3 and dur_s <= 135.0 and 1.8 <= (dur_s / reps_gt) <= 11.5:
            aw_rep_weak_train.append((r["stream"][0:6].astype(np.float32), reps_gt))

    for ex, st_list in sorted(aw_by_cls.items()):
        quota = 210 if ex in PREVIOUSLY_SIM_ONLY_CLASSES else 150
        lbl = cls_to_idx[ex]
        for k in range(quota):
            fixed_entries.append((st_list[k % len(st_list)], lbl, "applewatch"))

    sz = np.load(sim_v3_npz, allow_pickle=True)
    s_streams, s_targets, s_masks = sz["streams"], sz["targets5"], sz["active_masks"]
    s_subjs = [str(x) for x in sz["subjects"]]
    s_v3cls = [str(x) for x in sz["v3_classes"]]
    s_negs = sz["is_negs"]
    uniq_s = sorted(set(s_subjs))
    sim_test_s = set(uniq_s[:max(6, len(uniq_s) // 10)])
    sim_val_s = set(uniq_s[max(6, len(uniq_s) // 10):max(12, len(uniq_s) // 5)])
    sim_train_s = set(uniq_s) - sim_test_s - sim_val_s

    sim_by_cls: Dict[str, List[np.ndarray]] = defaultdict(list)
    sim_neg_pool: List[Tuple[np.ndarray, int, str]] = []
    v5_val_sim_new: List[dict] = []
    real_set = set(real_classes)
    v3_new_classes = [c for c in V3_CLASSES_35 if c not in real_set]

    for i in range(len(s_streams)):
        subj, vc = s_subjs[i], s_v3cls[i]
        if not vc or vc not in cls_to_idx:
            continue
        is_neg = bool(s_negs[i])
        st = extract_active_crop(s_streams[i], s_masks[i])
        if subj in sim_train_s:
            if is_neg:
                sim_neg_pool.append((st, v5_non_idx, "neg"))
            else:
                sim_by_cls[vc].append(st)
        elif subj in sim_val_s and vc in v3_new_classes:
            v5_val_sim_new.append({"stream": st, "label": cls_to_idx[vc], "dataset": "sim", "exercise": vc})

    for vc, st_list in sorted(sim_by_cls.items()):
        has_real = (vc in real_set) or (vc in aw_by_cls)
        quota = 140 if has_real else 200
        lbl = cls_to_idx[vc]
        for k in range(quota):
            fixed_entries.append((st_list[k % len(st_list)], lbl, "sim"))

    slz = np.load(sim_leg_npz, allow_pickle=True)
    sl_streams, sl_masks = slz["streams"], slz["active_masks"]
    sl_subjs = [str(x) for x in slz["subjects"]]
    sl_cls = [str(x) for x in slz["v3_classes"]]
    sl_val_s = set(sorted(set(sl_subjs))[:4])
    sl_train_s = set(sl_subjs) - sl_val_s
    leg_cap: Counter = Counter()
    for i in range(len(sl_streams)):
        vc = sl_cls[i]
        if vc not in cls_to_idx:
            continue
        st = extract_active_crop(sl_streams[i], sl_masks[i])
        if sl_subjs[i] in sl_train_s and leg_cap[vc] < 130:
            fixed_entries.append((st, cls_to_idx[vc], "sim"))
            leg_cap[vc] += 1
        elif sl_subjs[i] in sl_val_s:
            v5_val_sim_new.append({"stream": st, "label": cls_to_idx[vc], "dataset": "sim_leg", "exercise": vc})

    for st, lbl in build_pose_to_imu_augmented_clips(cls_to_idx, n_clips_per_layout=24, seed=4400):
        fixed_entries.append((st, lbl, "sim"))

    rg_active_by_cls: Dict[str, List[np.ndarray]] = defaultdict(list)
    rg_cardio_neg: List[Tuple[np.ndarray, int, str]] = []
    rg_null_neg: List[Tuple[np.ndarray, int, str]] = []
    for r in rg_train:
        ex = r["exercise_id"]
        if ex == "non_exercise":
            (rg_null_neg if r["raw_activity"] == "Null" else rg_cardio_neg).append((r["stream"], v5_non_idx, "neg"))
        elif ex in cls_to_idx:
            rg_active_by_cls[ex].append(r["stream"])

    for ex, st_list in sorted(rg_active_by_cls.items()):
        quota = 220 if ex in V4_NEW_LEG_CLASSES else 150
        lbl = cls_to_idx[ex]
        for k in range(quota):
            fixed_entries.append((st_list[k % len(st_list)], lbl, "recgym"))

    wisdm_by_act: Dict[str, List[Tuple[np.ndarray, int, str]]] = defaultdict(list)
    for r in wi_train:
        wisdm_by_act[r["raw_activity"]].append((r["stream"], v5_non_idx, "wisdm"))
    tl_cls_negs, tl_rep_negs = build_timeline_train_negatives(n_timelines=28, base_seed=1000)
    tl_neg_pool = [(st, v5_non_idx, "neg") for st in tl_cls_negs]

    dynamic_pools: List[Tuple[List[Tuple[np.ndarray, int, str]], int]] = [
        (real_neg_pool, 1150),
        (rg_cardio_neg, 280),
        (rg_null_neg, 280),
        (sim_neg_pool, 240),
        (tl_neg_pool, 280),
    ] + [(wisdm_by_act[act], 85) for act in sorted(wisdm_by_act)]

    rng = np.random.default_rng(42)
    v5_val_real = [dict(x, label=remap_real(x["label"])) for x in r_cls_val]
    v5_val_rg = [
        {"stream": r["stream"], "label": cls_to_idx[r["exercise_id"]], "dataset": "recgym", "exercise": r["exercise_id"]}
        for r in rg_val if r["exercise_id"] in cls_to_idx
    ]
    wi_val_pick = [
        {"stream": wi_val[i]["stream"], "label": v5_non_idx, "dataset": "wisdm", "exercise": "non_exercise"}
        for i in rng.choice(len(wi_val), size=min(180, len(wi_val)), replace=False)
    ] if wi_val else []
    sim_val_pick = [
        v5_val_sim_new[i]
        for i in rng.choice(len(v5_val_sim_new), size=min(180, len(v5_val_sim_new)), replace=False)
    ] if v5_val_sim_new else []
    combined_val = v5_val_real + v5_val_rg[:220] + wi_val_pick + sim_val_pick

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

    sim_rep_pick = [s_rep_tr[i] for i in rng.choice(len(s_rep_tr), size=min(2400, len(s_rep_tr)), replace=False)]
    neg_blocks = [r_neg_tr]
    if s_neg_tr:
        arr_s = np.stack(s_neg_tr, axis=0)
        neg_blocks.append(arr_s[rng.choice(len(arr_s), size=min(750, len(arr_s)), replace=False)])
    wi_rep_negs = [
        r["stream"][0:6, :REP_WINDOW].astype(np.float32)
        for r in wi_train
        if r["raw_activity"] in ("D", "E")
        and r["stream"].shape[1] >= REP_WINDOW
        and float(np.std(r["stream"][0:3, :REP_WINDOW])) <= 0.08
        and float(np.std(r["stream"][3:6, :REP_WINDOW])) <= 0.15
    ]
    if wi_rep_negs:
        arr_w = np.stack(wi_rep_negs, axis=0)
        neg_blocks.append(arr_w[rng.choice(len(arr_w), size=min(220, len(arr_w)), replace=False)])
    if tl_rep_negs:
        arr_t = np.stack(tl_rep_negs, axis=0)
        neg_blocks.append(arr_t[rng.choice(len(arr_t), size=min(120, len(arr_t)), replace=False)])

    print(
        f"[V5 Data] AW tr/te={len(aw_train)}/{len(aw_test)} (weak_rep={len(aw_rep_weak_train)}, "
        f"noise_bank={len(aw_noise_bank)}) | RecoFit+MM-Fit te={len(r_cls_test)} "
        f"| RecGym te={len(rg_test)} | WISDM te={len(wi_test)}",
        flush=True,
    )
    return V5DatasetBundle(
        r_cls_test=r_cls_test,
        v5_cls_test_real=[dict(x, label=remap_real(x["label"])) for x in r_cls_test],
        r_rep_val=r_rep_val,
        r_rest_val=r_rest_val,
        r_rep_test=r_rep_test,
        r_rest_test=r_rest_test,
        aw_train=aw_train,
        aw_test=aw_test,
        aw_rep_weak_train=aw_rep_weak_train,
        aw_noise_bank=aw_noise_bank,
        rg_test=rg_test,
        wi_test=wi_test,
        test_timelines=build_unseen_test_timelines(n_timelines=12, base_seed=9000),
        v5_cls_dataset=V5BalancedClassifierDataset(
            fixed_entries, dynamic_pools, aw_noise_bank, silence_quota=260, non_ex_idx=v5_non_idx, seed=42
        ),
        combined_val=combined_val,
        val_breakdown={
            "real": len(v5_val_real),
            "recgym": min(220, len(v5_val_rg)),
            "wisdm": len(wi_val_pick),
            "sim": len(sim_val_pick),
        },
        v5_rep_tr=list(r_rep_tr) + sim_rep_pick,
        v5_neg_tr=np.concatenate(neg_blocks, axis=0),
    )
