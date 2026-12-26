"""
Comprehensive Unit & Integration Tests for OpenMotra V4 Pipeline Extensions:
  1. RecGym & WISDM parser invariants (wrist-only filter, gravity norm ~1.0, finite signals, strict subject disjointness)
  2. pose_to_watch_imu (`mediapipe33`, `coco17`, `smpl24`, L/R mirror parity, crown-left R_z(pi) parity)
  3. continuous_timeline (phase ordering, continuous 50 Hz timestamps, per-frame boundary integrity, /api/simulate_timeline)
  4. V4 CoreML & PyTorch artifact load + FP16 parity inference smoke tests
"""

from __future__ import annotations

import csv
import http.client
import json
import math
import sys
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path

import numpy as np
import pytest

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import load_full_catalog_specs
from biomech_sim.continuous_timeline import simulate_continuous_gym_session
from biomech_sim.kinematics import HumanizationConfig, simulate_exercise
from biomech_sim.pose_to_watch_imu import (
    SUPPORTED_LAYOUTS,
    pose_sequence_to_dual_watch_imu,
    pose_sequence_to_watch_imu,
    sim_joints19_to_layout,
)
from biomech_sim.server import StudioHandler, _parse_timeline_request
from datasets.fetch_public_v4_datasets import (
    RECGYM_TEST_SUBJECTS,
    RECGYM_TRAIN_SUBJECTS,
    RECGYM_VAL_SUBJECTS,
    align_and_convert_wisdm_pair,
    convert_recgym_bout_to_stream9,
    make_wisdm_subject_splits,
    parse_recgym_wrist,
)
from features import CLS_WINDOW, REP_WINDOW, is_watch_ghost_rejected, stream6_to_rep8, stream9_to_cls12
from models.open_kinetic_net import OpenExerciseClassifier, OpenRepCounter
from train_v4_hybrid import V4_CLASSES_38


# ---------------------------------------------------------------------------
# 1. RecGym & WISDM Parser Invariants
# ---------------------------------------------------------------------------

def test_recgym_wrist_only_filter_and_subject_disjointness(tmp_path: Path):
    """Verifies synthetic RecGym CSV strictly excludes pocket/leg rows and enforces subject disjointness."""
    csv_file = tmp_path / "RecGym_mini.csv"
    rng = np.random.default_rng(7)
    with csv_file.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["Subject", "Position", "Session", "A_x", "A_y", "A_z", "G_x", "G_y", "G_z", "C_1", "Workout"])
        for subj, workout in [("1", "BenchPress"), ("8", "ArmCurl"), ("9", "LegPress"), ("10", "Walking")]:
            for pos in ("pocket", "leg", "wrist"):
                for k in range(120):  # 6.0 s at 20 Hz
                    t = k / 20.0
                    ax = 0.5 + 0.04 * math.sin(2.0 * math.pi * 0.6 * t) + float(rng.normal(0, 0.002))
                    ay = 0.5 + 0.02 * math.cos(2.0 * math.pi * 0.6 * t)
                    az = 0.5 - 0.03 * math.sin(2.0 * math.pi * 0.6 * t)
                    gx = 0.5 + 0.05 * math.cos(2.0 * math.pi * 0.6 * t)
                    gy = 0.5 + 0.03 * math.sin(2.0 * math.pi * 0.6 * t)
                    gz = 0.5
                    w.writerow([subj, pos, "1", f"{ax:.6f}", f"{ay:.6f}", f"{az:.6f}", f"{gx:.6f}", f"{gy:.6f}", f"{gz:.6f}", "0.5", workout])

    records, summary = parse_recgym_wrist(csv_file)
    assert summary["skipped_non_wrist_rows"] == {"pocket": 480, "leg": 480}
    assert summary["wrist_rows"] == 480
    assert len(records) == 4
    assert all(r["position"] == "wrist" for r in records)
    assert all(np.all(np.isfinite(r["stream"])) for r in records)
    assert all(r["stream"].shape[0] == 9 and r["stream"].shape[1] >= 140 for r in records)

    # Check exact split disjointness
    assert RECGYM_TRAIN_SUBJECTS.isdisjoint(RECGYM_VAL_SUBJECTS)
    assert RECGYM_TRAIN_SUBJECTS.isdisjoint(RECGYM_TEST_SUBJECTS)
    assert RECGYM_VAL_SUBJECTS.isdisjoint(RECGYM_TEST_SUBJECTS)
    splits_seen = {r["subject"]: r["split"] for r in records}
    assert splits_seen == {
        "recgym_01": "train",
        "recgym_08": "val",
        "recgym_09": "test",
        "recgym_10": "test",
    }
    classes_seen = {r["subject"]: r["exercise_id"] for r in records}
    assert classes_seen == {
        "recgym_01": "barbell_bench_press",
        "recgym_08": "dumbbell_bicep_curl",
        "recgym_09": "leg_press",
        "recgym_10": "non_exercise",
    }


