#!/usr/bin/env python3
"""
V5.0 Architecture Breakthrough Training, 6-Pillar A/B Benchmarking, and Staged CoreML Export.

Stages ALL candidate artifacts STRICTLY inside `ml-pipeline/models_v5/` (NEVER modifies Swift
files or overwrites `Apps/SharedResources/Models/`).
"""

from __future__ import annotations

import argparse
import copy
import json
import math
import sys
import time
from collections import Counter
from pathlib import Path
from typing import Any, Dict, List, Sequence, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader

ML_ROOT = Path(__file__).resolve().parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import CATALOG_JSON
from datasets.fetch_applewatch_gym import DEFAULT_OUT_NPZ as AW_DEFAULT_NPZ
from datasets.v5_datasets import (
    V5_CLASSES_38,
    V5DatasetBundle,
    V5RepCounterDataset,
    build_v5_datasets,
)
from export.export_coreml_v2 import export_and_verify_coreml
from features import (
    CLS_WINDOW,
    HANN_W,
    REP_WINDOW,
    build_rep_window_slices,
    count_reps_from_stitched,
    extract_set_windows_for_cls,
    stream9_to_cls12,
)
from models_v5_arch import (
    OpenExerciseClassifierV5,
    OpenRepCounterV5,
    build_hierarchy_lookup_tables,
)
from train_real_models import (
    centernet_gaussian_focal_loss,
    evaluate_classifier_sets,
    evaluate_repcounter_sets,
    fit_temperature,
    random_so3,
    select_device,
    update_ema,
)
from v5_benchmark import (
    evaluate_dead_zero_silence_rep,
    evaluate_full_v5_6pillar_suite,
    load_production_baseline,
)

MODEL_VERSION = "5.0-trihar"


def train_classifier_v5(
    bundle: V5DatasetBundle,
    epochs: int,
    device: torch.device,
    lr: float = 1.5e-3,
) -> Tuple[OpenExerciseClassifierV5, float, Dict[str, Any]]:
    """Trains V5 TRI-HAR Classifier with CosFace + Hierarchical Multi-Task Auxiliary Supervision."""
    t0 = time.time()
    torch.manual_seed(42)
    num_classes = len(V5_CLASSES_38)
    ds = bundle.v5_cls_dataset

    counts = Counter(lbl for _, lbl, _ in ds.entries)
    max_c = max(counts.values())
    cls_weights = torch.tensor(
        [min(2.4, math.sqrt(max_c / max(1, counts.get(i, 1)))) for i in range(num_classes)],
        dtype=torch.float32,
        device=device,
    )
    hier_lut = build_hierarchy_lookup_tables(V5_CLASSES_38, CATALOG_JSON)
    pat_lut = hier_lut["pattern"].to(device)
    eq_lut = hier_lut["equipment"].to(device)
    reg_lut = hier_lut["region"].to(device)

    model = OpenExerciseClassifierV5(
        num_classes=num_classes, in_channels=12, embedding_dim=64, sub_centers=3, cos_scale=16.0
    ).to(device)
    ema_model = copy.deepcopy(model).eval()
    opt = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=1e-2)
    main_ce = nn.CrossEntropyLoss(weight=cls_weights, label_smoothing=0.03)

    best_score, best_state = -1.0, None
    for epoch in range(1, epochs + 1):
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
            logits, _, aux = model.forward_train(bx, by, margin=0.15)
            loss = main_ce(logits, by)

            pat_y = pat_lut[by]
            eq_y = eq_lut[by]
            reg_y = reg_lut[by]
            if (pat_y != -100).any():
                loss = (
                    loss
                    + 0.20 * F.cross_entropy(aux["pattern"], pat_y, ignore_index=-100)
                    + 0.15 * F.cross_entropy(aux["equipment"], eq_y, ignore_index=-100)
                    + 0.15 * F.cross_entropy(aux["region"], reg_y, ignore_index=-100)
                )
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
            opt.step()
            update_ema(ema_model, model, decay=0.992)
            total_loss += float(loss.item())
            nb += 1

        if epoch == 1 or epoch == epochs or epoch % 4 == 0:
            val_m, _, _ = evaluate_classifier_sets(ema_model, bundle.combined_val, device, num_classes)
            score = 0.50 * val_m["macro_f1"] + 0.35 * val_m["top1"] + 0.15 * val_m["non_exercise_rejection_acc"]
            if score >= best_score:
                best_score = score
                best_state = {k: v.cpu().clone() for k, v in ema_model.state_dict().items()}
            print(
                f"[Classifier V5] Epoch {epoch:02d}/{epochs} | loss={total_loss / max(1, nb):.4f} "
                f"| val_top1={val_m['top1']:.4f} | val_macroF1={val_m['macro_f1']:.4f} "
                f"| neg_acc={val_m['non_exercise_rejection_acc']:.4f}",
                flush=True,
            )

    if best_state is not None:
        ema_model.load_state_dict(best_state)
    ema_model = ema_model.to(device).eval()

    val_metrics, val_logits, val_labels = evaluate_classifier_sets(ema_model, bundle.combined_val, device, num_classes)
    temperature = fit_temperature(val_logits, val_labels)
    test_metrics, _, _ = evaluate_classifier_sets(
        ema_model, bundle.v5_cls_test_real, device, num_classes, temperature=temperature
    )
    return ema_model.cpu().eval(), temperature, {
        "train_windows_per_epoch": int(len(ds)),
        "calibrated_temperature": temperature,
        "val_metrics": val_metrics,
        "unseen_recofit_mmfit_test_metrics": test_metrics,
        "train_seconds": round(time.time() - t0, 1),
    }


