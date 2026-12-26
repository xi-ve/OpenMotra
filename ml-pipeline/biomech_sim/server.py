#!/usr/bin/env python3
"""
Local HTTP Server for the OpenMotra 3D Dual Apple Watch Biomechanical IMU Visual Studio.

Run:
    ml-pipeline/.venv/bin/python -m biomech_sim.server --port 8765
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import math
import sys
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Tuple
from urllib.parse import parse_qs, urlparse

import numpy as np

ML_ROOT = Path(__file__).resolve().parent.parent
if str(ML_ROOT) not in sys.path:
    sys.path.insert(0, str(ML_ROOT))

from biomech_sim.catalog_compiler import load_full_catalog_specs
from biomech_sim.continuous_timeline import DEFAULT_TIMELINE_EXERCISES, simulate_continuous_gym_session
from biomech_sim.evaluator import get_evaluator
from biomech_sim.exercises import EXERCISE_SPECS
from biomech_sim.kinematics import (
    BONE_CONNECTIONS,
    JOINT_NAMES,
    HumanizationConfig,
    SimulationResult,
    simulate_exercise,
)

STATIC_DIR = Path(__file__).resolve().parent / "static"
MAX_POST_BYTES = 64 * 1024  # 64 KiB strict ceiling on POST JSON bodies

STATIC_ALLOWLIST: Dict[str, Tuple[str, str]] = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/index.html": ("index.html", "text/html; charset=utf-8"),
    "/studio.css": ("studio.css", "text/css; charset=utf-8"),
    "/renderer3d.js": ("renderer3d.js", "application/javascript; charset=utf-8"),
    "/charts.js": ("charts.js", "application/javascript; charset=utf-8"),
    "/app.js": ("app.js", "application/javascript; charset=utf-8"),
}

FULL_SPECS = load_full_catalog_specs()
FLAGSHIP_IDS = set(EXERCISE_SPECS.keys())


def _full_exercise_metadata() -> list:
    ordered = (
        [s for s in EXERCISE_SPECS.values() if s.category != "non_exercise"]
        + [s for s in EXERCISE_SPECS.values() if s.category == "non_exercise"]
        + sorted(
            [s for k, s in FULL_SPECS.items() if k not in FLAGSHIP_IDS],
            key=lambda s: s.name.lower(),
        )
    )
    return [
        {
            "exercise_id": s.exercise_id,
            "name": s.name,
            "category": s.category,
            "active_arms": s.active_arms,
            "flagship": s.exercise_id in FLAGSHIP_IDS,
            "default_tempo_s": s.default_tempo_s,
            "has_weight_stack": s.has_weight_stack,
            "real_dataset_match": s.real_dataset_match,
            "description": s.description,
        }
        for s in ordered
    ]


def _parse_float(
    payload: Dict[str, Any],
    key: str,
    default: float,
    lo: float,
    hi: float,
    *,
    strict: bool = False,
) -> float:
    if key not in payload:
        return default
    raw = payload[key]
    if isinstance(raw, bool) or raw is None:
        if strict:
            raise ValueError(f"Invalid float for {key!r}: {raw!r}")
        return default
    try:
        v = float(raw)
        if not np.isfinite(v):
            if strict:
                raise ValueError(f"Non-finite float for {key!r}: {raw!r}")
            return default
        return max(lo, min(hi, v))
    except (TypeError, ValueError) as exc:
        if strict:
            raise ValueError(f"Invalid float for {key!r}: {raw!r}") from exc
        return default


def _parse_int(
    payload: Dict[str, Any],
    key: str,
    default: int,
    lo: int,
    hi: int,
    *,
    strict: bool = False,
) -> int:
    if key not in payload:
        return default
    raw = payload[key]
    if isinstance(raw, bool) or raw is None:
        if strict:
            raise ValueError(f"Invalid integer for {key!r}: {raw!r}")
        return default
    try:
        if isinstance(raw, float) and (not math.isfinite(raw) or not raw.is_integer()):
            if strict:
                raise ValueError(f"Invalid integer for {key!r}: {raw!r}")
            if not math.isfinite(raw):
                return default
        return max(lo, min(hi, int(raw)))
    except (TypeError, ValueError, OverflowError) as exc:
        if strict:
            raise ValueError(f"Invalid integer for {key!r}: {raw!r}") from exc
        return default


def _parse_bool(
    payload: Dict[str, Any],
    key: str,
    default: bool,
    *,
    strict: bool = False,
) -> bool:
    if key not in payload:
        return default
    raw = payload[key]
    if isinstance(raw, bool):
        return raw
    if isinstance(raw, str):
        low = raw.strip().lower()
        if low in ("1", "true", "yes", "on"):
            return True
        if low in ("0", "false", "no", "off"):
            return False
        if strict:
            raise ValueError(f"Invalid boolean for {key!r}: {raw!r}")
        return False
    if isinstance(raw, int) and raw in (0, 1):
        return bool(raw)
    if strict:
        raise ValueError(f"Invalid boolean for {key!r}: {raw!r}")
    return bool(raw)


def _parse_config(payload: Dict[str, Any]) -> HumanizationConfig:
    defaults = HumanizationConfig()
    ex_id = str(payload.get("exercise_id", defaults.exercise_id))
    if ex_id not in FULL_SPECS:
        ex_id = defaults.exercise_id
    spec = FULL_SPECS[ex_id]

    return HumanizationConfig(
        exercise_id=ex_id,
        reps=_parse_int(payload, "reps", defaults.reps, 0, 30),
        tempo_s=_parse_float(payload, "tempo_s", spec.default_tempo_s, 0.9, 6.0),
        concentric_ratio=_parse_float(payload, "concentric_ratio", defaults.concentric_ratio, 0.25, 0.65),
        pause_top_s=_parse_float(payload, "pause_top_s", defaults.pause_top_s, 0.0, 1.0),
        pause_bottom_s=_parse_float(payload, "pause_bottom_s", defaults.pause_bottom_s, 0.0, 1.0),
        tempo_jitter=_parse_float(payload, "tempo_jitter", defaults.tempo_jitter, 0.0, 0.35),
        fatigue_slowdown=_parse_float(payload, "fatigue_slowdown", defaults.fatigue_slowdown, 0.0, 0.8),
        fatigue_rom_decay=_parse_float(payload, "fatigue_rom_decay", defaults.fatigue_rom_decay, 0.0, 0.30),
        load_tremor=_parse_float(payload, "load_tremor", defaults.load_tremor, 0.0, 1.0),
        strap_wobble=_parse_float(payload, "strap_wobble", defaults.strap_wobble, 0.0, 1.0),
        mount_offset_deg=_parse_float(payload, "mount_offset_deg", defaults.mount_offset_deg, 0.0, 22.0),
        bilateral_asymmetry=_parse_float(payload, "bilateral_asymmetry", defaults.bilateral_asymmetry, 0.0, 1.0),
        stack_clank=_parse_float(payload, "stack_clank", defaults.stack_clank, 0.0, 1.0),
        sensor_noise=_parse_float(payload, "sensor_noise", defaults.sensor_noise, 0.0, 1.0),
        lead_rest_s=_parse_float(payload, "lead_rest_s", defaults.lead_rest_s, 0.2, 4.0),
        trail_rest_s=_parse_float(payload, "trail_rest_s", defaults.trail_rest_s, 0.2, 4.0),
        left_crown_left=_parse_bool(payload, "left_crown_left", defaults.left_crown_left),
        right_crown_left=_parse_bool(payload, "right_crown_left", defaults.right_crown_left),
        arm_length_scale=_parse_float(payload, "arm_length_scale", defaults.arm_length_scale, 0.85, 1.18),
        seed=_parse_int(payload, "seed", defaults.seed, 0, 999999),
    )


def _parse_timeline_request(payload: Dict[str, Any]) -> Dict[str, Any]:
    """Strictly validates and parses a POST /api/simulate_timeline JSON payload."""
    if "exercises" in payload:
        raw_ex = payload["exercises"]
        if not isinstance(raw_ex, list):
            raise ValueError(f"Invalid 'exercises': expected a list, got {type(raw_ex).__name__}")
        exercises = [
            str(e)
            for e in raw_ex[:4]
            if isinstance(e, str) and e in FULL_SPECS and FULL_SPECS[e].category != "non_exercise"
        ]
        if not exercises:
            exercises = list(DEFAULT_TIMELINE_EXERCISES)
    else:
        exercises = list(DEFAULT_TIMELINE_EXERCISES)

    reps = _parse_int(payload, "reps", 8, 3, 30, strict=True) if "reps" in payload else None
    return {
        "exercises": exercises,
        "sets_per_exercise": _parse_int(payload, "sets_per_exercise", 2, 1, 3, strict=True),
        "reps": reps,
        "walk_duration_s": _parse_float(payload, "walk_duration_s", 4.5, 1.0, 20.0, strict=True),
        "adjust_duration_s": _parse_float(payload, "adjust_duration_s", 3.5, 1.0, 20.0, strict=True),
        "transition_s": _parse_float(payload, "transition_s", 1.2, 0.2, 5.0, strict=True),
        "include_drop_set": _parse_bool(payload, "include_drop_set", True, strict=True),
        "include_streams": _parse_bool(payload, "include_streams", False, strict=True),
        "seed": _parse_int(payload, "seed", 42, 0, 999999, strict=True),
    }


def _round_list(arr: np.ndarray, decimals: int = 4) -> list:
    return np.round(arr.astype(np.float64), decimals).tolist()


def _serialize_simulation(sim: SimulationResult, eval_data: Dict[str, Any]) -> Dict[str, Any]:
    eq_ser = {
        k: (_round_list(v, 4) if isinstance(v, np.ndarray) else v)
        for k, v in sim.equipment.items()
    }
    return {
        "exercise_id": sim.exercise_id,
        "exercise_name": sim.exercise_name,
        "category": sim.category,
        "active_arms": sim.active_arms,
        "real_dataset_match": sim.real_dataset_match,
        "config": sim.config,
        "fs": sim.fs,
        "n_frames": int(len(sim.timestamps)),
        "duration_s": round(float(sim.timestamps[-1]), 2) if len(sim.timestamps) else 0.0,
        "ground_truth_reps": sim.ground_truth_reps,
        "joint_names": JOINT_NAMES,
        "bones": BONE_CONNECTIONS,
        "timestamps": _round_list(sim.timestamps, 3),
        "rep_phase": _round_list(sim.rep_phase, 3),
        "active_mask": _round_list(sim.active_mask, 2),
        "rep_peaks_idx": sim.rep_peaks_idx,
        "rep_bounds_idx": sim.rep_bounds_idx,
        "joints": _round_list(sim.joints, 4),
        "equipment": eq_ser,
        "left_watch": {
            "stream9": _round_list(sim.left_watch.stream9, 4),
            "canonical9": _round_list(sim.left_watch.canonical9, 4),
            "positions": _round_list(sim.left_watch.positions, 4),
            "axes": _round_list(sim.left_watch.axes, 4),
            "speed": _round_list(sim.left_watch.speed, 3),
        },
        "right_watch": {
            "stream9": _round_list(sim.right_watch.stream9, 4),
            "canonical9": _round_list(sim.right_watch.canonical9, 4),
            "positions": _round_list(sim.right_watch.positions, 4),
            "axes": _round_list(sim.right_watch.axes, 4),
            "speed": _round_list(sim.right_watch.speed, 3),
        },
        "evaluation": eval_data,
    }


def _sim_to_csv(sim: SimulationResult) -> str:
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow([
        "timestamp_s", "active", "rep_phase",
        "L_uax", "L_uay", "L_uaz", "L_gx", "L_gy", "L_gz", "L_gravx", "L_gravy", "L_gravz",
        "R_uax", "R_uay", "R_uaz", "R_gx", "R_gy", "R_gz", "R_gravx", "R_gravy", "R_gravz",
        "Rcanon_uax", "Rcanon_uay", "Rcanon_uaz", "Rcanon_gx", "Rcanon_gy", "Rcanon_gz",
        "Rcanon_gravx", "Rcanon_gravy", "Rcanon_gravz",
    ])
    L = sim.left_watch.stream9
    R = sim.right_watch.stream9
    Rc = sim.right_watch.canonical9
    for i in range(len(sim.timestamps)):
        w.writerow([
            f"{sim.timestamps[i]:.4f}", int(sim.active_mask[i] > 0.5), f"{sim.rep_phase[i]:.4f}",
            *[f"{L[c, i]:.5f}" for c in range(9)],
            *[f"{R[c, i]:.5f}" for c in range(9)],
            *[f"{Rc[c, i]:.5f}" for c in range(9)],
        ])
    return buf.getvalue()


class StudioHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: Any) -> None:
        return

    def _send_json(self, data: Any, status: int = 200) -> None:
        raw = json.dumps(data, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _send_bytes(self, raw: bytes, content_type: str, filename: str | None = None) -> None:
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(raw)))
        if filename:
            self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path

        if path in STATIC_ALLOWLIST:
            filename, content_type = STATIC_ALLOWLIST[path]
            file_path = STATIC_DIR / filename
            if not file_path.is_file():
                self.send_error(404, "Not found")
                return
            self._send_bytes(file_path.read_bytes(), content_type)
            return

        if path == "/api/exercises":
            ev = get_evaluator()
            self._send_json({
                "exercises": _full_exercise_metadata(),
                "total": len(FULL_SPECS),
                "model_version": ev.model_version,
            })
            return

        if path == "/api/export.csv":
            qs = {k: v[0] for k, v in parse_qs(parsed.query).items()}
            cfg = _parse_config(qs)
            sim = simulate_exercise(cfg, spec=FULL_SPECS[cfg.exercise_id])
            csv_txt = _sim_to_csv(sim)
            fname = f"openmotra_sim_{cfg.exercise_id}_seed{cfg.seed}.csv"
            self._send_bytes(csv_txt.encode("utf-8"), "text/csv; charset=utf-8", filename=fname)
            return

        self.send_error(404, "Not found")

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path not in ("/api/simulate", "/api/simulate_timeline"):
            self.send_error(404, "Not found")
            return

        raw_len = self.headers.get("Content-Length", "0")
        try:
            length = int(raw_len)
        except ValueError:
            self._send_json({"error": "Invalid Content-Length header"}, status=400)
            return

        if length < 0:
            self._send_json({"error": "Invalid Content-Length header"}, status=400)
            return
        if length > MAX_POST_BYTES:
            self._send_json({"error": "Payload exceeds maximum allowed size (64 KB)"}, status=413)
            return

        try:
            body = self.rfile.read(length) if length > 0 else b"{}"
            payload = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json({"error": "Malformed JSON payload"}, status=400)
            return

        if not isinstance(payload, dict):
            self._send_json({"error": "JSON payload must be an object"}, status=400)
            return

        if parsed.path == "/api/simulate_timeline":
            self._handle_simulate_timeline(payload)
            return

        try:
            cfg = _parse_config(payload)
            try:
                real_idx = max(0, int(payload.get("real_sample_idx", 0)))
            except (TypeError, ValueError):
                real_idx = 0
            sim = simulate_exercise(cfg, spec=FULL_SPECS[cfg.exercise_id])
            ev = get_evaluator().evaluate_simulation(sim, real_sample_idx=real_idx)
            self._send_json(_serialize_simulation(sim, ev))
        except Exception:
            traceback.print_exc()
            self._send_json({"error": "Internal simulation error"}, status=500)

    def _handle_simulate_timeline(self, payload: Dict[str, Any]) -> None:
        try:
            params = _parse_timeline_request(payload)
        except ValueError as exc:
            self._send_json({"error": str(exc)}, status=400)
            return

        try:
            tl = simulate_continuous_gym_session(
                exercises=params["exercises"],
                sets_per_exercise=params["sets_per_exercise"],
                reps=params["reps"],
                walk_duration_s=params["walk_duration_s"],
                adjust_duration_s=params["adjust_duration_s"],
                transition_s=params["transition_s"],
                include_drop_set=params["include_drop_set"],
                seed=params["seed"],
                specs=FULL_SPECS,
            )
            self._send_json(tl.to_summary_dict(include_streams=params["include_streams"]))
        except Exception:
            traceback.print_exc()
            self._send_json({"error": "Internal timeline simulation error"}, status=500)


def main() -> None:
    parser = argparse.ArgumentParser(description="OpenMotra 3D Dual Apple Watch Biomechanical IMU Simulator")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()

    print("[OpenMotra Sim] Loading kinetic models & real human reference pool...", flush=True)
    ev = get_evaluator()
    print(
        f"[OpenMotra Sim] Ready! Model={ev.model_version} ({len(ev.classes)} classes) | "
        f"Real classes indexed={len(ev.real_samples_by_class)} | "
        f"Listening on http://{args.host}:{args.port}",
        flush=True,
    )
    server = ThreadingHTTPServer((args.host, args.port), StudioHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[OpenMotra Sim] Shutting down.", flush=True)


if __name__ == "__main__":
    main()