def test_recgym_raw_gravity_mode_produces_unit_gravity():
    """When raw specific-force accel (including 1g gravity) is provided, AHRS separates unit gravity ~1.0."""
    n20 = 160
    t = np.arange(n20) / 20.0
    raw = np.zeros((n20, 6), dtype=np.float64)
    raw[:, 0] = 0.15 * np.sin(2.0 * np.pi * 0.5 * t)
    raw[:, 1] = 9.80665 + 0.10 * np.cos(2.0 * np.pi * 0.5 * t)  # m/s^2 with 1g gravity
    raw[:, 2] = 0.05 * np.sin(2.0 * np.pi * 0.5 * t)
    raw[:, 3] = 0.4 * np.cos(2.0 * np.pi * 0.5 * t)  # rad/s
    stream9, has_grav = convert_recgym_bout_to_stream9(raw, fs_in=20.0)
    assert has_grav is True
    assert np.all(np.isfinite(stream9))
    gn = np.linalg.norm(stream9[6:9], axis=0)
    assert float(np.max(np.abs(gn - 1.0))) < 1e-3


def test_wisdm_alignment_gravity_norm_and_disjoint_splits():
    """Verifies WISDM 20->50 Hz alignment, m/s^2 -> g conversion, unit gravity ~1.0, and 51-subject disjoint split."""
    n = 300  # 15 s at 20 Hz
    t_acc = np.arange(n, dtype=np.float64) * 0.05
    t_gyr = t_acc + 0.01  # slightly offset timestamps
    acc_ms2 = np.column_stack([
        0.8 * np.sin(2.0 * np.pi * 1.1 * t_acc),
        9.80665 + 1.2 * np.cos(2.0 * np.pi * 1.1 * t_acc),
        0.5 * np.sin(2.0 * np.pi * 0.7 * t_acc),
    ])
    gyr_rads = np.column_stack([
        0.7 * np.cos(2.0 * np.pi * 1.1 * t_gyr),
        0.3 * np.sin(2.0 * np.pi * 0.7 * t_gyr),
        -0.4 * np.sin(2.0 * np.pi * 1.1 * t_gyr),
    ])

    chunks = align_and_convert_wisdm_pair(t_acc, acc_ms2, t_gyr, gyr_rads, max_chunks=10)
    assert len(chunks) >= 2
    for ch in chunks:
        assert ch.shape == (9, 320)
        assert np.all(np.isfinite(ch))
        gn = np.linalg.norm(ch[6:9], axis=0)
        assert float(np.mean(gn)) == pytest.approx(1.0, abs=1e-3)
        assert float(np.max(np.abs(gn - 1.0))) < 1e-3
        # Linear accel should have gravity cleanly removed (mean << 0.5g)
        assert float(np.linalg.norm(np.mean(ch[0:3], axis=1))) < 0.25

    subjs = [f"wisdm_{1600 + i}" for i in range(51)]
    tr, va, te = make_wisdm_subject_splits(subjs)
    assert (len(tr), len(va), len(te)) == (35, 6, 10)
    assert tr.isdisjoint(va) and tr.isdisjoint(te) and va.isdisjoint(te)
    assert len(tr | va | te) == 51


