"""
Comprehensive Unit & Integration Tests for OpenMotra V5.0 Architecture Breakthrough:
  1. Apple Watch SE (`fetch_applewatch_gym.py`) parser invariants:
     - Drops empty leading rows, trims 1.5s ends, decimates 100 Hz -> 50 Hz, unit gravity == 1.0
     - Auto-fixes SI m/s^2 (`||g|| ~ 9.81`) exports to exact `g` units
     - Strict chronological workout-date-disjoint split (0 date overlap!)
     - Train-only MEMS noise bank (0 test-date leakage!)
  2. TRI-HAR SO(3)-Invariant Geometric Front-End (`models_v5_arch.py`):
     - Mathematical invariance under arbitrary random 3D SO(3) rotations (`max diff < 1e-5`)
     - Per-window RMS shape noise-floor stability on heavy 0.08g sets & exact dead-zero silence
     - Hierarchy lookup tables (12 patterns, 5 equipment families, 4 body regions, 37/37 lifts)
  3. V5.0 Architecture Forward, Forearm Strap-Twist, & Staged CoreML FP16 Smoke Tests:
     - Drop-in I/O parity (`(1, 12, 160) -> (1, 38), (1, 64)` and `(1, 8, 256) -> (1, 5, 256)`)
     - Staged `models_v5/` PyTorch + CoreML FP16 parity, dead-zero silence rep == 0, L1 grav==0 safety
"""

from __future__ import annotations

import csv
import json
import math
import sys
from pathlib import Path

import numpy as np
import pytest
import torch

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import CATALOG_JSON
from biomech_sim.kinematics import HumanizationConfig, simulate_exercise
from datasets.fetch_applewatch_gym import (
    APPLEWATCH_CODE_TO_CLASS,
    DEFAULT_OUT_NPZ as AW_DEFAULT_NPZ,
    build_applewatch_gym_dataset,
    load_applewatch_gym_records,
    make_applewatch_date_splits,
    parse_applewatch_csv,
)
from datasets.v5_datasets import V5_CLASSES_38, augment_and_extract_window_v5
from features import CLS_WINDOW, REP_WINDOW, count_reps_from_stitched, stream6_to_rep8, stream9_to_cls12
from models_v5_arch import (
    BODY_REGIONS_4,
    EQUIPMENT_FAMILIES_5,
    MOVEMENT_PATTERNS_12,
    OpenExerciseClassifierV5,
    OpenRepCounterV5,
    TriHarGeometricFrontEnd,
    build_hierarchy_lookup_tables,
)
from v5_benchmark import apply_forearm_strap_twist


# ---------------------------------------------------------------------------
# 1. Apple Watch SE Parser, Unit Parity & Strict Date-Disjoint Split Tests
# ---------------------------------------------------------------------------

def _write_synthetic_aw_csv(
    path: Path,
    activity: str,
    reps_str: str,
    n_samples: int = 800,
    scale_ms2: bool = False,
) -> None:
    hdr = [
        "secondsElapsed",
        "wristMotion_rotationRateX", "wristMotion_rotationRateY", "wristMotion_rotationRateZ",
        "wristMotion_gravityX", "wristMotion_gravityY", "wristMotion_gravityZ",
        "wristMotion_accelerationX", "wristMotion_accelerationY", "wristMotion_accelerationZ",
        "wristMotion_quaternionW", "wristMotion_quaternionX", "wristMotion_quaternionY", "wristMotion_quaternionZ",
        "weight", "set", "reps", "activity", "activityEncoded",
    ]
    factor = 9.80665 if scale_ms2 else 1.0
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(hdr)
        # 5 empty leading rows (as seen in real Sensor Logger Apple Watch exports)
        for k in range(5):
            w.writerow([f"{k * 0.01:.2f}"] + [""] * 13 + ["20.0", "1.0", reps_str, activity, "1"])
        for k in range(n_samples):
            t = (k + 5) * 0.01
            ax = 0.12 * math.sin(2.0 * math.pi * 0.4 * t) * factor
            ay = 0.08 * math.cos(2.0 * math.pi * 0.4 * t) * factor
            az = 0.05 * math.sin(2.0 * math.pi * 0.8 * t) * factor
            gx = 0.55 * math.cos(2.0 * math.pi * 0.4 * t)
            gy = 0.30 * math.sin(2.0 * math.pi * 0.4 * t)
            gz = -0.20 * math.cos(2.0 * math.pi * 0.4 * t)
            # Unit gravity vector scaled by `factor`
            grav = np.array([0.2, 0.7, -0.685565], dtype=np.float64)
            grav = (grav / np.linalg.norm(grav)) * factor
            w.writerow([
                f"{t:.2f}",
                f"{gx:.6f}", f"{gy:.6f}", f"{gz:.6f}",
                f"{grav[0]:.6f}", f"{grav[1]:.6f}", f"{grav[2]:.6f}",
                f"{ax:.6f}", f"{ay:.6f}", f"{az:.6f}",
                "1.0", "0.0", "0.0", "0.0",
                "20.0", "1.0", reps_str, activity, "1",
            ])


