"""
Comprehensive Verification Suite for OpenMotra Biomechanical Simulator & V3.1 ML Pipeline.
"""

from __future__ import annotations

import http.client
import json
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
import sys

import numpy as np
import pytest

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import CATALOG_JSON, load_full_catalog_specs
from biomech_sim.dataset_builder import emit_watch_records
from biomech_sim.evaluator import LiveKineticEvaluator
from biomech_sim.exercises import ALL_SPECS
from biomech_sim.kinematics import (
    HumanizationConfig,
    canonicalize_watch_stream,
    get_real_noise_subjects,
    simulate_exercise,
)
from biomech_sim.server import MAX_POST_BYTES, StudioHandler
from features import MMFIT_TEST_WORKOUTS, MMFIT_TRAIN_WORKOUTS, MMFIT_VAL_WORKOUTS
from train_v3_hybrid import SIM_ID_TO_V3_CLASS, V3_CLASSES_35


# ---------------------------------------------------------------------------
# 1 & 2. Catalog Completeness, Zero Duplicates, Canonical ID Parity
# ---------------------------------------------------------------------------

def test_catalog_completeness_and_canonical_ids():
    raw_items = json.loads(CATALOG_JSON.read_text(encoding="utf-8"))
    catalog_ids = [x["id"] for x in raw_items]
    assert len(catalog_ids) == len(set(catalog_ids)) == 701

    specs = load_full_catalog_specs()
    # Exact 701 exercises.json lifts + 8 hard negatives = 709 specs (zero duplicates)
    assert len(specs) == 709

    non_neg_ids = {k for k, sp in specs.items() if sp.category != "non_exercise"}
    neg_ids = {k for k, sp in specs.items() if sp.category == "non_exercise"}
    assert non_neg_ids == set(catalog_ids)
    assert len(neg_ids) == 8

    # Flagship ALL_SPECS has zero duplicate IDs and all non-negatives exist verbatim in exercises.json
    flagship_ids = [s.exercise_id for s in ALL_SPECS]
    assert len(flagship_ids) == len(set(flagship_ids))
    for s in ALL_SPECS:
        if s.category != "non_exercise":
            assert s.exercise_id in non_neg_ids, f"Flagship {s.exercise_id} missing from exercises.json"

    # Every V3_CLASSES_35 lift exists verbatim in exercises.json
    for cls_id in V3_CLASSES_35:
        if cls_id != "non_exercise":
            assert cls_id in non_neg_ids, f"V3 class {cls_id} missing from exercises.json"


def test_sim_id_to_v3_class_all_exist_in_specs():
    specs = load_full_catalog_specs()
    assert "sumo_barbell_deadlift" not in SIM_ID_TO_V3_CLASS
    for sim_id, v3_cls in SIM_ID_TO_V3_CLASS.items():
        assert sim_id in specs, f"SIM_ID_TO_V3_CLASS key {sim_id!r} missing from compiled specs"
        assert v3_cls in V3_CLASSES_35, f"Mapped class {v3_cls!r} not in V3_CLASSES_35"


# ---------------------------------------------------------------------------
# 3. Right-Handed Gravity Alignment vs Real MM-Fit Watches
# ---------------------------------------------------------------------------

@pytest.mark.parametrize(
    "exercise_id",
    ["dumbbell_bicep_curl", "barbell_row", "overhead_press", "lateral_raise", "push_up"],
)
def test_mmfit_right_handed_gravity_alignment(exercise_id: str):
    real_npz = ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz"
    if not real_npz.exists():
        pytest.skip("real_imu_sets_v2.npz not present")

    z = np.load(real_npz, allow_pickle=True)
    streams, ex_ids, datasets = z["streams"], z["exercise_ids"], z["datasets"]
    mm_idx = [i for i in range(len(ex_ids)) if str(ex_ids[i]) == exercise_id and str(datasets[i]) == "mmfit"]
    assert len(mm_idx) > 0

    real_g = np.mean([streams[i][6:9].mean(axis=1) for i in mm_idx], axis=0)
    cfg = HumanizationConfig(
        exercise_id=exercise_id,
        reps=8,
        bilateral_asymmetry=0.0,
        mount_offset_deg=0.0,
        sensor_noise=0.0,
        load_tremor=0.0,
        strap_wobble=0.0,
        stack_clank=0.0,
        seed=42,
    )
    sim = simulate_exercise(cfg)
    active = sim.active_mask > 0.5
    sim_g = sim.left_watch.canonical9[6:9, active].mean(axis=1)

    cos = float(np.dot(real_g, sim_g) / (np.linalg.norm(real_g) * np.linalg.norm(sim_g)))
    assert cos > 0.75, f"{exercise_id}: gravity cosine {cos:.3f} <= 0.75 (real={real_g}, sim={sim_g})"
    assert np.sign(sim_g[1]) == np.sign(real_g[1]), (
        f"{exercise_id}: grav_y sign mismatch (real={real_g[1]:+.3f}, sim={sim_g[1]:+.3f})"
    )


