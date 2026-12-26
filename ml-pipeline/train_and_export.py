#!/usr/bin/env python3
"""
Reproducible training and CoreML/ONNX export script for OpenMotra's 24-class Stage-B models:
1. OpenExerciseClassifier (<300 KB fp16): Free weights (8) + Guided Gym Machines & Smith (10) +
   Cable Machines (4) + Bodyweight (2), incorporating 3D wobble, rail end-stop impulse, and
   concentric/eccentric tension symmetry.
2. OpenRepCounter (<150 KB fp16): Dilated TCN for continuous 50 Hz rep-phase & rep-peak detection.

Usage:
  uv run python train_and_export.py --synthetic-bootstrap --epochs 18 --out artifacts/
"""

from __future__ import annotations

import argparse
import csv
import math
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, TensorDataset

from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter

CANONICAL_EXERCISES: List[str] = [
    # Free weights (8)
    "barbell_bench_press",
    "dumbbell_bicep_curl",
    "overhead_press",
    "barbell_back_squat",
    "lateral_raise",
    "barbell_row",
    "romanian_deadlift",
    "kettlebell_swing",
    # Guided gym machines & Smith machines (10)
    "machine_chest_press",
    "pec_deck",
    "machine_shoulder_press",
    "chest_supported_row",
    "machine_preacher_curl",
    "machine_tricep_extension",
    "hack_squat",
    "leg_press",
    "smith_bench_press",
    "smith_squat",
    # Cable machines (4)
    "lat_pulldown",
    "seated_cable_row",
    "cable_chest_fly",
    "tricep_pushdown",
    # Bodyweight (2)
    "push_up",
    "pull_up",
]