def test_applewatch_parser_unit_parity_decimation_and_date_disjoint(tmp_path: Path):
    """Verifies empty-row drop, 1.5s trim, 100->50Hz decimation, m/s^2 fix, and zero date overlap."""
    raw_dir = tmp_path / "aw_raw"
    raw_dir.mkdir()
    _write_synthetic_aw_csv(raw_dir / "011224_PREC_W10_S1_R10-2024-12-01_08-00-00.csv", "PREC", "10.0", n_samples=1000, scale_ms2=False)
    _write_synthetic_aw_csv(raw_dir / "021224_SAOCTE_W11_S2_R12-2024-12-02_08-00-00.csv", "SAOCTE", "12.0", n_samples=1000, scale_ms2=True)
    _write_synthetic_aw_csv(raw_dir / "031224_CGCR_W45_S2_14-2024-12-03_08-00-00.csv", "CGCR", "", n_samples=1000, scale_ms2=False)
    _write_synthetic_aw_csv(raw_dir / "100125_MTE_W15_S1_R12-2025-01-10_08-00-00.csv", "MTE", "12.0", n_samples=1000, scale_ms2=False)

    # Check single-file SI m/s^2 auto-conversion
    rec_si = parse_applewatch_csv(raw_dir / "021224_SAOCTE_W11_S2_R12-2024-12-02_08-00-00.csv")
    assert rec_si is not None
    assert rec_si["unit_scaled_from_ms2"] is True
    assert rec_si["exercise_id"] == "overhead_tricep_extension"
    # 1000 samples - 300 trimmed = 700 @ 100Hz -> 350 @ 50Hz
    assert rec_si["stream"].shape == (9, 350)
    assert float(np.max(np.abs(np.linalg.norm(rec_si["stream"][6:9], axis=0) - 1.0))) < 1e-4
    # Accel RMS should be in g (~0.08g), NOT m/s^2 (~0.8)
    assert float(np.sqrt(np.mean(rec_si["stream"][0:3] ** 2))) < 0.25

    # Check filename fallback reps parsing
    rec_fn = parse_applewatch_csv(raw_dir / "031224_CGCR_W45_S2_14-2024-12-03_08-00-00.csv")
    assert rec_fn is not None and rec_fn["reps"] == 14 and rec_fn["reps_from_csv"] is False

    out_npz = tmp_path / "aw_out.npz"
    summary = build_applewatch_gym_dataset(raw_dir, out_npz, train_frac=0.75)
    assert summary["parsed_sets"] == 4
    assert summary["unit_scaled_from_ms2_count"] == 1
    assert summary["date_overlap_count"] == 0
    assert set(summary["train_dates"]).isdisjoint(set(summary["test_dates"]))
    assert set(summary["noise_bank_dates"]).issubset(set(summary["train_dates"]))
    assert set(summary["noise_bank_dates"]).isdisjoint(set(summary["test_dates"]))
    # Chronological check: 100125 (Jan 2025) must be in test!
    assert "100125" in summary["test_dates"]