# ---------------------------------------------------------------------------
# 4. Exact Left <-> Right Canonical Symmetry Across All 4 Crown Combinations
# ---------------------------------------------------------------------------

@pytest.mark.parametrize(
    "exercise_id",
    [
        "dumbbell_bicep_curl",
        "barbell_bench_press",
        "overhead_press",
        "barbell_row",
        "lateral_raise",
        "push_up",
        "cable_v_handle_seated_row",
        "machine_chest_press",
        "preacher_curl",
        "tricep_pushdown",
        "skull_crusher",
        "pull_up",
    ],
)
def test_exact_left_right_canonical_symmetry_all_4_crown_combos(exercise_id: str):
    for left_crown_left in (False, True):
        for right_crown_left in (False, True):
            cfg = HumanizationConfig(
                exercise_id=exercise_id,
                reps=4,
                bilateral_asymmetry=0.0,
                mount_offset_deg=0.0,
                sensor_noise=0.0,
                load_tremor=0.0,
                strap_wobble=0.0,
                stack_clank=0.0,
                left_crown_left=left_crown_left,
                right_crown_left=right_crown_left,
                seed=7,
            )
            sim = simulate_exercise(cfg)
            diff = float(np.max(np.abs(sim.left_watch.canonical9 - sim.right_watch.canonical9)))
            assert diff < 1e-4, (
                f"{exercise_id} (L_crown={left_crown_left}, R_crown={right_crown_left}): "
                f"max |L_canon - R_canon| = {diff:.6e}"
            )


def test_canonicalize_watch_stream_matches_swift_formula():
    st = np.arange(1, 19, dtype=np.float32).reshape(9, 2)
    # Left wrist, crown left -> R_z(pi) negates x, y across all 3 triads
    c_ll = canonicalize_watch_stream(st, is_right_wrist=False, is_crown_left=True)
    assert np.allclose(c_ll[[0, 1, 3, 4, 6, 7]], -st[[0, 1, 3, 4, 6, 7]])
    assert np.allclose(c_ll[[2, 5, 8]], st[[2, 5, 8]])

    # Right wrist, crown right -> sagittal reflection (-x,+y,+z) polar, (+x,-y,-z) gyro
    c_rr = canonicalize_watch_stream(st, is_right_wrist=True, is_crown_left=False)
    assert np.allclose(c_rr[[0, 4, 5, 6]], -st[[0, 4, 5, 6]])
    assert np.allclose(c_rr[[1, 2, 3, 7, 8]], st[[1, 2, 3, 7, 8]])

    # Right wrist, crown left -> R_z(pi) THEN sagittal reflection
    c_rl = canonicalize_watch_stream(st, is_right_wrist=True, is_crown_left=True)
    expected = canonicalize_watch_stream(c_ll, is_right_wrist=True, is_crown_left=False)
    assert np.allclose(c_rl, expected)


# ---------------------------------------------------------------------------
# 5. Misrouting & Unilateral / Alternating Regression Tests
# ---------------------------------------------------------------------------

def _active_wrist_rom_m(sim) -> float:
    m = sim.active_mask > 0.5
    pos = sim.left_watch.positions[m] if sim.active_arms != "right" else sim.right_watch.positions[m]
    return float(np.linalg.norm(pos.max(axis=0) - pos.min(axis=0)))


def test_hammer_curl_not_routed_to_wrist_curl():
    for eid in ("hammer_curl", "cross_body_dumbbell_hammer_curl"):
        sim_h = simulate_exercise(HumanizationConfig(exercise_id=eid, reps=5, seed=11))
        sim_w = simulate_exercise(HumanizationConfig(exercise_id="dumbbell_forearm_curl", reps=5, seed=11))
        # Hammer curl has large vertical wrist sweep (>0.35 m), forearm wrist curl is tiny (<0.15 m)
        assert _active_wrist_rom_m(sim_h) > 0.35, f"{eid} wrist ROM too small (misrouted to wrist curl!)"
        assert _active_wrist_rom_m(sim_w) < 0.15
        # Hammer curl is standing (pelvis y > 0.70 m), forearm curl is seated (pelvis y ~ 0.46 m)
        assert float(sim_h.joints[:, 0, 1].mean()) > 0.70


