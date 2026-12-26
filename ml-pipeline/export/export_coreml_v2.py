"""
CoreML watchOS 10+ FP16 & ONNX export + real held-out unseen-subject parity verifier for OpenMotra.
Shares canonical feature transforms, sliding-window Hann stitching, and rest-gating with `features.py`.
"""

from __future__ import annotations

import json
import shutil
from pathlib import Path
from typing import List, Optional

import numpy as np
import torch
import torch.nn as nn

from features import (
    CLS_WINDOW,
    HANN_W,
    REP_WINDOW,
    build_rep_window_slices,
    count_reps_from_stitched,
    extract_set_windows_for_cls,
    is_watch_ghost_rejected,
    stitch_rep_predictions,
    stream6_to_rep8,
    stream9_to_cls12,
)
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter


class CalibratedClassifierExport(nn.Module):
    def __init__(self, base: OpenExerciseClassifier, temperature: float):
        super().__init__()
        self.base = base
        self.temperature = float(temperature)

    def forward(self, imu_window: torch.Tensor):
        logits, emb = self.base.forward_with_embedding(imu_window, temperature=self.temperature)
        return logits, emb


def export_and_verify_coreml(
    classifier: OpenExerciseClassifier,
    temperature: float,
    rep_counter: OpenRepCounter,
    classes: List[str],
    test_cls_sets: List[dict],
    test_rep_sets: List[dict],
    test_rest: List[np.ndarray],
    out_dir: Path,
    app_models_dir: Optional[Path],
    model_version: str = "2.0",
    cls_description: Optional[str] = None,
    rep_description: Optional[str] = None,
    training_data: Optional[str] = None,
) -> dict:
    import coremltools as ct

    out_dir.mkdir(parents=True, exist_ok=True)
    dummy_cls = torch.randn(1, 12, CLS_WINDOW)
    dummy_rep = torch.randn(1, 8, REP_WINDOW)

    train_data_str = training_data or "Microsoft RecoFit (CDLA-Permissive-2.0) + MM-Fit (MIT)"
    cls_desc = cls_description or (
        f"OpenMotra V{model_version} {len(classes)}-class wrist-IMU CosFace classifier + 64-D embedding "
        f"(12-ch, {CLS_WINDOW / 50.0:.2f}s)"
    )
    rep_desc = rep_description or (
        f"OpenMotra V{model_version} 1D GroupNorm U-Net wrist-IMU density-integral & peak rep counter "
        f"(8-ch, {REP_WINDOW / 50.0:.2f}s)"
    )

    wrapped_cls = CalibratedClassifierExport(classifier.eval(), temperature).eval()
    torch.onnx.export(
        wrapped_cls, dummy_cls, str(out_dir / "OpenExerciseClassifier.onnx"),
        input_names=["imu_window"], output_names=["logits", "embedding"], opset_version=18,
    )
    torch.onnx.export(
        rep_counter.eval(), dummy_rep, str(out_dir / "OpenRepCounter.onnx"),
        input_names=["imu_window"], output_names=["rep_signal"], opset_version=18,
    )

    ep_cls = torch.export.export(wrapped_cls, (dummy_cls,)).run_decompositions({})
    ml_cls = ct.convert(
        ep_cls,
        inputs=[ct.TensorType(name="imu_window", shape=dummy_cls.shape, dtype=np.float32)],
        outputs=[
            ct.TensorType(name="logits", dtype=np.float32),
            ct.TensorType(name="embedding", dtype=np.float32),
        ],
        minimum_deployment_target=ct.target.watchOS10,
        compute_precision=ct.precision.FLOAT16,
    )
    ml_cls.author = "OpenMotra Contributors (GPLv3)"
    ml_cls.short_description = cls_desc
    ml_cls.user_defined_metadata["model_version"] = model_version
    ml_cls.user_defined_metadata["input_channels"] = "12"
    ml_cls.user_defined_metadata["window_frames"] = str(CLS_WINDOW)
    ml_cls.user_defined_metadata["class_labels"] = json.dumps(classes)
    ml_cls.user_defined_metadata["embedding_dim"] = "64"
    ml_cls.user_defined_metadata["calibrated_temperature"] = str(temperature)
    ml_cls.user_defined_metadata["training_data"] = train_data_str
    cls_pkg = out_dir / "OpenExerciseClassifier.mlpackage"
    if cls_pkg.exists():
        shutil.rmtree(cls_pkg)
    ml_cls.save(str(cls_pkg))

    ep_rep = torch.export.export(rep_counter.eval(), (dummy_rep,)).run_decompositions({})
    ml_rep = ct.convert(
        ep_rep,
        inputs=[ct.TensorType(name="imu_window", shape=dummy_rep.shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="rep_signal", dtype=np.float32)],
        minimum_deployment_target=ct.target.watchOS10,
        compute_precision=ct.precision.FLOAT16,
    )
    ml_rep.author = "OpenMotra Contributors (GPLv3)"
    ml_rep.short_description = rep_desc
    ml_rep.user_defined_metadata["model_version"] = model_version
    ml_rep.user_defined_metadata["input_channels"] = "8"
    ml_rep.user_defined_metadata["window_frames"] = str(REP_WINDOW)
    ml_rep.user_defined_metadata["output_channels"] = "sin,cos,peak_prob,rep_density,active_prob"
    ml_rep.user_defined_metadata["training_data"] = train_data_str
    rep_pkg = out_dir / "OpenRepCounter.mlpackage"
    if rep_pkg.exists():
        shutil.rmtree(rep_pkg)
    ml_rep.save(str(rep_pkg))

    # Real held-out FP16 CoreML parity check (both classifier & rep counter on unseen human test sets)
    cls_hits, cls_nans = 0, 0
    cls_max_diff = 0.0
    sample_cls = test_cls_sets[:80]
    for item in sample_cls:
        wins9 = extract_set_windows_for_cls(item["stream"], 3)
        ls = []
        for w in wins9:
            x12 = stream9_to_cls12(w)[None, :, :]
            out = ml_cls.predict({"imu_window": x12})
            lg = out["logits"][0]
            eb = out["embedding"][0]
            if not (np.all(np.isfinite(lg)) and np.all(np.isfinite(eb))):
                cls_nans += 1
            with torch.no_grad():
                pt_lg, _ = wrapped_cls(torch.from_numpy(x12))
                cls_max_diff = max(cls_max_diff, float(np.max(np.abs(lg - pt_lg[0].numpy()))))
            ls.append(lg)
        if int(np.argmax(np.mean(ls, axis=0))) == item["label"]:
            cls_hits += 1

    z_out = ml_cls.predict({"imu_window": np.zeros((1, 12, CLS_WINDOW), dtype=np.float32)})
    z_ok = bool(np.all(np.isfinite(z_out["logits"])) and np.all(np.isfinite(z_out["embedding"])))

    rep_errs, rep_nans = [], 0
    rep_max_diff = 0.0
    for item in test_rep_sets[:60]:
        st6 = item["stream6"]
        T = st6.shape[1]
        starts, batch = build_rep_window_slices(st6, rep_window=REP_WINDOW)
        preds = []
        for w_idx in range(batch.shape[0]):
            x8 = batch[w_idx:w_idx + 1]
            out = ml_rep.predict({"imu_window": x8})["rep_signal"][0]
            if not np.all(np.isfinite(out)):
                rep_nans += 1
            if w_idx == 0:
                with torch.no_grad():
                    pt_out = rep_counter(torch.from_numpy(x8))[0].numpy()
                    rep_max_diff = max(rep_max_diff, float(np.max(np.abs(out - pt_out))))
            preds.append(out)
        peak_p, density, _ = stitch_rep_predictions(starts, np.stack(preds, axis=0), T, rep_window=REP_WINDOW, hann_w=HANN_W)
        pred, _, _ = count_reps_from_stitched(peak_p, density, min_spacing=24, threshold=0.40)
        rep_errs.append(abs(pred - item["reps"]))

    rest_fp_coreml = 0
    for rs in test_rest[:80]:
        out = ml_rep.predict({"imu_window": stream6_to_rep8(rs)[None, :, :]})["rep_signal"][0]
        if not np.all(np.isfinite(out)):
            rep_nans += 1
        pred, _, _ = count_reps_from_stitched(out[2], out[3], min_spacing=24, threshold=0.40)
        if pred > 0:
            rest_fp_coreml += 1

    non_ex_idx = len(classes) - 1
    non_ex_items = [x for x in test_cls_sets if x["label"] == non_ex_idx][:100]
    combined_ghosts = 0
    for item in non_ex_items:
        st = item["stream"]
        wins9 = extract_set_windows_for_cls(st, 3)
        ls = [ml_cls.predict({"imu_window": stream9_to_cls12(w)[None, :, :]})["logits"][0] for w in wins9]
        mean_lg = np.mean(ls, axis=0)
        exps = np.exp(mean_lg - np.max(mean_lg))
        probs = exps / np.sum(exps)
        non_ex_p = float(probs[non_ex_idx])

        st6 = st[0:6, :REP_WINDOW]
        if st6.shape[1] < REP_WINDOW:
            st6 = np.pad(st6, ((0, 0), (0, REP_WINDOW - st6.shape[1])), mode="constant")
        rep_out = ml_rep.predict({"imu_window": stream6_to_rep8(st6)[None, :, :]})["rep_signal"][0]
        rep_pred, dens_sum, _ = count_reps_from_stitched(rep_out[2], rep_out[3], min_spacing=24, threshold=0.40)

        if not is_watch_ghost_rejected(non_ex_p, rep_pred, dens_sum):
            combined_ghosts += 1

    def dir_size_kb(p: Path) -> float:
        return round(sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) / 1024.0, 1)

    export_info = {
        "model_version": model_version,
        "classifier_mlpackage_kb": dir_size_kb(cls_pkg),
        "repcounter_mlpackage_kb": dir_size_kb(rep_pkg),
        "combined_mlpackage_kb": round(dir_size_kb(cls_pkg) + dir_size_kb(rep_pkg), 1),
        "coreml_fp16_parity_on_real_test": {
            "cls_sample_sets": len(sample_cls),
            "cls_coreml_top1": round(cls_hits / max(1, len(sample_cls)), 4),
            "cls_max_abs_diff_vs_fp32": round(cls_max_diff, 5),
            "cls_nans": cls_nans,
            "cls_zero_input_finite": z_ok,
            "rep_sample_sets": len(rep_errs),
            "rep_coreml_mae": round(float(np.mean(rep_errs)), 3) if rep_errs else None,
            "rep_coreml_oboa": round(float(np.mean([e <= 1 for e in rep_errs])), 4) if rep_errs else None,
            "rep_coreml_rest_fp_rate": round(rest_fp_coreml / max(1, len(test_rest[:80])), 4),
            "rep_max_abs_diff_vs_fp32": round(rep_max_diff, 5),
            "rep_nans": rep_nans,
            "combined_unseen_non_exercise_ghost_rate": round(combined_ghosts / max(1, len(non_ex_items)), 4),
        },
    }

    if app_models_dir is not None:
        app_models_dir.mkdir(parents=True, exist_ok=True)
        for src_pkg in (cls_pkg, rep_pkg):
            dst_pkg = app_models_dir / src_pkg.name
            if dst_pkg.exists():
                shutil.rmtree(dst_pkg)
            shutil.copytree(src_pkg, dst_pkg)
        print(f"Installed V{model_version} CoreML packages -> {app_models_dir}", flush=True)

    return export_info