def test_processed_v4_npz_caches_invariants():
    """Verifies cached processed_v4 RecGym & WISDM .npz files satisfy all invariants when present."""
    pdir = ML_ROOT / "data" / "processed_v4"
    rg_npz = pdir / "recgym_v4.npz"
    if rg_npz.exists():
        z = np.load(rg_npz, allow_pickle=True)
        assert all(str(p) == "wrist" for p in z["positions"])
        tr_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "train"}
        va_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "val"}
        te_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "test"}
        assert tr_s.isdisjoint(va_s) and tr_s.isdisjoint(te_s) and va_s.isdisjoint(te_s)
        assert all(np.all(np.isfinite(st)) for st in z["streams"][:200])

    wi_npz = pdir / "wisdm_watch_v4.npz"
    if wi_npz.exists():
        z = np.load(wi_npz, allow_pickle=True)
        tr_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "train"}
        va_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "val"}
        te_s = {str(z["subjects"][i]) for i in range(len(z["splits"])) if str(z["splits"][i]) == "test"}
        assert len(tr_s) == 35 and len(va_s) == 6 and len(te_s) == 10
        assert tr_s.isdisjoint(va_s) and tr_s.isdisjoint(te_s) and va_s.isdisjoint(te_s)
        for st in z["streams"][:200]:
            assert np.all(np.isfinite(st))
            gn = np.linalg.norm(st[6:9], axis=0)
            assert float(np.max(np.abs(gn - 1.0))) < 1e-3


# ---------------------------------------------------------------------------
# 2. pose_to_watch_imu Tests (mediapipe33, coco17, smpl24, L/R & Crown-Left)
# ---------------------------------------------------------------------------

def _build_layout_joints_from_sim(layout: str, exercise_id: str = "dumbbell_bicep_curl") -> np.ndarray:
    sim = simulate_exercise(HumanizationConfig(
        exercise_id=exercise_id,
        reps=3,
        bilateral_asymmetry=0.0,
        mount_offset_deg=0.0,
        sensor_noise=0.0,
        load_tremor=0.0,
        strap_wobble=0.0,
        stack_clank=0.0,
        seed=17,
    ))
    return sim_joints19_to_layout(sim.joints, layout, include_hand_landmarks=True)


@pytest.mark.parametrize("layout", SUPPORTED_LAYOUTS)
def test_pose_to_watch_imu_layouts_mirror_and_crown_parity(layout: str):
    J = _build_layout_joints_from_sim(layout, exercise_id="dumbbell_bicep_curl")
    # Also test non-50Hz source frame rate (25 Hz subsample)
    J_25 = J[::2]

    res_l_cr, res_r_cl = pose_sequence_to_dual_watch_imu(
        J_25, layout=layout, fps=25.0, left_crown_left=False, right_crown_left=True
    )
    res_l_cl = pose_sequence_to_watch_imu(J_25, layout=layout, fps=25.0, side="left", is_crown_left=True)
    res_r_cr = pose_sequence_to_watch_imu(J_25, layout=layout, fps=25.0, side="right", is_crown_left=False)

    for res in (res_l_cr, res_l_cl, res_r_cr, res_r_cl):
        assert res.fs == 50.0
        assert res.canonical9.shape[0] == 9
        assert res.user_accel.shape == res.gravity.shape == res.rotation_rate.shape
        assert np.all(np.isfinite(res.canonical9))
        gn = np.linalg.norm(res.gravity, axis=0)
        assert float(np.max(np.abs(gn - 1.0))) < 1e-4

    # Exact Left <-> Right sagittal mirror parity in canonical frame
    assert float(np.max(np.abs(res_l_cr.canonical9 - res_r_cr.canonical9))) < 1e-4
    assert float(np.max(np.abs(res_l_cr.canonical9 - res_r_cl.canonical9))) < 1e-4

    # Exact Crown-Left R_z(pi) parity: raw stream negates (x, y) across all 3 triads, canonical is identical!
    assert np.allclose(res_l_cl.stream9[[0, 1, 3, 4, 6, 7]], -res_l_cr.stream9[[0, 1, 3, 4, 6, 7]], atol=1e-4)
    assert np.allclose(res_l_cl.stream9[[2, 5, 8]], res_l_cr.stream9[[2, 5, 8]], atol=1e-4)
    assert float(np.max(np.abs(res_l_cl.canonical9 - res_l_cr.canonical9))) < 1e-4