def test_reverse_dumbbell_wrist_curl_routes_to_reverse_forearm_curl():
    cfg_rev = HumanizationConfig(exercise_id="reverse_dumbbell_wrist_curl", reps=5, bilateral_asymmetry=0.0, mount_offset_deg=0.0, sensor_noise=0.0, seed=13)
    cfg_ref = HumanizationConfig(exercise_id="dumbbell_reverse_forearm_curl", reps=5, bilateral_asymmetry=0.0, mount_offset_deg=0.0, sensor_noise=0.0, seed=13)
    cfg_tri = HumanizationConfig(exercise_id="tricep_pushdown", reps=5, bilateral_asymmetry=0.0, mount_offset_deg=0.0, sensor_noise=0.0, seed=13)
    s_rev = simulate_exercise(cfg_rev)
    s_ref = simulate_exercise(cfg_ref)
    s_tri = simulate_exercise(cfg_tri)

    assert np.allclose(s_rev.left_watch.canonical9, s_ref.left_watch.canonical9, atol=1e-4)
    assert _active_wrist_rom_m(s_rev) < 0.15
    assert _active_wrist_rom_m(s_tri) > 0.35


def test_incline_machine_chest_press_is_machine_press_not_incline_db():
    s_inc_mach = simulate_exercise(HumanizationConfig(exercise_id="incline_machine_chest_press", reps=5, seed=17))
    s_inc_db = simulate_exercise(HumanizationConfig(exercise_id="incline_dumbbell_press", reps=5, seed=17))

    assert s_inc_mach.equipment["type"] == "machine_levers"
    assert s_inc_db.equipment["type"] == "dumbbells_seated"
    # Machine press pushes predominantly forward (+Z), incline DB presses predominantly up (+Y)
    m = s_inc_mach.active_mask > 0.5
    pos_m = s_inc_mach.left_watch.positions[m]
    dz_m = float(pos_m[:, 2].max() - pos_m[:, 2].min())
    dy_m = float(pos_m[:, 1].max() - pos_m[:, 1].min())
    assert dz_m > dy_m, f"incline_machine_chest_press should push mostly forward (dz={dz_m:.3f}, dy={dy_m:.3f})"


@pytest.mark.parametrize(
    "eid",
    ["landmine_press", "single_arm_tricep_pushdown", "single_arm_cable_pullover", "single_arm_lat_pulldown"],
)
def test_unilateral_emits_only_moving_arm(eid: str):
    specs = load_full_catalog_specs()
    assert specs[eid].active_arms in ("left", "right"), f"{eid} expected unilateral active_arms"

    for side in ("left", "right"):
        sim = simulate_exercise(
            HumanizationConfig(exercise_id=eid, reps=5, bilateral_asymmetry=0.0, sensor_noise=0.0, unilateral_side=side, seed=19)
        )
        assert sim.active_arms == side
        records = emit_watch_records(sim)
        assert len(records) == 1, f"{eid} must emit ONLY 1 active arm record, got {len(records)}"
        assert records[0][0] == side

        # Moving arm has strong motion; idle arm has minimal motion
        m = sim.active_mask > 0.5
        rms_l = float(np.sqrt(np.mean(sim.left_watch.canonical9[0:3, m] ** 2)))
        rms_r = float(np.sqrt(np.mean(sim.right_watch.canonical9[0:3, m] ** 2)))
        gyr_l = float(np.sqrt(np.mean(sim.left_watch.canonical9[3:6, m] ** 2)))
        gyr_r = float(np.sqrt(np.mean(sim.right_watch.canonical9[3:6, m] ** 2)))
        moving_rms, idle_rms = (rms_l, rms_r) if side == "left" else (rms_r, rms_l)
        moving_gyr, idle_gyr = (gyr_l, gyr_r) if side == "left" else (gyr_r, gyr_l)
        assert moving_rms > idle_rms * 3.0, f"{eid} ({side}): moving_acc={moving_rms:.4f}, idle_acc={idle_rms:.4f}"
        assert moving_gyr > idle_gyr * 5.0, f"{eid} ({side}): moving_gyr={moving_gyr:.4f}, idle_gyr={idle_gyr:.4f}"


def test_alternating_exercise_has_per_arm_shifted_targets():
    specs = load_full_catalog_specs()
    eid = "alternating_dumbbell_hammer_curl"
    assert specs[eid].active_arms == "alternating"
    sim = simulate_exercise(HumanizationConfig(exercise_id=eid, reps=5, bilateral_asymmetry=0.0, sensor_noise=0.0, seed=23))
    assert sim.active_arms == "alternating"
    assert sim.targets5_right is not None
    pk_l = int(np.argmax(sim.targets5[2]))
    pk_r = int(np.argmax(sim.targets5_right[2]))
    assert pk_r > pk_l + 15, f"Alternating right peaks should be shifted after left (pk_l={pk_l}, pk_r={pk_r})"
    records = emit_watch_records(sim)
    assert len(records) == 2