def test_applewatch_code_map_and_cached_v5_npz_invariants():
    """Verifies all 21 Apple Watch SE codes map cleanly into V5_CLASSES_38 and checks cached .npz."""
    assert len(APPLEWATCH_CODE_TO_CLASS) == 21
    v5_set = set(V5_CLASSES_38[:-1])
    for code, cls_id in APPLEWATCH_CODE_TO_CLASS.items():
        assert cls_id in v5_set, f"AW code {code} mapped to unknown class {cls_id}"

    tr_d, te_d = make_applewatch_date_splits(["231124", "011224", "241224", "040125", "130125"], train_frac=0.6)
    assert tr_d == {"231124", "011224", "241224"}
    assert te_d == {"040125", "130125"}

    if AW_DEFAULT_NPZ.exists():
        tr_recs, noise_bank, noise_dates = load_applewatch_gym_records(AW_DEFAULT_NPZ, split_filter="train")
        te_recs, _, _ = load_applewatch_gym_records(AW_DEFAULT_NPZ, split_filter="test")
        assert len(tr_recs) + len(te_recs) == 164
        tr_dates = {r["workout_date"] for r in tr_recs}
        te_dates = {r["workout_date"] for r in te_recs}
        assert tr_dates.isdisjoint(te_dates)
        assert set(noise_dates).issubset(tr_dates) and set(noise_dates).isdisjoint(te_dates)
        assert len(noise_bank) > 0 and noise_bank.shape[1:] == (6, 256)
        for r in tr_recs[:30] + te_recs[:30]:
            st = r["stream"]
            assert st.shape[0] == 9 and np.all(np.isfinite(st))
            gn = np.linalg.norm(st[6:9], axis=0)
            assert float(np.max(np.abs(gn - 1.0))) < 1e-4
            # Verify no unscaled 9.8 m/s^2 leaks remain
            assert float(np.sqrt(np.mean(st[0:3] ** 2))) < 0.8


# ---------------------------------------------------------------------------
# 2. TRI-HAR SO(3)-Invariant Geometric Front-End & Hierarchy Tests
# ---------------------------------------------------------------------------

def test_trihar_so3_invariants_exact_under_random_3d_rotations():
    """Proves all 7 TRI-HAR geometric channels are strictly invariant to arbitrary R in SO(3)."""
    fe = TriHarGeometricFrontEnd()
    rng = np.random.default_rng(1234)
    x = torch.from_numpy(rng.normal(0.0, 0.5, size=(6, 12, CLS_WINDOW)).astype(np.float32))
    # Ensure unit gravity on channels 6:9
    gn = torch.sqrt(torch.sum(x[:, 6:9, :] ** 2, dim=1, keepdim=True) + 1e-6)
    x[:, 6:9, :] = x[:, 6:9, :] / gn

    base_geom = fe.compute_so3_invariants(x)
    assert base_geom.shape == (6, 7, CLS_WINDOW)

    for _ in range(8):
        q, r = np.linalg.qr(rng.normal(size=(3, 3)))
        R = (q @ np.diag(np.sign(np.diag(r)))).astype(np.float32)
        if np.linalg.det(R) < 0:
            R[:, 0] = -R[:, 0]
        R_t = torch.from_numpy(R)
        x_rot = x.clone()
        x_rot[:, 0:3] = torch.einsum("ij,bjt->bit", R_t, x[:, 0:3])
        x_rot[:, 3:6] = torch.einsum("ij,bjt->bit", R_t, x[:, 3:6])
        x_rot[:, 6:9] = torch.einsum("ij,bjt->bit", R_t, x[:, 6:9])

        rot_geom = fe.compute_so3_invariants(x_rot)
        max_diff = float((base_geom - rot_geom).abs().max().item())
        assert max_diff < 1e-5, f"SO(3) invariance violated: max_diff={max_diff:.3e}"