# Tuple: (accel_axis, accel_amp_g, gyro_axis, gyro_amp_rads, off_axis_wobble, end_stop_impulse, harmonic_asym)
# Matches WearableBridge/SyntheticWorkoutGenerator.swift physics exactly for clean domain alignment.
PROFILES: Dict[str, Tuple[np.ndarray, float, np.ndarray, float, float, float, float]] = {
    # Free weights
    "barbell_bench_press": (np.array([0.08, 0.12, 0.99]), 0.62, np.array([0.95, 0.25, 0.15]), 0.92, 0.17, 0.05, 0.21),
    "dumbbell_bicep_curl": (np.array([0.12, 0.80, 0.58]), 0.52, np.array([0.98, 0.10, 0.12]), 2.35, 0.16, 0.04, 0.20),
    "overhead_press": (np.array([0.06, 0.99, 0.10]), 0.74, np.array([0.65, 0.15, 0.74]), 0.95, 0.18, 0.05, 0.22),
    "barbell_back_squat": (np.array([0.15, 0.96, 0.20]), 0.58, np.array([0.45, 0.30, 0.84]), 0.55, 0.16, 0.06, 0.19),
    "lateral_raise": (np.array([0.70, 0.70, 0.10]), 0.55, np.array([0.15, 0.25, 0.96]), 2.10, 0.15, 0.04, 0.19),
    "barbell_row": (np.array([0.10, 0.72, -0.68]), 0.65, np.array([0.88, 0.35, 0.31]), 1.35, 0.17, 0.06, 0.20),
    "romanian_deadlift": (np.array([0.05, 0.88, 0.47]), 0.56, np.array([0.90, 0.20, 0.38]), 0.72, 0.15, 0.05, 0.22),
    "kettlebell_swing": (np.array([0.08, 0.65, 0.75]), 1.05, np.array([0.99, 0.08, 0.10]), 2.95, 0.14, 0.06, 0.24),
    # Guided machines & Smith
    "machine_chest_press": (np.array([0.10, 0.22, 0.97]), 0.60, np.array([0.92, 0.18, 0.15]), 0.38, 0.018, 0.34, 0.09),
    "pec_deck": (np.array([0.86, 0.12, 0.49]), 0.48, np.array([0.12, 0.94, 0.32]), 1.15, 0.020, 0.32, 0.08),
    "machine_shoulder_press": (np.array([0.12, 0.98, 0.08]), 0.68, np.array([0.28, 0.18, 0.94]), 0.35, 0.016, 0.36, 0.09),
    "chest_supported_row": (np.array([0.08, 0.28, -0.95]), 0.58, np.array([0.94, 0.22, 0.25]), 0.42, 0.020, 0.33, 0.09),
    "machine_preacher_curl": (np.array([0.06, 0.72, -0.69]), 0.46, np.array([0.99, 0.05, 0.05]), 1.78, 0.017, 0.30, 0.08),
    "machine_tricep_extension": (np.array([0.12, -0.95, 0.28]), 0.50, np.array([0.97, 0.12, 0.10]), 1.62, 0.018, 0.32, 0.08),
    "hack_squat": (np.array([0.06, 0.80, 0.59]), 0.54, np.array([0.25, 0.25, 0.93]), 0.24, 0.015, 0.38, 0.10),
    "leg_press": (np.array([0.08, 0.45, 0.89]), 0.44, np.array([0.75, 0.35, 0.55]), 0.22, 0.015, 0.39, 0.10),
    "smith_bench_press": (np.array([0.02, 0.04, 0.99]), 0.62, np.array([0.97, 0.12, 0.10]), 0.30, 0.016, 0.35, 0.10),
    "smith_squat": (np.array([0.03, 0.99, 0.06]), 0.58, np.array([0.40, 0.22, 0.89]), 0.25, 0.016, 0.36, 0.10),
    # Cable machines
    "lat_pulldown": (np.array([0.22, -0.94, 0.25]), 0.64, np.array([0.72, 0.45, 0.52]), 1.48, 0.072, 0.12, 0.04),
    "seated_cable_row": (np.array([0.08, 0.14, -0.98]), 0.56, np.array([0.84, 0.30, 0.44]), 0.92, 0.068, 0.11, 0.04),
    "cable_chest_fly": (np.array([0.82, -0.18, 0.54]), 0.52, np.array([0.22, 0.88, 0.42]), 1.38, 0.076, 0.10, 0.05),
    "tricep_pushdown": (np.array([0.18, -0.82, -0.54]), 0.48, np.array([0.96, 0.15, 0.22]), 2.20, 0.066, 0.12, 0.04),
    # Bodyweight
    "push_up": (np.array([0.12, -0.22, 0.97]), 0.50, np.array([0.80, 0.40, 0.44]), 0.60, 0.10, 0.08, 0.15),
    "pull_up": (np.array([0.08, 0.95, 0.28]), 0.66, np.array([0.88, 0.30, 0.36]), 0.78, 0.11, 0.09, 0.16),
}


def orthogonal_basis(axis: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    ref = np.array([1.0, 0.0, 0.0]) if abs(axis[0]) < 0.8 else np.array([0.0, 1.0, 0.0])
    u = np.cross(axis, ref)
    u = u / np.linalg.norm(u)
    v = np.cross(axis, u)
    v = v / np.linalg.norm(v)
    return u, v


def random_small_rotation(rng: np.random.Generator, max_deg: float = 12.0) -> np.ndarray:
    angles = rng.uniform(-math.radians(max_deg), math.radians(max_deg), size=3)
    cx, cy, cz = np.cos(angles)
    sx, sy, sz = np.sin(angles)
    rx = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]])
    ry = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]])
    rz = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]])
    return rz @ ry @ rx