def _differentiable_stitched_density_sum(
    model: OpenRepCounterV5,
    stream6: np.ndarray,
    device: torch.device,
    hann_t: torch.Tensor,
    rng: np.random.Generator,
) -> torch.Tensor:
    """Runs a full Apple Watch SE train set with differentiable 50%-overlap Hann stitching."""
    st = stream6.copy()
    rot = random_so3(rng, max_deg=180.0)
    sc = float(rng.uniform(0.85, 1.15))
    st[0:3] = (rot @ st[0:3]) * sc
    st[3:6] = (rot @ st[3:6]) * sc

    T = st.shape[1]
    starts, batch_np = build_rep_window_slices(st, rep_window=REP_WINDOW)
    bx = torch.from_numpy(batch_np).to(device)
    dens = model(bx)[:, 3, :]  # (W, 256)

    if T <= REP_WINDOW:
        return dens[0, :T].sum()

    edge_boost = min(64, REP_WINDOW // 4)
    num = torch.zeros(T, dtype=dens.dtype, device=device)
    den = torch.zeros(T, dtype=dens.dtype, device=device)
    for b_idx, s in enumerate(starts):
        w = hann_t.clone()
        if s == 0:
            w[:edge_boost] = torch.clamp(w[:edge_boost], min=0.5)
        if s + REP_WINDOW == T:
            w[-edge_boost:] = torch.clamp(w[-edge_boost:], min=0.5)
        num[s:s + REP_WINDOW] = num[s:s + REP_WINDOW] + dens[b_idx] * w
        den[s:s + REP_WINDOW] = den[s:s + REP_WINDOW] + w
    return (num / torch.clamp(den, min=1e-6)).sum()


def train_repcounter_v5(
    bundle: V5DatasetBundle,
    epochs: int,
    device: torch.device,
) -> Tuple[OpenRepCounterV5, Dict[str, Any]]:
    """Trains V5 RepCounter with dense supervision, dead-zero suppression, and AW count-integral loss."""
    t0 = time.time()
    torch.manual_seed(101)
    rng = np.random.default_rng(5151)

    ds = V5RepCounterDataset(bundle.v5_rep_tr, bundle.v5_neg_tr, bundle.aw_noise_bank, silence_count=400, seed=101)
    loader = DataLoader(ds, batch_size=64, shuffle=True, drop_last=False)

    model = OpenRepCounterV5(in_channels=8).to(device)
    ema_model = copy.deepcopy(model).eval()
    opt = torch.optim.AdamW(model.parameters(), lr=1.2e-3, weight_decay=2e-2)
    hann_t = torch.from_numpy(HANN_W[:REP_WINDOW].copy()).to(device)

    aw_weak = bundle.aw_rep_weak_train
    best_score, best_state = -1e9, None

    for epoch in range(1, epochs + 1):
        if epoch <= 3:
            lr = 1.2e-3 * (epoch / 3.0)
        else:
            prog = (epoch - 3) / max(1, epochs - 3)
            lr = 1e-5 + 0.5 * (1.2e-3 - 1e-5) * (1.0 + math.cos(math.pi * prog))
        for pg in opt.param_groups:
            pg["lr"] = lr

        model.train()
        total_loss, nb = 0.0, 0
        for step_idx, (bx, by) in enumerate(loader):
            bx, by = bx.to(device), by.to(device)
            opt.zero_grad()
            raw = model.forward_raw(bx)

            sin_cos_pred = torch.tanh(raw[:, 0:2, :])
            peak_logit = raw[:, 2:3, :]
            dens_pred = F.softplus(raw[:, 3:4, :])
            active_logit = raw[:, 4:5, :]

            tgt_sc, tgt_pk, tgt_dens, tgt_act = by[:, 0:2, :], by[:, 2:3, :], by[:, 3:4, :], by[:, 4:5, :]
            phase_loss = (F.smooth_l1_loss(sin_cos_pred, tgt_sc, reduction="none") * tgt_act).mean()
            peak_loss = centernet_gaussian_focal_loss(peak_logit, tgt_pk, alpha=2.0, beta=4.0)
            active_loss = F.binary_cross_entropy_with_logits(active_logit, tgt_act)
            dens_frame = F.huber_loss(dens_pred, tgt_dens, delta=0.05)
            dens_full = F.smooth_l1_loss(dens_pred.sum(dim=-1), tgt_dens.sum(dim=-1))
            chunks_p = dens_pred.view(dens_pred.shape[0], 1, 4, 64).sum(dim=-1)
            chunks_t = tgt_dens.view(tgt_dens.shape[0], 1, 4, 64).sum(dim=-1)
            dens_sub = F.smooth_l1_loss(chunks_p, chunks_t)

            loss = 0.5 * phase_loss + 0.5 * peak_loss + 0.7 * active_loss + 6.0 * dens_frame + 1.5 * dens_full + 1.0 * dens_sub

            if step_idx % 4 == 0:
                if epoch >= 4 and aw_weak:
                    aw_losses = []
                    for _ in range(2):
                        st6_aw, reps_gt = aw_weak[int(rng.integers(0, len(aw_weak)))]
                        n_win = max(1.0, st6_aw.shape[1] / float(REP_WINDOW))
                        pred_sum = _differentiable_stitched_density_sum(model, st6_aw, device, hann_t, rng)
                        tgt_sum = torch.tensor(float(reps_gt), dtype=pred_sum.dtype, device=device)
                        aw_losses.append(F.smooth_l1_loss(pred_sum / n_win, tgt_sum / n_win, beta=0.25))
                    loss = loss + 0.25 * (sum(aw_losses) / len(aw_losses))

                z_batch = torch.zeros((4, 8, REP_WINDOW), dtype=torch.float32, device=device)
                z_batch[2:] = torch.randn((2, 8, REP_WINDOW), device=device) * 0.003
                z_batch[2:, 6:8] = torch.abs(z_batch[2:, 6:8])
                z_dens = model(z_batch)[:, 3, :].sum(dim=-1)
                loss = loss + 0.35 * F.smooth_l1_loss(z_dens, torch.zeros_like(z_dens), beta=0.05)

            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
            opt.step()
            update_ema(ema_model, model, decay=0.992)
            total_loss += float(loss.item())
            nb += 1

        if epoch == 1 or epoch == epochs or epoch % 3 == 0:
            vm = evaluate_repcounter_sets(ema_model, bundle.r_rep_val, bundle.r_rest_val, device)
            dz = evaluate_dead_zero_silence_rep(ema_model, device)
            dz_pen = 0.0 if dz["dead_zero_dens_sum"] < 0.08 else 0.5 * dz["dead_zero_dens_sum"]
            score = (
                (vm["oboa_within_1_rep"] or 0.0)
                - 0.25 * (vm["mae_reps"] or 9.0)
                - 0.50 * (vm["rest_false_positive_rate"] or 1.0)
                - dz_pen
            )
            if score >= best_score:
                best_score = score
                best_state = {k: v.cpu().clone() for k, v in ema_model.state_dict().items()}
            pds = vm["per_dataset"]
            rf_s = f"rf={pds['recofit']['mae']:.2f}/{pds['recofit']['oboa_within_1']:.2f}" if "recofit" in pds else ""
            mm_s = f"mm={pds['mmfit']['mae']:.2f}/{pds['mmfit']['oboa_within_1']:.2f}" if "mmfit" in pds else ""
            print(
                f"[RepCounter V5] Epoch {epoch:02d}/{epochs} | loss={total_loss / max(1, nb):.4f} "
                f"| val_MAE={vm['mae_reps']:.3f} | val_OBOA={vm['oboa_within_1_rep']:.4f} "
                f"| rest_FP={vm['rest_false_positive_rate']:.4f} | dz={dz['dead_zero_dens_sum']:.4f} | {rf_s} {mm_s}",
                flush=True,
            )

    if best_state is not None:
        ema_model.load_state_dict(best_state)
    ema_model = ema_model.to(device).eval()

    val_metrics = evaluate_repcounter_sets(ema_model, bundle.r_rep_val, bundle.r_rest_val, device)
    test_metrics = evaluate_repcounter_sets(ema_model, bundle.r_rep_test, bundle.r_rest_test, device)
    return ema_model.cpu().eval(), {
        "train_active_windows_per_epoch": int(len(bundle.v5_rep_tr)),
        "train_neg_windows": int(len(bundle.v5_neg_tr)),
        "train_silence_windows": 400,
        "train_aw_weak_sets": int(len(aw_weak)),
        "val_metrics": val_metrics,
        "unseen_recofit_mmfit_test_metrics": test_metrics,
        "train_seconds": round(time.time() - t0, 1),
    }


def _verify_v5_coreml_applewatch_and_dead_zero(
    out_dir: Path,
    classes: List[str],
    aw_test: Sequence[Dict[str, Any]],
) -> Dict[str, Any]:
    """Verifies exported CoreML watchOS 10+ FP16 packages on unseen Apple Watch SE + dead-zero."""
    import coremltools as ct

    ml_cls = ct.models.MLModel(str(out_dir / "OpenExerciseClassifier.mlpackage"))
    ml_rep = ct.models.MLModel(str(out_dir / "OpenRepCounter.mlpackage"))

    dz_cls = ml_cls.predict({"imu_window": np.zeros((1, 12, CLS_WINDOW), dtype=np.float32)})
    dz_lg = dz_cls["logits"][0]
    dz_exps = np.exp(dz_lg - np.max(dz_lg))
    dz_probs = dz_exps / np.sum(dz_exps)
    dz_rep_out = ml_rep.predict({"imu_window": np.zeros((1, 8, REP_WINDOW), dtype=np.float32)})["rep_signal"][0]
    dz_rep_pred, dz_dens_sum, _ = count_reps_from_stitched(dz_rep_out[2], dz_rep_out[3], min_spacing=24, threshold=0.40)

    hits1, nans = 0, 0
    for r in aw_test:
        wins9 = extract_set_windows_for_cls(r["stream"], 5)
        ls = []
        for w in wins9:
            out = ml_cls.predict({"imu_window": stream9_to_cls12(w)[None, :, :]})
            if not (np.all(np.isfinite(out["logits"])) and np.all(np.isfinite(out["embedding"]))):
                nans += 1
            ls.append(out["logits"][0])
        if classes[int(np.argmax(np.mean(ls, axis=0)))] == r["exercise_id"]:
            hits1 += 1

    return {
        "coreml_aw_unseen_sets": len(aw_test),
        "coreml_aw_unseen_top1": round(hits1 / max(1, len(aw_test)), 4),
        "coreml_aw_nans": nans,
        "coreml_dead_zero_cls_non_ex_prob": round(float(dz_probs[-1]), 4),
        "coreml_dead_zero_cls_pred": classes[int(np.argmax(dz_probs))],
        "coreml_dead_zero_rep_dens_sum": round(float(dz_dens_sum), 5),
        "coreml_dead_zero_rep_pred": int(dz_rep_pred),
        "coreml_dead_zero_rep_finite": bool(np.all(np.isfinite(dz_rep_out))),
    }


def evaluate_safety_gates(
    base_bench: Dict[str, Any],
    v5_bench: Dict[str, Any],
    export_info: Dict[str, Any],
    v5_coreml_extra: Dict[str, Any],
) -> Tuple[Dict[str, bool], Dict[str, bool]]:
    """Computes strict independent per-model safety gates (Classifier V5 vs V4, RepCounter V5 vs V3.1)."""
    b_rf_cls = base_bench["recofit_mmfit_unseen"]["classifier"]
    v_rf_cls = v5_bench["recofit_mmfit_unseen"]["classifier"]
    b_rf_rep = base_bench["recofit_mmfit_unseen"]["rep_counter"]
    v_rf_rep = v5_bench["recofit_mmfit_unseen"]["rep_counter"]

    b_aw = base_bench["applewatch_se_unseen"]
    v_aw = v5_bench["applewatch_se_unseen"]
    v_rg = v5_bench["recgym_unseen"]
    v_wi = v5_bench["wisdm_unseen"]
    b_tw = base_bench["stress_tests"]["strap_twist_35deg"]
    v_tw = v5_bench["stress_tests"]["strap_twist_35deg"]
    v_dz = v5_bench["stress_tests"]["dead_zero_silence_rep"]
    cp = export_info["coreml_fp16_parity_on_real_test"]

    cls_gate = {
        "real_top1_ge_093": bool(v_rf_cls["top1"] >= 0.93),
        "real_top1_no_material_regression": bool(v_rf_cls["top1"] >= b_rf_cls["top1"] - 0.015),
        "aw_unseen_top1_massive_gain": bool(v_aw["top1"] > b_aw["top1"] + 0.30),
        "aw_false_ghost_rej_reduced": bool(v_aw["false_ghost_rejection_rate"] < b_aw["false_ghost_rejection_rate"]),
        "recgym_shared_f1_ge_092": bool(v_rg["shared_3_macro_f1"] >= 0.92),
        "l1_grav0_dead_zero_non_ex_ge_090": bool(v_rg["l1_grav0_safety"]["dead_zero_non_ex_prob"] >= 0.90),
        "l1_grav0_quiet_non_ex_ge_090": bool(v_rg["l1_grav0_safety"]["quiet_grav0_mean_non_ex_prob"] >= 0.90),
        "wisdm_ghost_fp_le_0015": bool(v_wi["confident_ghost_fp_rate_050"] <= 0.015),
        "strap_twist_35deg_improved": bool(v_tw["combined_twist35_top1"] > b_tw["combined_twist35_top1"]),
        "coreml_cls_under_1mb_and_zero_nans": bool(
            export_info["classifier_mlpackage_kb"] < 1024.0
            and cp["cls_nans"] == 0
            and cp["cls_zero_input_finite"]
            and v5_coreml_extra["coreml_aw_nans"] == 0
        ),
    }

    rep_gate = {
        "mmfit_mae_le_055": bool(v_rf_rep["per_dataset"]["mmfit"]["mae"] <= 0.55),
        "recofit_mmfit_no_material_regression": bool(v_rf_rep["mae_reps"] <= b_rf_rep["mae_reps"] + 0.10),
        "aw_rep_mae_improved_or_matched": bool(v_aw["rep_mae"] <= b_aw["rep_mae"]),
        "dead_zero_dens_lt_010_and_zero_reps": bool(v_dz["passes_dead_zero_gate"]),
        "coreml_dead_zero_rep_zero": bool(
            v5_coreml_extra["coreml_dead_zero_rep_pred"] == 0
            and v5_coreml_extra["coreml_dead_zero_rep_dens_sum"] < 0.10
            and v5_coreml_extra["coreml_dead_zero_rep_finite"]
            and cp["rep_nans"] == 0
        ),
    }
    return cls_gate, rep_gate


def main() -> None:
    parser = argparse.ArgumentParser(description="Train & 6-pillar A/B benchmark OpenMotra V5.0")
    parser.add_argument("--cls-epochs", type=int, default=36)
    parser.add_argument("--rep-epochs", type=int, default=26)
    parser.add_argument("--real-npz", type=Path, default=ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz")
    parser.add_argument("--aw-npz", type=Path, default=AW_DEFAULT_NPZ)
    parser.add_argument("--sim-v3-npz", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v3.npz")
    parser.add_argument("--sim-leg-npz", type=Path, default=ML_ROOT / "data" / "synthetic" / "biomech_sim_v4_legs.npz")
    parser.add_argument("--recgym-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "recgym_v4.npz")
    parser.add_argument("--wisdm-npz", type=Path, default=ML_ROOT / "data" / "processed_v4" / "wisdm_watch_v4.npz")
    parser.add_argument("--out", type=Path, default=ML_ROOT / "models_v5")
    parser.add_argument("--reuse-cls", action="store_true")
    parser.add_argument("--reuse-rep", action="store_true")
    args = parser.parse_args()

    device = select_device()
    args.out.mkdir(parents=True, exist_ok=True)
    print(f"[V{MODEL_VERSION}] Device={device} | Classes={len(V5_CLASSES_38)} | Staged Output={args.out}", flush=True)

    bundle = build_v5_datasets(
        real_npz=args.real_npz,
        aw_npz=args.aw_npz,
        sim_v3_npz=args.sim_v3_npz,
        sim_leg_npz=args.sim_leg_npz,
        recgym_npz=args.recgym_npz,
        wisdm_npz=args.wisdm_npz,
    )

    b_cls, b_rep, b_classes, b_temp = load_production_baseline()
    base_bench = evaluate_full_v5_6pillar_suite(
        "V4.0-Cls+V3.1-Rep", b_cls, b_rep, b_classes, b_temp,
        bundle.r_cls_test, bundle.r_rep_test, bundle.r_rest_test,
        bundle.aw_test, bundle.rg_test, bundle.wi_test, bundle.test_timelines, device,
    )
    print(
        f"[Baseline V4.0+V3.1] RecoFit+MM-Fit top1={base_bench['recofit_mmfit_unseen']['classifier']['top1']:.4f} "
        f"MAE={base_bench['recofit_mmfit_unseen']['rep_counter']['mae_reps']:.3f} | "
        f"AW unseen top1={base_bench['applewatch_se_unseen']['top1']:.4f} "
        f"ghost_rej={base_bench['applewatch_se_unseen']['false_ghost_rejection_rate']:.4f} "
        f"rep_MAE={base_bench['applewatch_se_unseen']['rep_mae']:.3f} | "
        f"L1 dz_nonex={base_bench['recgym_unseen']['l1_grav0_safety']['dead_zero_non_ex_prob']:.4f} | "
        f"Twist35={base_bench['stress_tests']['strap_twist_35deg']['combined_twist35_top1']:.4f} | "
        f"DeadZero_rep={base_bench['stress_tests']['dead_zero_silence_rep']['dead_zero_dens_sum']:.4f}",
        flush=True,
    )

    cls_ckpt = args.out / "classifier_v5.pt"
    if args.reuse_cls and cls_ckpt.exists():
        cblob = torch.load(cls_ckpt, map_location="cpu", weights_only=True)
        v5_cls = OpenExerciseClassifierV5(
            num_classes=len(V5_CLASSES_38), in_channels=12, embedding_dim=64,
            sub_centers=int(cblob.get("sub_centers", 3)), cos_scale=16.0,
        )
        v5_cls.load_state_dict(cblob["state_dict"])
        v5_cls.eval()
        v5_temp = float(cblob["temperature"])
        v5_cls_info: Dict[str, Any] = {"reused_checkpoint": str(cls_ckpt), "calibrated_temperature": v5_temp}
    else:
        v5_cls, v5_temp, v5_cls_info = train_classifier_v5(bundle, epochs=args.cls_epochs, device=device)
        torch.save({
            "model_version": MODEL_VERSION,
            "arch": "OpenExerciseClassifierV5",
            "sub_centers": 3,
            "state_dict": v5_cls.state_dict(),
            "temperature": float(v5_temp),
            "classes": V5_CLASSES_38,
        }, cls_ckpt)

    rep_ckpt = args.out / "repcounter_v5.pt"
    if args.reuse_rep and rep_ckpt.exists():
        rblob = torch.load(rep_ckpt, map_location="cpu", weights_only=True)
        v5_rep = OpenRepCounterV5(in_channels=8)
        v5_rep.load_state_dict(rblob["state_dict"])
        v5_rep.eval()
        v5_rep_info: Dict[str, Any] = {"reused_checkpoint": str(rep_ckpt)}
    else:
        v5_rep, v5_rep_info = train_repcounter_v5(bundle, epochs=args.rep_epochs, device=device)
        torch.save({
            "model_version": MODEL_VERSION,
            "arch": "OpenRepCounterV5",
            "state_dict": v5_rep.state_dict(),
        }, rep_ckpt)

    v5_bench = evaluate_full_v5_6pillar_suite(
        "V5.0-trihar", v5_cls, v5_rep, V5_CLASSES_38, v5_temp,
        bundle.r_cls_test, bundle.r_rep_test, bundle.r_rest_test,
        bundle.aw_test, bundle.rg_test, bundle.wi_test, bundle.test_timelines, device,
    )

    export_info = export_and_verify_coreml(
        classifier=v5_cls.cpu().eval(),
        temperature=v5_temp,
        rep_counter=v5_rep.cpu().eval(),
        classes=V5_CLASSES_38,
        test_cls_sets=bundle.v5_cls_test_real,
        test_rep_sets=bundle.r_rep_test,
        test_rest=bundle.r_rest_test,
        out_dir=args.out,
        app_models_dir=None,
        model_version=MODEL_VERSION,
        cls_description=(
            f"OpenMotra V5.0 TRI-HAR SO(3)-invariant {len(V5_CLASSES_38)}-class wrist-IMU CosFace classifier "
            f"+ 64-D embedding (12-ch drop-in, 3.2s, Apple Watch SE + RecoFit + MM-Fit + RecGym + WISDM + BiomechSim)"
        ),
        rep_description=(
            "OpenMotra V5.0 RMS-stabilized 1D GroupNorm U-Net wrist-IMU density-integral & peak rep counter "
            "(8-ch drop-in, 5.12s, dead-zero silence hardened + Apple Watch SE weak count supervision)"
        ),
        training_data=(
            "Apple Watch SE Whales1and2 (MIT) + RecoFit (CDLA-Permissive-2.0) + MM-Fit (MIT) "
            "+ RecGym (MIT) + WISDM (UCI) + BiomechSim V5"
        ),
    )
    v5_coreml_extra = _verify_v5_coreml_applewatch_and_dead_zero(args.out, V5_CLASSES_38, bundle.aw_test)
    export_info["coreml_v5_applewatch_and_dead_zero"] = v5_coreml_extra

    cls_gate, rep_gate = evaluate_safety_gates(base_bench, v5_bench, export_info, v5_coreml_extra)
    cls_pass = all(cls_gate.values())
    rep_pass = all(rep_gate.values())

    metadata = {
        "model_version": MODEL_VERSION,
        "num_classes": len(V5_CLASSES_38),
        "classes": V5_CLASSES_38,
        "calibrated_temperature": float(v5_temp),
        "classifier_mlpackage": "OpenExerciseClassifier.mlpackage",
        "repcounter_mlpackage": "OpenRepCounter.mlpackage",
        "classifier_mlpackage_kb": export_info["classifier_mlpackage_kb"],
        "repcounter_mlpackage_kb": export_info["repcounter_mlpackage_kb"],
        "combined_mlpackage_kb": export_info["combined_mlpackage_kb"],
        "classifier_gate_pass": cls_pass,
        "classifier_gate_checks": cls_gate,
        "repcounter_gate_pass": rep_pass,
        "repcounter_gate_checks": rep_gate,
        "promoted_to_app": False,
    }
    (args.out / "v5_metadata.json").write_text(json.dumps(metadata, indent=2), encoding="utf-8")

    report = {
        "model_version": MODEL_VERSION,
        "device": str(device),
        "baseline_v4_cls_v31_rep": base_bench,
        "v5_candidate": v5_bench,
        "v5_classifier_training": v5_cls_info,
        "v5_repcounter_training": v5_rep_info,
        "export": export_info,
        "classifier_gate_pass": cls_pass,
        "classifier_gate_checks": cls_gate,
        "repcounter_gate_pass": rep_pass,
        "repcounter_gate_checks": rep_gate,
        "promoted_to_app": False,
    }
    rep_path = args.out / "v5_benchmark_report.json"
    rep_path.write_text(json.dumps(report, indent=2), encoding="utf-8")

    print(
        f"\n[V5.0 Candidate] RecoFit+MM-Fit top1={v5_bench['recofit_mmfit_unseen']['classifier']['top1']:.4f} "
        f"MAE={v5_bench['recofit_mmfit_unseen']['rep_counter']['mae_reps']:.3f} | "
        f"AW unseen top1={v5_bench['applewatch_se_unseen']['top1']:.4f} "
        f"top3={v5_bench['applewatch_se_unseen']['top3']:.4f} "
        f"ghost_rej={v5_bench['applewatch_se_unseen']['false_ghost_rejection_rate']:.4f} "
        f"rep_MAE={v5_bench['applewatch_se_unseen']['rep_mae']:.3f} | "
        f"L1 dz_nonex={v5_bench['recgym_unseen']['l1_grav0_safety']['dead_zero_non_ex_prob']:.4f} | "
        f"Twist35={v5_bench['stress_tests']['strap_twist_35deg']['combined_twist35_top1']:.4f} | "
        f"DeadZero_rep={v5_bench['stress_tests']['dead_zero_silence_rep']['dead_zero_dens_sum']:.4f}",
        flush=True,
    )
    print(f"=== V5 CLS GATE PASS={cls_pass} {cls_gate} ===", flush=True)
    print(f"=== V5 REP GATE PASS={rep_pass} {rep_gate} ===", flush=True)
    print(f"=== STAGED REPORT -> {rep_path} ===", flush=True)


if __name__ == "__main__":
    main()
