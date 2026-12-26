"""
Live Neural Evaluation & Real-Human IMU Comparison Bridge for the Biomechanical Simulator.

Loads OpenMotra's trained PyTorch checkpoints (explicit `"v2"`, `"v3"`, or `"auto"`) safely using
`weights_only=True`, shares exact feature & Hann-stitching math with `features.py` and
`CoreMLKineticModelBridge.swift`, and indexes real unseen human smartwatch traces from
`real_imu_sets_v2.npz` for live side-by-side comparison.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

import numpy as np
import torch
import torch.nn.functional as F

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from features import (
    HANN_W,
    REP_WINDOW,
    build_rep_window_slices,
    count_reps_from_stitched,
    extract_set_windows_for_cls,
    stitch_rep_predictions,
    stream9_to_cls12,
)
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter
from .dataset_builder import extract_active_crop
from .kinematics import SimulationResult

CLASSES_18: List[str] = [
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
    "non_exercise",
]


def _load_trusted_checkpoint(path: Path, artifacts_dir: Path) -> Dict[str, Any]:
    """Loads a PyTorch checkpoint strictly inside `artifacts_dir` with `weights_only=True`."""
    resolved = path.resolve()
    art_resolved = artifacts_dir.resolve()
    if not resolved.is_relative_to(art_resolved):
        raise ValueError(f"Refusing to load checkpoint outside artifacts directory: {resolved}")
    return torch.load(resolved, map_location="cpu", weights_only=True)


class LiveKineticEvaluator:
    """Evaluator holding trained OpenMotra models (`v2`, `v3`, or `auto`) and real human references."""

    def __init__(self, model_version: str = "auto") -> None:
        if model_version not in ("auto", "v2", "v3"):
            raise ValueError(f"Unsupported model_version: {model_version!r} (expected 'auto', 'v2', or 'v3')")
        self.requested_version: str = model_version
        self.model_version: str = "unavailable"
        self.classifier: Optional[OpenExerciseClassifier] = None
        self.temperature: float = 1.0
        self.rep_counter: Optional[OpenRepCounter] = None
        self.classes: List[str] = list(CLASSES_18)
        self.real_samples_by_class: Dict[str, List[Dict[str, Any]]] = {}
        self.real_stats_by_class: Dict[str, Dict[str, Any]] = {}
        self._load_models(model_version)
        self._load_real_references()

    def _resolve_artifact_paths(self, mode: str) -> tuple[Path, Path, Path, str]:
        art = ML_ROOT / "artifacts"
        v3_ready = (art / "classifier_v3.pt").exists() and (art / "repcounter_v3.pt").exists()
        use_v3 = (mode == "v3") or (mode == "auto" and v3_ready)
        if use_v3:
            return (
                art / "classifier_v3.pt",
                art / "repcounter_v3.pt",
                art / "training_report_v3.json",
                "3.1-hybrid",
            )
        return (
            art / "classifier_v2.pt",
            art / "repcounter_v2.pt",
            art / "training_report_v2.json",
            "2.0",
        )

    def _load_models(self, mode: str) -> None:
        art = ML_ROOT / "artifacts"
        cls_path, rep_path, rep_json, fallback_ver = self._resolve_artifact_paths(mode)
        detected_ver = fallback_ver

        if rep_json.exists():
            try:
                meta = json.loads(rep_json.read_text(encoding="utf-8"))
                if "classes" in meta:
                    self.classes = list(meta["classes"])
                if "model_version" in meta:
                    detected_ver = str(meta["model_version"])
            except (OSError, json.JSONDecodeError, TypeError):
                pass

        if cls_path.exists():
            try:
                blob = _load_trusted_checkpoint(cls_path, art)
                if "classes" in blob:
                    self.classes = list(blob["classes"])
                if "model_version" in blob:
                    detected_ver = str(blob["model_version"])
                m = OpenExerciseClassifier(
                    num_classes=len(self.classes), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0
                )
                m.load_state_dict(blob["state_dict"])
                m.eval()
                self.classifier = m
                self.temperature = float(blob.get("temperature", 1.0))
            except (OSError, RuntimeError, KeyError, ValueError):
                self.classifier = None

        if rep_path.exists():
            try:
                blob = _load_trusted_checkpoint(rep_path, art)
                r = OpenRepCounter(in_channels=8)
                r.load_state_dict(blob["state_dict"])
                r.eval()
                self.rep_counter = r
            except (OSError, RuntimeError, KeyError, ValueError):
                self.rep_counter = None

        if self.classifier is not None and self.rep_counter is not None:
            self.model_version = detected_ver

    def _load_real_references(self) -> None:
        candidates = [
            ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz",
            ML_ROOT / "data" / "processed" / "real_imu_sets_v2.npz",
        ]
        npz_path = next((p for p in candidates if p.exists()), None)
        if npz_path is None:
            return
        try:
            z = np.load(npz_path, allow_pickle=True)
            streams = z["streams"]
            ex_ids = z["exercise_ids"]
            datasets = z["datasets"]
            subjects = z["subjects"]
            reps = z["reps"]
            neg = z["neg_streams"]
            neg_ds = z["neg_datasets"]

            for ex in self.classes:
                if ex == "non_exercise":
                    mm = np.where(neg_ds == "mmfit")[0]
                    use = mm if len(mm) > 0 else np.arange(len(neg))
                    samples = [
                        {"dataset": str(neg_ds[int(idx)]), "subject": "rest", "reps": 0, "stream9": neg[int(idx)].astype(np.float32)}
                        for idx in use[:6]
                    ]
                    self.real_samples_by_class[ex] = samples
                    self.real_stats_by_class[ex] = self._compute_group_stats([s["stream9"] for s in samples], "mmfit")
                    continue

                all_idx = [i for i, e in enumerate(ex_ids) if str(e) == ex]
                if not all_idx:
                    continue
                mm_idx = [i for i in all_idx if str(datasets[i]) == "mmfit"]
                use_idx = mm_idx if len(mm_idx) >= 5 else all_idx
                ds_label = "mmfit" if mm_idx and use_idx is mm_idx else str(datasets[use_idx[0]])

                stat_streams = [streams[i].astype(np.float32) for i in use_idx[:60]]
                self.real_stats_by_class[ex] = self._compute_group_stats(stat_streams, ds_label)

                ranked = sorted(use_idx, key=lambda i: abs(int(reps[i]) - 10))
                self.real_samples_by_class[ex] = [
                    {
                        "dataset": str(datasets[i]),
                        "subject": str(subjects[i]),
                        "reps": int(reps[i]),
                        "stream9": streams[i].astype(np.float32),
                    }
                    for i in ranked[:6]
                ]
        except (OSError, KeyError, ValueError):
            pass

    @staticmethod
    def _compute_group_stats(streams: List[np.ndarray], dataset: str) -> Dict[str, Any]:
        if not streams:
            return {}
        grav_m = np.mean([s[6:9].mean(axis=1) for s in streams], axis=0)
        grav_s = np.mean([s[6:9].std(axis=1) for s in streams], axis=0)
        acc_rms = np.mean([np.sqrt(np.mean(s[0:3] ** 2, axis=1)) for s in streams], axis=0)
        gyr_rms = np.mean([np.sqrt(np.mean(s[3:6] ** 2, axis=1)) for s in streams], axis=0)
        acc_total = float(np.mean([np.sqrt(np.mean(np.sum(s[0:3] ** 2, axis=0))) for s in streams]))
        gyr_total = float(np.mean([np.sqrt(np.mean(np.sum(s[3:6] ** 2, axis=0))) for s in streams]))
        return {
            "dataset": dataset,
            "count": len(streams),
            "grav_mean": [round(float(x), 3) for x in grav_m],
            "grav_std": [round(float(x), 3) for x in grav_s],
            "acc_rms": [round(float(x), 3) for x in acc_rms],
            "gyr_rms": [round(float(x), 3) for x in gyr_rms],
            "acc_mag_rms": round(acc_total, 3),
            "gyr_mag_rms": round(gyr_total, 3),
        }

    def infer_stream(self, canonical9: np.ndarray, active_mask: Optional[np.ndarray] = None) -> Dict[str, Any]:
        """Runs OpenExerciseClassifier + OpenRepCounter using exact Swift/training post-processing."""
        out: Dict[str, Any] = {"available": False, "model_version": self.model_version}
        if self.classifier is None or self.rep_counter is None:
            return out

        out["available"] = True
        cls_stream = extract_active_crop(canonical9, active_mask, min_frames=80) if active_mask is not None else canonical9

        wins9 = extract_set_windows_for_cls(cls_stream, n_windows=5)
        wins12 = np.stack([stream9_to_cls12(w) for w in wins9], axis=0)
        with torch.no_grad():
            logits, embs = self.classifier.forward_with_embedding(
                torch.from_numpy(wins12), temperature=self.temperature
            )
            probs = F.softmax(logits.mean(dim=0), dim=0).numpy()
            top_idx = np.argsort(probs)[::-1][:3]
            out["top3"] = [
                {"class_id": self.classes[int(i)], "prob": round(float(probs[int(i)]), 4)}
                for i in top_idx
            ]
            out["embedding_norm"] = round(float(torch.norm(embs.mean(dim=0)).item()), 4)

        T = canonical9.shape[1]
        starts, batch = build_rep_window_slices(canonical9[0:6], rep_window=REP_WINDOW)
        with torch.no_grad():
            preds = self.rep_counter(torch.from_numpy(batch)).numpy()

        peak_p, density, active_p = stitch_rep_predictions(starts, preds, T, rep_window=REP_WINDOW, hann_w=HANN_W)
        final_reps, dens_sum, pk_cnt = count_reps_from_stitched(peak_p, density, min_spacing=24, threshold=0.40)

        out["predicted_reps_float"] = round(dens_sum, 2)
        out["predicted_reps_int"] = int(final_reps)
        out["predicted_peaks_int"] = int(pk_cnt)
        out["density_curve"] = np.round(density.astype(np.float64), 4).tolist()
        out["active_curve"] = np.round(active_p.astype(np.float64), 3).tolist()
        out["peak_curve"] = np.round(peak_p.astype(np.float64), 3).tolist()
        return out

    def evaluate_simulation(self, sim: SimulationResult, real_sample_idx: int = 0) -> Dict[str, Any]:
        """Evaluates both Left & Right Watch tracks and returns real-human comparison data."""
        right_mask = (
            sim.targets5_right[4]
            if (sim.active_arms == "alternating" and sim.targets5_right is not None)
            else sim.active_mask
        )
        left_eval = self.infer_stream(sim.left_watch.canonical9, sim.active_mask)
        right_eval = self.infer_stream(sim.right_watch.canonical9, right_mask)

        mask_l = sim.active_mask > 0.5
        mask_r = right_mask > 0.5
        s_l = sim.left_watch.canonical9[:, mask_l] if np.sum(mask_l) >= 25 else sim.left_watch.canonical9
        s_r = sim.right_watch.canonical9[:, mask_r] if np.sum(mask_r) >= 25 else sim.right_watch.canonical9
        sim_stats_l = self._compute_group_stats([s_l], "sim_left")
        sim_stats_r = self._compute_group_stats([s_r], "sim_right")

        real_ref = None
        real_stats = None
        match_id = sim.real_dataset_match
        if match_id and match_id in self.real_samples_by_class:
            pool = self.real_samples_by_class[match_id]
            if pool:
                picked = pool[real_sample_idx % len(pool)]
                st = picked["stream9"]
                real_ref = {
                    "class_id": match_id,
                    "dataset": picked["dataset"],
                    "subject": picked["subject"],
                    "reps": picked["reps"],
                    "sample_count": len(pool),
                    "sample_index": real_sample_idx % len(pool),
                    "length": int(st.shape[1]),
                    "stream9": np.round(st.astype(np.float64), 4).tolist(),
                }
            real_stats = self.real_stats_by_class.get(match_id)

        return {
            "model_version": self.model_version,
            "num_classes": len(self.classes),
            "left_eval": left_eval,
            "right_eval": right_eval,
            "sim_stats_left": sim_stats_l,
            "sim_stats_right": sim_stats_r,
            "real_stats": real_stats,
            "real_reference": real_ref,
        }


_EVALUATOR: Optional[LiveKineticEvaluator] = None


def get_evaluator(model_version: str = "auto") -> LiveKineticEvaluator:
    global _EVALUATOR
    if _EVALUATOR is None or _EVALUATOR.requested_version != model_version:
        _EVALUATOR = LiveKineticEvaluator(model_version=model_version)
    return _EVALUATOR