def synthesize_stream(
    rng: np.random.Generator,
    ex_id: str,
    t: np.ndarray,
    max_rot_deg: float = 12.0,
) -> Tuple[np.ndarray, np.ndarray]:
    a_axis, a_amp, g_axis, g_amp, wobble, end_stop, asym = PROFILES[ex_id]
    a_axis = a_axis / np.linalg.norm(a_axis)
    g_axis = g_axis / np.linalg.norm(g_axis)
    rot = random_small_rotation(rng, max_deg=max_rot_deg)

    ra = rot @ a_axis
    rg = rot @ g_axis
    au, av = orthogonal_basis(ra)
    gu, gv = orthogonal_basis(rg)

    rep_dur = rng.uniform(1.25, 2.9)
    phase0 = rng.uniform(0, 2 * math.pi)
    amp_scale = rng.uniform(0.76, 1.28)
    gyro_scale = rng.uniform(0.76, 1.28)
    w_scale = rng.uniform(0.80, 1.25)

    phase = phase0 + (2.0 * math.pi / rep_dur) * t
    sin_p = np.sin(phase)
    a_wave = sin_p + asym * np.sin(2.0 * phase)
    es_wave = end_stop * (np.power(sin_p, 10) * np.where(sin_p >= 0, 1.0, -1.0))
    g_wave = np.cos(phase)

    sway_u = wobble * w_scale * a_amp * np.sin(t * rng.uniform(5.8, 7.6) + rng.uniform(0, 6.2))
    sway_v = wobble * w_scale * a_amp * np.cos(t * rng.uniform(7.5, 9.5) + rng.uniform(0, 6.2))
    g_sway_u = wobble * w_scale * 1.4 * np.cos(t * rng.uniform(6.0, 8.0) + rng.uniform(0, 6.2))
    g_sway_v = wobble * w_scale * 1.4 * np.sin(t * rng.uniform(8.2, 10.2) + rng.uniform(0, 6.2))

    accel = (
        np.outer(ra, a_amp * amp_scale * (a_wave + es_wave))
        + np.outer(au, sway_u)
        + np.outer(av, sway_v)
        + rng.normal(0, 0.018, (3, len(t)))
    )
    gyro = (
        np.outer(rg, g_amp * gyro_scale * g_wave)
        + np.outer(gu, g_sway_u)
        + np.outer(gv, g_sway_v)
        + rng.normal(0, 0.038, (3, len(t)))
    )
    return np.vstack([accel, gyro]).astype(np.float32), phase


def generate_classifier_windows(
    samples_per_class: int = 240,
    window_len: int = 100,
    sample_rate_hz: float = 50.0,
    seed: int = 42,
) -> Tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(seed)
    xs: List[np.ndarray] = []
    ys: List[int] = []
    t = np.arange(window_len) / sample_rate_hz

    for label_idx, ex_id in enumerate(CANONICAL_EXERCISES):
        for _ in range(samples_per_class):
            stream, _ = synthesize_stream(rng, ex_id, t, max_rot_deg=11.0)
            xs.append(stream)
            ys.append(label_idx)

    return np.stack(xs), np.array(ys, dtype=np.int64)


def generate_rep_counter_windows(
    num_samples: int = 2000,
    window_len: int = 250,
    sample_rate_hz: float = 50.0,
    seed: int = 101,
) -> Tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(seed)
    xs: List[np.ndarray] = []
    ys: List[np.ndarray] = []
    t = np.arange(window_len) / sample_rate_hz

    for i in range(num_samples):
        if rng.random() < 0.14:
            accel = rng.normal(0, 0.025, (3, window_len))
            gyro = rng.normal(0, 0.05, (3, window_len))
            xs.append(np.vstack([accel, gyro]).astype(np.float32))
            ys.append(np.zeros((3, window_len), dtype=np.float32))
            continue

        ex_id = CANONICAL_EXERCISES[i % len(CANONICAL_EXERCISES)]
        stream, phase = synthesize_stream(rng, ex_id, t, max_rot_deg=20.0)
        wrapped = np.angle(np.exp(1j * (phase - math.pi / 2.0)))
        peak_prob = np.exp(-0.5 * (wrapped / 0.28) ** 2)
        target = np.vstack([np.sin(phase), np.cos(phase), peak_prob]).astype(np.float32)
        xs.append(stream)
        ys.append(target)

    return np.stack(xs), np.stack(ys)