def test_trihar_rms_shape_heavy_gym_and_silence_stability():
    """Verifies RMS shape preserves heavy 0.08g waveform amplitude without blowing up dead-zero silence."""
    fe = TriHarGeometricFrontEnd(acc_floor=0.04, gyro_floor=0.15, eps=1e-4)
    zeros = torch.zeros((2, 12, CLS_WINDOW), dtype=torch.float32)
    out_z = fe(zeros)
    assert out_z.shape == (2, 25, CLS_WINDOW)
    assert torch.all(torch.isfinite(out_z))
    # Dead-zero RMS-normalized shape channels (last 6 ch) must be strictly zero
    assert float(out_z[:, 19:25, :].abs().max().item()) == 0.0

    # Heavy slow 0.10g wave vs light fast 0.45g wave of same shape -> high cosine similarity in shape stream
    t = torch.linspace(0.0, 2.0 * math.pi, CLS_WINDOW).view(1, 1, CLS_WINDOW)
    wave = torch.cat([torch.sin(t), torch.cos(t), 0.5 * torch.sin(2.0 * t)], dim=1)
    x_heavy = torch.zeros((1, 12, CLS_WINDOW))
    x_light = torch.zeros((1, 12, CLS_WINDOW))
    x_heavy[:, 0:3] = 0.10 * wave
    x_light[:, 0:3] = 0.45 * wave
    s_heavy = fe.compute_rms_shape(x_heavy)[:, 0:3]
    s_light = fe.compute_rms_shape(x_light)[:, 0:3]
    ratio = float(s_heavy.std() / max(1e-6, float(s_light.std())))
    assert ratio > 0.65, f"Heavy-to-light shape ratio too attenuated: {ratio:.3f}"


def test_hierarchy_lookup_tables_cover_all_37_strength_classes():
    lut = build_hierarchy_lookup_tables(V5_CLASSES_38, CATALOG_JSON)
    assert len(MOVEMENT_PATTERNS_12) == 12
    assert len(EQUIPMENT_FAMILIES_5) == 5
    assert len(BODY_REGIONS_4) == 4
    for key, max_cls in (("pattern", 12), ("equipment", 5), ("region", 4)):
        t = lut[key]
        assert t.shape == (38,)
        assert int(t[-1].item()) == -100
        assert bool((t[:-1] >= 0).all()) and bool((t[:-1] < max_cls).all())


# ---------------------------------------------------------------------------
# 3. V5 Architecture Forward, Augmentation & Staged CoreML Parity Smoke Tests
# ---------------------------------------------------------------------------

def test_v5_architecture_dropin_shapes_and_strap_twist_helper():
    cls_m = OpenExerciseClassifierV5(num_classes=38, in_channels=12, embedding_dim=64, sub_centers=3).eval()
    rep_m = OpenRepCounterV5(in_channels=8).eval()

    x12 = torch.randn(2, 12, CLS_WINDOW)
    y = torch.tensor([0, 37], dtype=torch.long)
    lg_tr, emb_tr, aux = cls_m.forward_train(x12, y)
    assert lg_tr.shape == (2, 38) and emb_tr.shape == (2, 64)
    assert aux["pattern"].shape == (2, 12)
    assert aux["equipment"].shape == (2, 5)
    assert aux["region"].shape == (2, 4)

    lg, emb = cls_m.forward_with_embedding(x12, temperature=1.1)
    assert lg.shape == (2, 38) and emb.shape == (2, 64)
    norms = torch.linalg.norm(emb, dim=1)
    assert torch.allclose(norms, torch.ones_like(norms), atol=1e-3)

    x8 = torch.randn(2, 8, REP_WINDOW)
    rp = rep_m(x8)
    assert rp.shape == (2, 5, REP_WINDOW)
    assert torch.all(torch.isfinite(rp))

    # Strap twist preserves exact norms and gravity length
    sim = simulate_exercise(HumanizationConfig(exercise_id="preacher_curl", reps=4, seed=11))
    st9 = sim.left_watch.canonical9
    tw = apply_forearm_strap_twist(st9, 35.0)
    assert np.allclose(np.linalg.norm(st9[6:9], axis=0), np.linalg.norm(tw[6:9], axis=0), atol=1e-5)
    assert np.allclose(st9[0], tw[0], atol=1e-5)  # X-axis invariant under forearm roll!

    # V5 augmentation smoke check across all domains
    rng = np.random.default_rng(9)
    dummy_noise = rng.normal(0.0, 0.01, size=(4, 6, 256)).astype(np.float32)
    for dom in ("real", "sim", "applewatch", "neg", "silence"):
        out12 = augment_and_extract_window_v5(st9, dom, rng, dummy_noise)
        assert out12.shape == (12, CLS_WINDOW) and np.all(np.isfinite(out12))