# ---------------------------------------------------------------------------
# 6 & 7. Zero Test-Set Noise Leakage & Memoized Catalog Caching
# ---------------------------------------------------------------------------

def test_real_noise_residuals_zero_val_or_test_leakage():
    subjs = get_real_noise_subjects()
    real_npz = ML_ROOT / "data" / "raw" / "real_imu_sets_v2.npz"
    if real_npz.exists():
        assert len(subjs) > 0
        assert subjs.issubset(MMFIT_TRAIN_WORKOUTS)
    assert subjs.isdisjoint(MMFIT_VAL_WORKOUTS)
    assert subjs.isdisjoint(MMFIT_TEST_WORKOUTS)


def test_load_full_catalog_specs_is_memoized():
    s1 = load_full_catalog_specs()
    s2 = load_full_catalog_specs()
    assert s1 is s2


def test_evaluator_explicit_v2_mode():
    ev_v2 = LiveKineticEvaluator(model_version="v2")
    if (ML_ROOT / "artifacts" / "classifier_v2.pt").exists():
        assert len(ev_v2.classes) == 18
        assert ev_v2.model_version.startswith("2")


# ---------------------------------------------------------------------------
# 8. Hardened Studio Server Tests (413 Oversized, 400 Non-Dict, Allowlist)
# ---------------------------------------------------------------------------

@pytest.fixture(scope="module")
def studio_server():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), StudioHandler)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    yield ("127.0.0.1", port)
    srv.shutdown()
    srv.server_close()


def test_server_rejects_oversized_post_413(studio_server):
    host, port = studio_server
    conn = http.client.HTTPConnection(host, port, timeout=5)
    big_body = b"{" + b'"x":"' + b"a" * (MAX_POST_BYTES + 1024) + b'"}'
    conn.request("POST", "/api/simulate", body=big_body, headers={"Content-Type": "application/json"})
    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    assert resp.status == 413, f"Expected 413, got {resp.status}: {body}"


def test_server_rejects_non_dict_json_400(studio_server):
    host, port = studio_server
    for bad in (b"[1, 2, 3]", b'"hello"', b"42", b"{not valid json"):
        conn = http.client.HTTPConnection(host, port, timeout=5)
        conn.request("POST", "/api/simulate", body=bad, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        body = resp.read()
        conn.close()
        assert resp.status == 400, f"Payload {bad!r}: expected 400, got {resp.status}: {body}"


def test_server_static_allowlist_and_traversal_blocked(studio_server):
    host, port = studio_server
    for path in ("/", "/studio.css", "/renderer3d.js", "/charts.js", "/app.js", "/api/exercises"):
        conn = http.client.HTTPConnection(host, port, timeout=5)
        conn.request("GET", path)
        resp = conn.getresponse()
        data = resp.read()
        conn.close()
        assert resp.status == 200 and len(data) > 0, f"GET {path} failed: {resp.status}"

    for bad_path in ("/../server.py", "/../../pyproject.toml", "/static/index.html", "/etc/passwd"):
        conn = http.client.HTTPConnection(host, port, timeout=5)
        conn.request("GET", bad_path)
        resp = conn.getresponse()
        resp.read()
        conn.close()
        assert resp.status == 404, f"GET {bad_path} should be 404, got {resp.status}"


def test_server_happy_path_simulate_200_and_alternating(studio_server):
    host, port = studio_server
    for eid in ("preacher_curl", "alternating_dumbbell_bicep_curl"):
        conn = http.client.HTTPConnection(host, port, timeout=15)
        body = json.dumps({"exercise_id": eid, "reps": 6, "seed": 42}).encode("utf-8")
        conn.request("POST", "/api/simulate", body=body, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        assert resp.status == 200, f"POST /api/simulate ({eid}) failed: {resp.status} {raw[:200]}"
        payload = json.loads(raw)
        ev = payload["evaluation"]
        assert "left_eval" in ev and "right_eval" in ev
        assert "left_v2" not in ev and "right_v2" not in ev
        assert ev["left_eval"]["available"] is True
        assert ev["right_eval"]["available"] is True
        if eid == "preacher_curl":
            assert ev["left_eval"]["top3"][0]["class_id"] == "preacher_curl"