def load_user_csv_dir(csv_dir: Path, window_len: int = 100, stride: int = 50) -> Tuple[np.ndarray, np.ndarray]:
    xs: List[np.ndarray] = []
    ys: List[int] = []
    label_map = {name: i for i, name in enumerate(CANONICAL_EXERCISES)}

    for path in sorted(csv_dir.glob("*.csv")):
        with path.open("r", encoding="utf-8") as f:
            first_line = f.readline().strip()
            ex_id = None
            if first_line.startswith("#") and "exercise_id=" in first_line:
                for token in first_line.lstrip("#").split(","):
                    if "exercise_id=" in token:
                        ex_id = token.split("=", 1)[1].strip()
            if ex_id not in label_map:
                continue
            reader = csv.DictReader(f)
            rows = [
                [float(r["ax"]), float(r["ay"]), float(r["az"]), float(r["gx"]), float(r["gy"]), float(r["gz"])]
                for r in reader
            ]
            if len(rows) < window_len:
                continue
            arr = np.array(rows, dtype=np.float32).T
            for start in range(0, arr.shape[1] - window_len + 1, stride):
                xs.append(arr[:, start : start + window_len])
                ys.append(label_map[ex_id])

    if not xs:
        return np.empty((0, 6, window_len), dtype=np.float32), np.empty((0,), dtype=np.int64)
    return np.stack(xs), np.array(ys, dtype=np.int64)


def train_classifier(X: np.ndarray, y: np.ndarray, epochs: int, seed: int = 42) -> OpenExerciseClassifier:
    torch.manual_seed(seed)
    n = len(X)
    perm = np.random.default_rng(seed).permutation(n)
    split = int(0.85 * n)
    train_idx, val_idx = perm[:split], perm[split:]

    train_loader = DataLoader(
        TensorDataset(torch.from_numpy(X[train_idx]), torch.from_numpy(y[train_idx])),
        batch_size=64,
        shuffle=True,
    )
    val_x, val_y = torch.from_numpy(X[val_idx]), torch.from_numpy(y[val_idx])

    model = OpenExerciseClassifier(num_classes=len(CANONICAL_EXERCISES), base_channels=64)
    opt = torch.optim.AdamW(model.parameters(), lr=2.5e-3, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=epochs)
    loss_fn = nn.CrossEntropyLoss()

    for epoch in range(1, epochs + 1):
        model.train()
        for bx, by in train_loader:
            opt.zero_grad()
            loss = loss_fn(model(bx), by)
            loss.backward()
            opt.step()
        sched.step()

        model.eval()
        with torch.no_grad():
            acc = (model(val_x).argmax(dim=1) == val_y).float().mean().item()
        if epoch == 1 or epoch == epochs or epoch % 5 == 0:
            print(f"[OpenExerciseClassifier 24-class] Epoch {epoch:02d}/{epochs} | val_acc={acc:.4f}")

    return model.eval()


def train_rep_counter(X: np.ndarray, y: np.ndarray, epochs: int, seed: int = 101) -> OpenRepCounter:
    torch.manual_seed(seed)
    n = len(X)
    perm = np.random.default_rng(seed).permutation(n)
    split = int(0.85 * n)
    train_idx, val_idx = perm[:split], perm[split:]

    train_loader = DataLoader(
        TensorDataset(torch.from_numpy(X[train_idx]), torch.from_numpy(y[train_idx])),
        batch_size=32,
        shuffle=True,
    )
    val_x, val_y = torch.from_numpy(X[val_idx]), torch.from_numpy(y[val_idx])

    model = OpenRepCounter(hidden_channels=64)
    opt = torch.optim.AdamW(model.parameters(), lr=2.5e-3, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=epochs)
    mse = nn.MSELoss()

    for epoch in range(1, epochs + 1):
        model.train()
        for bx, by in train_loader:
            opt.zero_grad()
            pred = model(bx)
            loss = mse(pred[:, :2, :], by[:, :2, :]) + 2.0 * mse(pred[:, 2:3, :], by[:, 2:3, :])
            loss.backward()
            opt.step()
        sched.step()

        model.eval()
        with torch.no_grad():
            vp = model(val_x)
            val_loss = (mse(vp[:, :2, :], val_y[:, :2, :]) + 2.0 * mse(vp[:, 2:3, :], val_y[:, 2:3, :])).item()
        if epoch == 1 or epoch == epochs or epoch % 5 == 0:
            print(f"[OpenRepCounter]                  Epoch {epoch:02d}/{epochs} | val_loss={val_loss:.5f}")

    return model.eval()


class SoftmaxWrapper(nn.Module):
    def __init__(self, base: nn.Module):
        super().__init__()
        self.base = base

    def forward(self, imu_window: torch.Tensor) -> torch.Tensor:
        return torch.softmax(self.base(imu_window), dim=1)