def test_pose_to_watch_imu_up_axis_conversions():
    J_yup = _build_layout_joints_from_sim("coco17", exercise_id="overhead_press")[::2]
    # Rotate into Z-up: (x, y, z)_yup -> (x, -z, y)_zup so inverse R_x(-pi/2) recovers Y-up!
    J_zup = np.stack([J_yup[..., 0], -J_yup[..., 2], J_yup[..., 1]], axis=-1)
    r1 = pose_sequence_to_watch_imu(J_yup, layout="coco17", fps=25.0, up_axis="+y")
    r2 = pose_sequence_to_watch_imu(J_zup, layout="coco17", fps=25.0, up_axis="+z")
    assert np.allclose(r1.canonical9, r2.canonical9, atol=1e-4)


# ---------------------------------------------------------------------------
# 3. Continuous Gym Timeline Simulator & /api/simulate_timeline Tests
# ---------------------------------------------------------------------------

def test_continuous_timeline_phase_ordering_and_boundary_integrity():
    tl = simulate_continuous_gym_session(
        exercises=["dumbbell_bicep_curl", "barbell_bench_press"],
        sets_per_exercise=2,
        include_drop_set=True,
        seed=123,
    )
    T = len(tl.timestamps)
    assert T > 2000
    assert tl.fs == 50.0
    # Strictly monotonic 50 Hz timestamps
    dts = np.diff(tl.timestamps)
    assert np.allclose(dts, 0.02, atol=1e-5)

    # Smooth finite Watch IMU streams with exact unit gravity
    for wt in (tl.left_watch, tl.right_watch):
        assert wt.canonical9.shape == (9, T)
        assert np.all(np.isfinite(wt.canonical9))
        gn = np.linalg.norm(wt.canonical9[6:9], axis=0)
        assert float(np.max(np.abs(gn - 1.0))) < 1e-4

    # Contiguous, non-overlapping segment boundaries covering [0, T) exactly
    assert tl.segments[0].start_frame == 0
    assert tl.segments[-1].end_frame == T
    for i in range(1, len(tl.segments)):
        assert tl.segments[i].start_frame == tl.segments[i - 1].end_frame
    for seg in tl.segments:
        assert seg.end_frame > seg.start_frame
        for f in range(seg.start_frame, seg.end_frame):
            assert tl.frame_phase[f] == seg.phase
            assert tl.frame_exercise_id[f] == seg.exercise_id
            assert int(tl.frame_set_index[f]) == seg.set_index
        for pk in seg.rep_peaks_idx:
            assert seg.start_frame <= pk < seg.end_frame

    # Expected realistic gym phase ordering
    non_trans_phases = [s.phase for s in tl.segments if s.phase != "transition"]
    assert non_trans_phases[0] == "walk"
    assert non_trans_phases[1] == "adjust_machine"
    assert non_trans_phases[2] == "working_set"
    assert "drop_set" in non_trans_phases
    assert "rest_phone" in non_trans_phases
    assert tl.metadata["total_sets"] == 4
    assert tl.metadata["total_reps"] > 0


def test_continuous_timeline_right_arm_unilateral_zero_left_target_leakage():
    """Right-arm unilateral exercises (e.g., dumbbell_row) must NEVER leak active targets to left_watch."""
    tl = simulate_continuous_gym_session(
        exercises=["dumbbell_row"],
        sets_per_exercise=1,
        reps=6,
        seed=7,
    )
    active_sum_left = float(np.sum(tl.targets5_left[4]))
    density_sum_left = float(np.sum(tl.targets5_left[3]))
    density_sum_right = float(np.sum(tl.targets5_right[3]))
    active_sum_right = float(np.sum(tl.targets5_right[4]))

    assert active_sum_left == 0.0
    assert density_sum_left == 0.0
    assert float(np.max(np.abs(tl.targets5_left[0:3]))) == 0.0
    assert active_sum_right > 0.0
    assert density_sum_right >= 5.0
    assert tl.metadata["total_reps"] == 6