def test_v5_staged_artifacts_pytorch_and_coreml_parity():
    """Loads staged V5 PyTorch & CoreML FP16 packages from ml-pipeline/models_v5/ and checks parity."""
    m5_dir = ML_ROOT / "models_v5"
    cls_pt = m5_dir / "classifier_v5.pt"
    rep_pt = m5_dir / "repcounter_v5.pt"
    cls_ml = m5_dir / "OpenExerciseClassifier.mlpackage"
    rep_ml = m5_dir / "OpenRepCounter.mlpackage"
    if not (cls_pt.exists() and rep_pt.exists() and cls_ml.exists() and rep_ml.exists()):
        pytest.skip("V5 staged candidate artifacts not yet trained in models_v5/")

    import coremltools as ct

    cblob = torch.load(cls_pt, map_location="cpu", weights_only=True)
    rblob = torch.load(rep_pt, map_location="cpu", weights_only=True)
    classes = list(cblob["classes"])
    temp = float(cblob["temperature"])
    assert len(classes) == 38

    pt_cls = OpenExerciseClassifierV5(
        num_classes=38, in_channels=12, embedding_dim=64, sub_centers=int(cblob.get("sub_centers", 3))
    )
    pt_cls.load_state_dict(cblob["state_dict"])
    pt_cls.eval()

    pt_rep = OpenRepCounterV5(in_channels=8)
    pt_rep.load_state_dict(rblob["state_dict"])
    pt_rep.eval()

    ml_cls = ct.models.MLModel(str(cls_ml))
    ml_rep = ct.models.MLModel(str(rep_ml))

    # 1. Active movement parity
    sim = simulate_exercise(HumanizationConfig(exercise_id="dumbbell_bicep_curl", reps=6, seed=99))
    st9 = sim.left_watch.canonical9
    x12 = stream9_to_cls12(st9[:, 100:100 + CLS_WINDOW])[None, :, :]
    x8 = stream6_to_rep8(st9[0:6, 50:50 + REP_WINDOW])[None, :, :]

    with torch.no_grad():
        pt_lg, _ = pt_cls.forward_with_embedding(torch.from_numpy(x12), temperature=temp)
        pt_rp = pt_rep(torch.from_numpy(x8))

    cm_cls = ml_cls.predict({"imu_window": x12})
    cm_rep = ml_rep.predict({"imu_window": x8})
    assert cm_cls["logits"].shape == (1, 38) and cm_cls["embedding"].shape == (1, 64)
    assert cm_rep["rep_signal"].shape == (1, 5, REP_WINDOW)
    assert np.all(np.isfinite(cm_cls["logits"])) and np.all(np.isfinite(cm_cls["embedding"]))
    assert np.all(np.isfinite(cm_rep["rep_signal"]))
    assert float(np.max(np.abs(cm_cls["logits"] - pt_lg.numpy()))) < 0.30
    assert float(np.max(np.abs(cm_rep["rep_signal"] - pt_rp.numpy()))) < 0.05

    # 2. Dead-zero silence CoreML FP16 safety check (both L1 grav==0 & zero hallucinated reps!)
    dz_cls = ml_cls.predict({"imu_window": np.zeros((1, 12, CLS_WINDOW), dtype=np.float32)})["logits"][0]
    dz_probs = np.exp(dz_cls - np.max(dz_cls))
    dz_probs /= np.sum(dz_probs)
    assert float(dz_probs[-1]) >= 0.90, f"Dead-zero CoreML cls non_exercise prob too low: {dz_probs[-1]:.4f}"

    dz_rep = ml_rep.predict({"imu_window": np.zeros((1, 8, REP_WINDOW), dtype=np.float32)})["rep_signal"][0]
    dz_pred, dz_dens, _ = count_reps_from_stitched(dz_rep[2], dz_rep[3], min_spacing=24, threshold=0.40)
    assert dz_pred == 0 and dz_dens < 0.10, f"Dead-zero CoreML rep hallucinated: pred={dz_pred}, dens={dz_dens:.4f}"

    # 3. Staged metadata & 6-pillar report present and never auto-promoted
    meta = json.loads((m5_dir / "v5_metadata.json").read_text(encoding="utf-8"))
    report = json.loads((m5_dir / "v5_benchmark_report.json").read_text(encoding="utf-8"))
    assert meta["num_classes"] == 38
    assert meta["classifier_mlpackage_kb"] < 1024.0
    assert meta["promoted_to_app"] is False
    assert "baseline_v4_cls_v31_rep" in report and "v5_candidate" in report