def export_models(classifier: OpenExerciseClassifier, rep_counter: OpenRepCounter, out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    dummy_cls = torch.randn(1, 6, 100)
    dummy_rep = torch.randn(1, 6, 250)

    torch.onnx.export(
        SoftmaxWrapper(classifier).eval(),
        dummy_cls,
        str(out_dir / "OpenExerciseClassifier.onnx"),
        input_names=["imu_window"],
        output_names=["class_probabilities"],
        opset_version=18,
    )
    torch.onnx.export(
        rep_counter,
        dummy_rep,
        str(out_dir / "OpenRepCounter.onnx"),
        input_names=["imu_window"],
        output_names=["rep_signal"],
        opset_version=18,
    )
    print(f"Exported ONNX models to {out_dir}")

    import coremltools as ct

    exported_cls = torch.export.export(SoftmaxWrapper(classifier).eval(), (dummy_cls,)).run_decompositions({})
    ml_cls = ct.convert(
        exported_cls,
        inputs=[ct.TensorType(name="imu_window", shape=dummy_cls.shape)],
        outputs=[ct.TensorType(name="class_probabilities")],
        classifier_config=ct.ClassifierConfig(
            class_labels=CANONICAL_EXERCISES,
            predicted_probabilities_output="class_probabilities",
        ),
        minimum_deployment_target=ct.target.watchOS10,
        compute_precision=ct.precision.FLOAT16,
    )
    ml_cls.author = "OpenMotra Contributors (GPLv3)"
    ml_cls.short_description = "24-class on-device wrist-IMU classifier (free weights, guided machines, cables, bodyweight)"
    cls_path = out_dir / "OpenExerciseClassifier.mlpackage"
    ml_cls.save(str(cls_path))

    exported_rep = torch.export.export(rep_counter.eval(), (dummy_rep,)).run_decompositions({})
    ml_rep = ct.convert(
        exported_rep,
        inputs=[ct.TensorType(name="imu_window", shape=dummy_rep.shape)],
        outputs=[ct.TensorType(name="rep_signal")],
        minimum_deployment_target=ct.target.watchOS10,
        compute_precision=ct.precision.FLOAT16,
    )
    ml_rep.author = "OpenMotra Contributors (GPLv3)"
    ml_rep.short_description = "On-device wrist-IMU continuous rep-phase & peak probability model (50 Hz x 5.0 s)"
    rep_path = out_dir / "OpenRepCounter.mlpackage"
    ml_rep.save(str(rep_path))
    print(f"Exported CoreML models:\n  - {cls_path}\n  - {rep_path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train & export OpenMotra 24-class Stage-B on-device IMU models")
    parser.add_argument("--synthetic-bootstrap", action="store_true")
    parser.add_argument("--csv-dir", type=Path, default=None)
    parser.add_argument("--epochs", type=int, default=18)
    parser.add_argument("--out", type=Path, default=Path("artifacts"))
    args = parser.parse_args()

    X_parts, y_parts = [], []
    if args.synthetic_bootstrap or args.csv_dir is None:
        xs, ys = generate_classifier_windows()
        X_parts.append(xs)
        y_parts.append(ys)

    if args.csv_dir is not None and args.csv_dir.exists():
        cx, cy = load_user_csv_dir(args.csv_dir)
        if len(cx) > 0:
            X_parts.append(cx)
            y_parts.append(cy)
            print(f"Loaded {len(cx)} user windows from {args.csv_dir}")

    X_cls = np.concatenate(X_parts, axis=0)
    y_cls = np.concatenate(y_parts, axis=0)
    print(f"Training OpenExerciseClassifier on {len(X_cls)} windows across {len(CANONICAL_EXERCISES)} lifts (incl. machines & cables)...")
    classifier = train_classifier(X_cls, y_cls, epochs=args.epochs)

    X_rep, y_rep = generate_rep_counter_windows()
    print(f"Training OpenRepCounter on {len(X_rep)} 5-second continuous streams...")
    rep_counter = train_rep_counter(X_rep, y_rep, epochs=args.epochs)

    export_models(classifier, rep_counter, args.out)


if __name__ == "__main__":
    main()