def test_server_simulate_timeline_endpoint_200():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), StudioHandler)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
        body = json.dumps({
            "exercises": ["dumbbell_bicep_curl"],
            "sets_per_exercise": 2,
            "include_drop_set": True,
            "seed": 42,
        }).encode("utf-8")
        conn.request("POST", "/api/simulate_timeline", body=body, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        assert resp.status == 200, f"POST /api/simulate_timeline failed: {resp.status} {raw[:200]}"
        data = json.loads(raw)
        assert data["fs"] == 50.0
        assert data["n_frames"] > 1000
        assert len(data["segments"]) >= 7
        assert data["metadata"]["total_sets"] == 2
    finally:
        srv.shutdown()
        srv.server_close()


def test_server_simulate_timeline_validation_400_and_bool_parsing():
    """Verifies strict HTTP 400 validation on invalid types and string-bool parsing (`"false"` -> False)."""
    parsed_false = _parse_timeline_request({"include_streams": "false", "include_drop_set": "0"})
    assert parsed_false["include_streams"] is False
    assert parsed_false["include_drop_set"] is False

    for bad_payload in (
        {"reps": "abc"},
        {"reps": None},
        {"sets_per_exercise": "two"},
        {"sets_per_exercise": None},
        {"seed": "bad"},
        {"include_streams": "maybe"},
        {"exercises": "dumbbell_bicep_curl"},
    ):
        with pytest.raises(ValueError):
            _parse_timeline_request(bad_payload)

    srv = ThreadingHTTPServer(("127.0.0.1", 0), StudioHandler)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        # Invalid reps type -> HTTP 400 JSON error (not HTTP 500)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        conn.request(
            "POST",
            "/api/simulate_timeline",
            body=json.dumps({"reps": "abc"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        assert resp.status == 400, f"Expected 400 for reps='abc', got {resp.status}: {raw[:200]}"
        assert "error" in json.loads(raw)

        # String `"false"` must parse as False (no streams returned!)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
        conn.request(
            "POST",
            "/api/simulate_timeline",
            body=json.dumps({
                "exercises": ["dumbbell_bicep_curl"],
                "sets_per_exercise": 1,
                "include_streams": "false",
                "seed": 11,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        assert resp.status == 200, f"Expected 200 for include_streams='false', got {resp.status}: {raw[:200]}"
        data = json.loads(raw)
        assert "left_watch" not in data
        assert "timestamps" not in data
    finally:
        srv.shutdown()
        srv.server_close()


def test_is_watch_ghost_rejected_boundaries():
    """Verifies canonical Watch ghost-set rejection gate across all three threshold regimes."""
    # 1. Very strong non_exercise probability (>= 0.88) rejects even with high reps/density
    assert is_watch_ghost_rejected(0.88, rep_pred=5, dens_sum=5.2) is True
    assert is_watch_ghost_rejected(0.95, rep_pred=10, dens_sum=9.8) is True
    assert is_watch_ghost_rejected(0.879, rep_pred=2, dens_sum=1.5) is False

    # 2. Strong non_exercise (>= 0.72) rejects when rep_pred == 0 OR dens_sum < 1.2
    assert is_watch_ghost_rejected(0.72, rep_pred=0, dens_sum=2.0) is True
    assert is_watch_ghost_rejected(0.72, rep_pred=1, dens_sum=1.19) is True
    assert is_watch_ghost_rejected(0.72, rep_pred=1, dens_sum=1.20) is False
    assert is_watch_ghost_rejected(0.719, rep_pred=0, dens_sum=0.60) is False

    # 3. Zero-rep moderate non_exercise (>= 0.50) rejects when rep_pred == 0 and dens_sum < 0.55
    assert is_watch_ghost_rejected(0.50, rep_pred=0, dens_sum=0.54) is True
    assert is_watch_ghost_rejected(0.50, rep_pred=0, dens_sum=0.55) is False
    assert is_watch_ghost_rejected(0.499, rep_pred=0, dens_sum=0.10) is False
    assert is_watch_ghost_rejected(0.65, rep_pred=1, dens_sum=0.40) is False


# ---------------------------------------------------------------------------
# 4. V4 Catalog & CoreML / PyTorch Artifact Load + Inference Smoke Tests
# ---------------------------------------------------------------------------

def test_v4_classes_all_exist_in_exercises_json():
    specs = load_full_catalog_specs()
    assert len(V4_CLASSES_38) == 38
    assert len(set(V4_CLASSES_38)) == 38
    assert V4_CLASSES_38[-1] == "non_exercise"
    for cid in V4_CLASSES_38[:-1]:
        assert cid in specs and specs[cid].category != "non_exercise", f"V4 class {cid!r} missing from catalog"


def test_v4_artifacts_pytorch_and_coreml_smoke():
    """Loads candidate V4 PyTorch & CoreML FP16 models from ml-pipeline/models_v4/ and verifies parity."""
    m4_dir = ML_ROOT / "models_v4"
    cls_pt = m4_dir / "classifier_v4.pt"
    rep_pt = m4_dir / "repcounter_v4.pt"
    cls_ml = m4_dir / "OpenExerciseClassifier.mlpackage"
    rep_ml = m4_dir / "OpenRepCounter.mlpackage"
    if not (cls_pt.exists() and rep_pt.exists() and cls_ml.exists() and rep_ml.exists()):
        pytest.skip("V4 candidate artifacts not yet trained in models_v4/")

    import coremltools as ct
    import torch

    cls_blob = torch.load(cls_pt, map_location="cpu", weights_only=True)
    rep_blob = torch.load(rep_pt, map_location="cpu", weights_only=True)
    classes = list(cls_blob["classes"])
    temp = float(cls_blob["temperature"])
    assert len(classes) == 38

    pt_cls = OpenExerciseClassifier(num_classes=len(classes), in_channels=12, embedding_dim=64, sub_centers=2, cos_scale=16.0)
    pt_cls.load_state_dict(cls_blob["state_dict"])
    pt_cls.eval()

    pt_rep = OpenRepCounter(in_channels=8)
    pt_rep.load_state_dict(rep_blob["state_dict"])
    pt_rep.eval()

    ml_cls = ct.models.MLModel(str(cls_ml))
    ml_rep = ct.models.MLModel(str(rep_ml))

    sim = simulate_exercise(HumanizationConfig(exercise_id="dumbbell_bicep_curl", reps=6, seed=99))
    st9 = sim.left_watch.canonical9
    x12 = stream9_to_cls12(st9[:, 100:100 + CLS_WINDOW])[None, :, :]
    x8 = stream6_to_rep8(st9[0:6, 50:50 + REP_WINDOW])[None, :, :]

    with torch.no_grad():
        pt_lg, pt_emb = pt_cls.forward_with_embedding(torch.from_numpy(x12), temperature=temp)
        pt_rp = pt_rep(torch.from_numpy(x8))

    cm_cls_out = ml_cls.predict({"imu_window": x12})
    cm_rep_out = ml_rep.predict({"imu_window": x8})

    assert cm_cls_out["logits"].shape == (1, 38)
    assert cm_cls_out["embedding"].shape == (1, 64)
    assert cm_rep_out["rep_signal"].shape == (1, 5, REP_WINDOW)
    assert np.all(np.isfinite(cm_cls_out["logits"]))
    assert np.all(np.isfinite(cm_cls_out["embedding"]))
    assert np.all(np.isfinite(cm_rep_out["rep_signal"]))
    assert float(np.max(np.abs(cm_cls_out["logits"] - pt_lg.numpy()))) < 0.25
    assert float(np.max(np.abs(cm_rep_out["rep_signal"] - pt_rp.numpy()))) < 0.05

    # Metadata & benchmark JSON presence
    meta = json.loads((m4_dir / "v4_metadata.json").read_text(encoding="utf-8"))
    bench = json.loads((m4_dir / "v4_benchmark_report.json").read_text(encoding="utf-8"))
    assert meta["num_classes"] == 38
    assert isinstance(meta["promoted_to_app"], bool)
    assert "v3_baseline" in bench and "v4_candidate" in bench
