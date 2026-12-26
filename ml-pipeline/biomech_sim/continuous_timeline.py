"""
Continuous Multi-Set Gym Timeline Simulator (`simulate_continuous_gym_session`).

Synthesizes realistic, physically seamless 50 Hz gym workout timelines combining:
  walk -> adjust_machine -> working_set (progressive fatigue & tempo drift)
  -> rest_or_phone_scroll -> second_set / drop_set -> transition_to_next_exercise -> ...

Zero discontinuity spikes: stitches 200 Hz 3D articulated poses across phases with C1 cubic
Hermite pose + parallel-transported dorsal bridges and runs
`biomech_sim.kinematics.extract_watch_track` ONCE across the full session with a single
persistent Watch mount offset & sensor bias.

Returns exact per-frame `(exercise_id, phase, set_index, rep_index)` ground truth,
contiguous segment boundaries, and full-session 5-ch rep-counting targets.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np

from .catalog_compiler import load_full_catalog_specs
from .dataset_builder import sample_human_profile
from .kinematics import (
    FS_OUT,
    FS_SIM,
    OVERSAMPLE,
    HumanizationConfig,
    WatchTrack,
    build_humanized_timeline,
    build_targets5,
    extract_watch_track,
    min_jerk,
    normalize_vec,
    rodrigues_batch,
)
from .rig import ExerciseSpec

DEFAULT_TIMELINE_EXERCISES: Tuple[str, ...] = (
    "dumbbell_bicep_curl",
    "barbell_bench_press",
)

REST_BEHAVIOR_IDS: Tuple[str, ...] = (
    "non_exercise_phone_towel",
    "non_exercise_drinking_water",
    "non_exercise_rest",
    "non_exercise_talking_gestures",
    "non_exercise_arm_stretch",
)


@dataclass
class TimelineSegment:
    phase: str                  # "walk" | "adjust_machine" | "working_set" | "drop_set" | "rest_phone" | "transition"
    exercise_id: str            # canonical exercise ID or "non_exercise"
    set_index: int              # -1 for non-exercise phases, 0..N-1 for working/drop sets
    start_frame: int            # inclusive 50 Hz frame index
    end_frame: int              # exclusive 50 Hz frame index
    start_s: float
    end_s: float
    reps: int
    rep_peaks_idx: List[int]

    def to_dict(self) -> Dict[str, Any]:
        return {
            "phase": self.phase,
            "exercise_id": self.exercise_id,
            "set_index": int(self.set_index),
            "start_frame": int(self.start_frame),
            "end_frame": int(self.end_frame),
            "start_s": round(float(self.start_s), 3),
            "end_s": round(float(self.end_s), 3),
            "reps": int(self.reps),
            "rep_peaks_idx": [int(p) for p in self.rep_peaks_idx],
        }


@dataclass
class ContinuousTimelineResult:
    fs: float
    timestamps: np.ndarray           # (T50,) strictly increasing at 50 Hz
    left_watch: WatchTrack
    right_watch: WatchTrack
    frame_exercise_id: List[str]     # len T50
    frame_phase: List[str]           # len T50
    frame_set_index: np.ndarray      # (T50,) int32 (-1 outside sets)
    frame_rep_index: np.ndarray      # (T50,) int32 (-1 outside active reps)
    active_mask: np.ndarray          # (T50,) float32 (1.0 in active sets)
    targets5_left: np.ndarray        # (5, T50)
    targets5_right: np.ndarray       # (5, T50)
    segments: List[TimelineSegment]
    metadata: Dict[str, Any]

    def to_summary_dict(self, include_streams: bool = False) -> Dict[str, Any]:
        out: Dict[str, Any] = {
            "fs": self.fs,
            "n_frames": int(len(self.timestamps)),
            "duration_s": round(float(self.timestamps[-1]) if len(self.timestamps) else 0.0, 2),
            "segments": [s.to_dict() for s in self.segments],
            "metadata": self.metadata,
        }
        if include_streams:
            out["timestamps"] = np.round(self.timestamps.astype(np.float64), 3).tolist()
            out["frame_exercise_id"] = self.frame_exercise_id
            out["frame_phase"] = self.frame_phase
            out["frame_set_index"] = self.frame_set_index.tolist()
            out["frame_rep_index"] = self.frame_rep_index.tolist()
            out["active_mask"] = np.round(self.active_mask.astype(np.float64), 2).tolist()
            out["left_watch"] = {
                "canonical9": np.round(self.left_watch.canonical9.astype(np.float64), 4).tolist(),
                "stream9": np.round(self.left_watch.stream9.astype(np.float64), 4).tolist(),
            }
            out["right_watch"] = {
                "canonical9": np.round(self.right_watch.canonical9.astype(np.float64), 4).tolist(),
                "stream9": np.round(self.right_watch.stream9.astype(np.float64), 4).tolist(),
            }
        return out


@dataclass
class _PhaseBlock200:
    phase: str
    exercise_id: str
    set_index: int
    joints_200: np.ndarray
    dorsal_l: np.ndarray
    dorsal_r: np.ndarray
    effort_l: np.ndarray
    effort_r: np.ndarray
    clank_l: np.ndarray
    clank_r: np.ndarray
    active_l: np.ndarray
    active_r: np.ndarray
    rep_sin_l: np.ndarray
    rep_cos_l: np.ndarray
    rep_sin_r: np.ndarray
    rep_cos_r: np.ndarray
    rep_peaks_l: List[int]
    rep_peaks_r: List[int]
    rep_bounds: List[Tuple[int, int]]
    reps: int

    @property
    def n200(self) -> int:
        return int(len(self.joints_200))

    @classmethod
    def inactive(
        cls,
        phase: str,
        joints_200: np.ndarray,
        dorsal_l: np.ndarray,
        dorsal_r: np.ndarray,
    ) -> "_PhaseBlock200":
        z = np.zeros(len(joints_200), dtype=np.float64)
        return cls(
            phase=phase,
            exercise_id="non_exercise",
            set_index=-1,
            joints_200=joints_200,
            dorsal_l=dorsal_l,
            dorsal_r=dorsal_r,
            effort_l=z.copy(),
            effort_r=z.copy(),
            clank_l=z.copy(),
            clank_r=z.copy(),
            active_l=z.copy(),
            active_r=z.copy(),
            rep_sin_l=z.copy(),
            rep_cos_l=z.copy(),
            rep_sin_r=z.copy(),
            rep_cos_r=z.copy(),
            rep_peaks_l=[],
            rep_peaks_r=[],
            rep_bounds=[],
            reps=0,
        )


def _generate_phase_block_200(
    spec_id: str,
    phase: str,
    label_exercise_id: str,
    set_index: int,
    reps: int,
    duration_s: float,
    fatigue_level: float,
    profile: Dict[str, Any],
    rng: np.random.Generator,
    seed: int,
    specs: Dict[str, ExerciseSpec],
) -> _PhaseBlock200:
    """Generates one 200 Hz kinematic block (either a hard-negative phase or a working set)."""
    spec = specs[spec_id]
    is_neg = spec.category == "non_exercise"

    if is_neg:
        # `build_humanized_timeline` computes total_s = max(8.0, lead + trail + max(6, reps)*1.2)
        # We slice cleanly to requested duration_s so short transitions (3-6s) work realistically!
        cfg = HumanizationConfig(
            exercise_id=spec_id,
            reps=0,
            lead_rest_s=1.0,
            trail_rest_s=1.0,
            bilateral_asymmetry=profile["asym"],
            arm_length_scale=profile["arm_scale"],
            left_crown_left=profile["l_crown_left"],
            right_crown_left=profile["r_crown_left"],
            seed=seed,
        )
        tl = build_humanized_timeline(cfg, rng, is_non_exercise=True, active_arms="both")
        pose = spec.generator(tl, cfg, rng)
        want_n = max(int(round(2.0 * FS_SIM)), int(round(duration_s * FS_SIM)))
        n_have = tl["n"]
        if want_n <= n_have:
            start = int(rng.integers(0, max(1, n_have - want_n + 1)))
            sl = slice(start, start + want_n)
            j200, dl, dr = pose["joints"][sl], pose["dorsal_l"][sl], pose["dorsal_r"][sl]
        else:
            j200, dl, dr = pose["joints"], pose["dorsal_l"], pose["dorsal_r"]
        return _PhaseBlock200.inactive(phase=phase, joints_200=j200, dorsal_l=dl, dorsal_r=dr)

    # Active working set / drop set with progressive fatigue & tempo drift
    tempo_drift = 1.0 + 0.14 * fatigue_level
    cfg = HumanizationConfig(
        exercise_id=spec_id,
        reps=max(3, int(reps)),
        tempo_s=float(np.clip(spec.default_tempo_s * profile["tempo_bias"] * tempo_drift * rng.uniform(0.90, 1.12), 1.0, 5.2)),
        concentric_ratio=float(np.clip(profile["conc_bias"] + 0.04 * fatigue_level, 0.28, 0.58)),
        pause_top_s=float(rng.uniform(0.05, 0.28)),
        pause_bottom_s=float(rng.uniform(0.06, 0.34) * (1.0 + 0.35 * fatigue_level)),
        tempo_jitter=float(np.clip(0.08 + 0.09 * fatigue_level, 0.05, 0.28)),
        fatigue_slowdown=float(np.clip(0.18 + 0.35 * fatigue_level, 0.08, 0.72)),
        fatigue_rom_decay=float(np.clip(0.04 + 0.12 * fatigue_level, 0.02, 0.24)),
        load_tremor=float(np.clip(profile["tremor"] + 0.25 * fatigue_level, 0.1, 0.95)),
        strap_wobble=profile["wobble"],
        mount_offset_deg=profile["mount_std"],
        bilateral_asymmetry=profile["asym"],
        stack_clank=float(rng.uniform(0.20, 0.80)) if spec.has_weight_stack else 0.0,
        sensor_noise=profile["noise"],
        lead_rest_s=0.35,
        trail_rest_s=0.35,
        left_crown_left=profile["l_crown_left"],
        right_crown_left=profile["r_crown_left"],
        arm_length_scale=profile["arm_scale"],
        seed=seed,
    )
    active_arms = spec.active_arms
    tl = build_humanized_timeline(cfg, rng, is_non_exercise=False, active_arms=active_arms)
    pose = spec.generator(tl, cfg, rng)
    actual_arms = str(pose.get("active_arms", active_arms))
    zeros = np.zeros(tl["n"], dtype=np.float64)
    clank_l = tl["clank_pulse"] if (spec.has_weight_stack and actual_arms != "right") else zeros.copy()
    clank_r = tl["clank_pulse"] if (spec.has_weight_stack and actual_arms != "left") else zeros.copy()

    # Ensure stationary wrist on unilateral exercises NEVER leaks active rep targets
    if actual_arms == "right":
        active_l, rep_sin_l, rep_cos_l, rep_peaks_l = zeros.copy(), zeros.copy(), zeros.copy(), []
    else:
        active_l, rep_sin_l, rep_cos_l, rep_peaks_l = (
            tl["active"], tl["rep_sin"], tl["rep_cos"], list(tl["rep_peaks"])
        )

    if actual_arms == "left":
        active_r, rep_sin_r, rep_cos_r, rep_peaks_r = zeros.copy(), zeros.copy(), zeros.copy(), []
    else:
        active_r, rep_sin_r, rep_cos_r, rep_peaks_r = (
            tl["active_r"], tl["rep_sin_r"], tl["rep_cos_r"], list(tl["rep_peaks_r"])
        )

    return _PhaseBlock200(
        phase=phase,
        exercise_id=label_exercise_id,
        set_index=set_index,
        joints_200=pose["joints"],
        dorsal_l=pose["dorsal_l"],
        dorsal_r=pose["dorsal_r"],
        effort_l=tl["effort_l"],
        effort_r=tl["effort_r"],
        clank_l=clank_l,
        clank_r=clank_r,
        active_l=active_l,
        active_r=active_r,
        rep_sin_l=rep_sin_l,
        rep_cos_l=rep_cos_l,
        rep_sin_r=rep_sin_r,
        rep_cos_r=rep_cos_r,
        rep_peaks_l=rep_peaks_l,
        rep_peaks_r=rep_peaks_r,
        rep_bounds=list(tl["rep_bounds"]),
        reps=max(len(rep_peaks_l), len(rep_peaks_r)),
    )


def _parallel_transport_dorsal(
    distal_seq: np.ndarray,
    d0: np.ndarray,
    d1: np.ndarray,
    u: np.ndarray,
) -> np.ndarray:
    """
    Parallel-transports orthogonal dorsal vector `d0` along forearm distal trajectory `distal_seq`
    and smoothly twists to match `d1` at the end (guarantees `dorsal ⊥ distal` with zero flip!).
    """
    n = len(distal_seq)
    trans = np.empty((n, 3), dtype=np.float64)
    # Orthogonalize start & end against their respective distal directions
    cur = d0 - np.dot(d0, distal_seq[0]) * distal_seq[0]
    cur = cur / max(1e-8, float(np.linalg.norm(cur)))
    trans[0] = cur
    for i in range(1, n):
        d_prev, d_curr = distal_seq[i - 1], distal_seq[i]
        dot = float(np.clip(np.dot(d_prev, d_curr), -1.0, 1.0))
        if dot < 0.999999:
            ax = np.cross(d_prev, d_curr)
            ax_n = float(np.linalg.norm(ax))
            if ax_n > 1e-7:
                ang = float(np.arccos(dot))
                R_step = rodrigues_batch(ax[None, :] / ax_n, np.array([ang]))[0]
                cur = R_step @ cur
        cur = cur - np.dot(cur, d_curr) * d_curr
        cur = cur / max(1e-8, float(np.linalg.norm(cur)))
        trans[i] = cur

    end_target = d1 - np.dot(d1, distal_seq[-1]) * distal_seq[-1]
    end_target = end_target / max(1e-8, float(np.linalg.norm(end_target)))
    end_cur = trans[-1]
    cos_tw = float(np.clip(np.dot(end_cur, end_target), -1.0, 1.0))
    sin_tw = float(np.dot(np.cross(end_cur, end_target), distal_seq[-1]))
    twist_total = float(np.arctan2(sin_tw, cos_tw))
    R_tw = rodrigues_batch(distal_seq, twist_total * u)
    return normalize_vec(np.einsum("tij,tj->ti", R_tw, trans))


def _make_transition_block_200(prev_blk: _PhaseBlock200, next_blk: _PhaseBlock200, n_trans: int) -> _PhaseBlock200:
    """
    C1-continuous cubic Hermite 3D pose + parallel-transported dorsal bridge between phases.
    Matches endpoint positions & velocities and keeps dorsal strictly orthogonal to forearm distal.
    """
    t_norm = np.linspace(0.0, 1.0, n_trans + 2, dtype=np.float64)[1:-1]
    dur = float(n_trans + 1) / FS_SIM
    dt = 1.0 / FS_SIM

    j0 = prev_blk.joints_200[-1]
    j1 = next_blk.joints_200[0]
    v0 = (prev_blk.joints_200[-1] - prev_blk.joints_200[-2]) / dt if len(prev_blk.joints_200) >= 2 else np.zeros_like(j0)
    v1 = (next_blk.joints_200[1] - next_blk.joints_200[0]) / dt if len(next_blk.joints_200) >= 2 else np.zeros_like(j1)
    v0 = np.clip(v0, -1.5, 1.5)
    v1 = np.clip(v1, -1.5, 1.5)

    t2 = t_norm * t_norm
    t3 = t2 * t_norm
    h00 = (2.0 * t3 - 3.0 * t2 + 1.0)[:, None, None]
    h10 = (t3 - 2.0 * t2 + t_norm)[:, None, None] * dur
    h01 = (-2.0 * t3 + 3.0 * t2)[:, None, None]
    h11 = (t3 - t2)[:, None, None] * dur
    j_tr = h00 * j0[None] + h10 * v0[None] + h01 * j1[None] + h11 * v1[None]

    u_s = min_jerk(t_norm)
    distal_l = normalize_vec(j_tr[:, 7, :] - j_tr[:, 6, :])
    distal_r = normalize_vec(j_tr[:, 11, :] - j_tr[:, 10, :])
    dl_tr = _parallel_transport_dorsal(distal_l, prev_blk.dorsal_l[-1], next_blk.dorsal_l[0], u_s)
    dr_tr = _parallel_transport_dorsal(distal_r, prev_blk.dorsal_r[-1], next_blk.dorsal_r[0], u_s)

    return _PhaseBlock200.inactive(phase="transition", joints_200=j_tr, dorsal_l=dl_tr, dorsal_r=dr_tr)


def simulate_continuous_gym_session(
    exercises: Sequence[str] = DEFAULT_TIMELINE_EXERCISES,
    sets_per_exercise: int = 2,
    reps_range: Tuple[int, int] = (7, 12),
    rest_duration_s: Tuple[float, float] = (5.0, 9.0),
    walk_duration_s: float = 4.5,
    adjust_duration_s: float = 3.5,
    transition_s: float = 1.2,
    include_drop_set: bool = True,
    seed: int = 42,
    reps: Optional[int] = None,
    specs: Optional[Dict[str, ExerciseSpec]] = None,
) -> ContinuousTimelineResult:
    """
    Simulates a continuous multi-set gym workout timeline at 50 Hz.

    Phase sequence per exercise:
      1. `walk` (approach station)
      2. `adjust_machine` (set pin / bench / grab weights)
      3. `working_set` (Set 1)
      4. `rest_phone` (between-set rest / phone scroll / water)
      5. `working_set` or `drop_set` (subsequent sets with progressive fatigue & tempo drift)
      6. `transition` bridges (C1 cubic Hermite 3D pose + parallel-transported dorsal bridges
         of duration `transition_s` between every adjacent phase)
      7. Trailing `rest_phone` cool-down.
    """
    if specs is None:
        specs = load_full_catalog_specs()
    ex_list = [e for e in exercises if e in specs and specs[e].category != "non_exercise"]
    if not ex_list:
        raise ValueError(f"No valid strength exercises found in {exercises!r}")

    rng = np.random.default_rng(seed)
    profile = sample_human_profile(rng, wide_randomization=True)
    n_trans = max(24, int(round(transition_s * FS_SIM)))

    raw_blocks: List[_PhaseBlock200] = []
    set_counter = 0
    blk_seed = seed * 997 + 17

    for ex_idx, ex_id in enumerate(ex_list):
        # 1. Walk to station
        raw_blocks.append(_generate_phase_block_200(
            spec_id="non_exercise_gym_walk",
            phase="walk",
            label_exercise_id="non_exercise",
            set_index=-1,
            reps=0,
            duration_s=float(walk_duration_s * rng.uniform(0.85, 1.20)),
            fatigue_level=0.0,
            profile=profile,
            rng=rng,
            seed=blk_seed,
            specs=specs,
        ))
        blk_seed += 13

        # 2. Adjust machine / pin / grab weight
        raw_blocks.append(_generate_phase_block_200(
            spec_id="non_exercise_bench_pin_adjust",
            phase="adjust_machine",
            label_exercise_id="non_exercise",
            set_index=-1,
            reps=0,
            duration_s=float(adjust_duration_s * rng.uniform(0.85, 1.20)),
            fatigue_level=0.0,
            profile=profile,
            rng=rng,
            seed=blk_seed,
            specs=specs,
        ))
        blk_seed += 13

        # 3. Working sets (with progressive fatigue & optional drop set on final set)
        n_sets = max(1, int(sets_per_exercise))
        for s_i in range(n_sets):
            is_drop = include_drop_set and (s_i == n_sets - 1) and (n_sets >= 2) and (ex_idx == 0)
            phase_name = "drop_set" if is_drop else "working_set"
            fatigue_lvl = min(1.0, 0.25 + 0.35 * s_i + 0.15 * ex_idx + (0.20 if is_drop else 0.0))
            if reps is not None:
                reps_n = max(3, int(reps))
            else:
                lo_r, hi_r = reps_range
                reps_n = int(rng.integers(lo_r, max(lo_r + 1, hi_r + 1)))
            if is_drop:
                reps_n = max(4, reps_n - 2)

            raw_blocks.append(_generate_phase_block_200(
                spec_id=ex_id,
                phase=phase_name,
                label_exercise_id=ex_id,
                set_index=set_counter,
                reps=reps_n,
                duration_s=0.0,
                fatigue_level=fatigue_lvl,
                profile=profile,
                rng=rng,
                seed=blk_seed,
                specs=specs,
            ))
            set_counter += 1
            blk_seed += 13

            # Rest / phone scroll between sets (shorter quick-pin rest before a drop set)
            is_last_set_overall = (ex_idx == len(ex_list) - 1) and (s_i == n_sets - 1)
            next_is_drop = include_drop_set and (s_i + 1 == n_sets - 1) and (n_sets >= 2) and (ex_idx == 0)
            if next_is_drop:
                rest_spec = "non_exercise_bench_pin_adjust"
                rest_phase = "adjust_machine"
                rest_dur = float(rng.uniform(2.5, 4.0))
            else:
                rest_spec = str(REST_BEHAVIOR_IDS[int(rng.integers(0, len(REST_BEHAVIOR_IDS)))])
                rest_phase = "rest_phone"
                lo_t, hi_t = rest_duration_s
                rest_dur = float(rng.uniform(lo_t, max(lo_t + 0.5, hi_t)))
                if is_last_set_overall:
                    rest_dur = min(rest_dur, 5.0)

            raw_blocks.append(_generate_phase_block_200(
                spec_id=rest_spec,
                phase=rest_phase,
                label_exercise_id="non_exercise",
                set_index=-1,
                reps=0,
                duration_s=rest_dur,
                fatigue_level=0.0,
                profile=profile,
                rng=rng,
                seed=blk_seed,
                specs=specs,
            ))
            blk_seed += 13

    # Interleave smooth 3D pose transition bridges between every adjacent block
    stitched_blocks: List[_PhaseBlock200] = []
    for i, blk in enumerate(raw_blocks):
        if i > 0:
            stitched_blocks.append(_make_transition_block_200(raw_blocks[i - 1], blk, n_trans=n_trans))
        stitched_blocks.append(blk)

    # Concatenate full 200 Hz session tensors
    joints_all = np.concatenate([b.joints_200 for b in stitched_blocks], axis=0)
    dl_all = np.concatenate([b.dorsal_l for b in stitched_blocks], axis=0)
    dr_all = np.concatenate([b.dorsal_r for b in stitched_blocks], axis=0)
    eff_l_all = np.concatenate([b.effort_l for b in stitched_blocks], axis=0)
    eff_r_all = np.concatenate([b.effort_r for b in stitched_blocks], axis=0)
    clk_l_all = np.concatenate([b.clank_l for b in stitched_blocks], axis=0)
    clk_r_all = np.concatenate([b.clank_r for b in stitched_blocks], axis=0)
    act_l_all = np.concatenate([b.active_l for b in stitched_blocks], axis=0)
    act_r_all = np.concatenate([b.active_r for b in stitched_blocks], axis=0)
    sin_l_all = np.concatenate([b.rep_sin_l for b in stitched_blocks], axis=0)
    cos_l_all = np.concatenate([b.rep_cos_l for b in stitched_blocks], axis=0)
    sin_r_all = np.concatenate([b.rep_sin_r for b in stitched_blocks], axis=0)
    cos_r_all = np.concatenate([b.rep_cos_r for b in stitched_blocks], axis=0)

    n200_total = len(joints_all)
    idx50 = np.arange(0, n200_total, OVERSAMPLE)
    n50 = len(idx50)
    timestamps = np.arange(n50, dtype=np.float64) / FS_OUT

    # Single persistent Watch configuration for the entire gym session
    session_cfg = HumanizationConfig(
        exercise_id="continuous_gym_session",
        load_tremor=profile["tremor"],
        strap_wobble=profile["wobble"],
        mount_offset_deg=profile["mount_std"],
        sensor_noise=profile["noise"],
        left_crown_left=profile["l_crown_left"],
        right_crown_left=profile["r_crown_left"],
        arm_length_scale=profile["arm_scale"],
        seed=seed,
    )
    watch_rng = np.random.default_rng(seed + 55555)
    left_watch = extract_watch_track(
        side="left",
        elbow_200=joints_all[:, 6, :],
        wrist_200=joints_all[:, 7, :],
        dorsal_200=dl_all,
        effort_200=eff_l_all,
        clank_200=clk_l_all,
        is_crown_left=profile["l_crown_left"],
        cfg=session_cfg,
        rng=watch_rng,
    )
    right_watch = extract_watch_track(
        side="right",
        elbow_200=joints_all[:, 10, :],
        wrist_200=joints_all[:, 11, :],
        dorsal_200=dr_all,
        effort_200=eff_r_all,
        clank_200=clk_r_all,
        is_crown_left=profile["r_crown_left"],
        cfg=session_cfg,
        rng=watch_rng,
    )

    # Build exact per-frame (exercise_id, phase, set_index, rep_index) ground truth & segments
    frame_exercise_id: List[str] = ["non_exercise"] * n50
    frame_phase: List[str] = ["transition"] * n50
    frame_set_index = np.full(n50, -1, dtype=np.int32)
    frame_rep_index = np.full(n50, -1, dtype=np.int32)

    segments: List[TimelineSegment] = []
    all_peaks_l_50: List[int] = []
    all_peaks_r_50: List[int] = []
    cursor_200 = 0

    for b_idx, blk in enumerate(stitched_blocks):
        end_200 = cursor_200 + blk.n200
        s50 = int(cursor_200 // OVERSAMPLE)
        e50 = n50 if b_idx == len(stitched_blocks) - 1 else min(n50, int(end_200 // OVERSAMPLE))
        if e50 <= s50:
            cursor_200 = end_200
            continue

        for f in range(s50, e50):
            frame_exercise_id[f] = blk.exercise_id
            frame_phase[f] = blk.phase
        frame_set_index[s50:e50] = blk.set_index

        seg_peaks_l = [min(n50 - 1, (cursor_200 + p) // OVERSAMPLE) for p in blk.rep_peaks_l]
        seg_peaks_r = [min(n50 - 1, (cursor_200 + p) // OVERSAMPLE) for p in blk.rep_peaks_r]
        all_peaks_l_50.extend(seg_peaks_l)
        all_peaks_r_50.extend(seg_peaks_r)

        for r_idx, (rb0, rb1) in enumerate(blk.rep_bounds):
            rf0 = max(s50, (cursor_200 + rb0) // OVERSAMPLE)
            rf1 = min(e50, (cursor_200 + rb1) // OVERSAMPLE)
            if rf1 > rf0:
                frame_rep_index[rf0:rf1] = r_idx

        segments.append(TimelineSegment(
            phase=blk.phase,
            exercise_id=blk.exercise_id,
            set_index=blk.set_index,
            start_frame=s50,
            end_frame=e50,
            start_s=float(s50 / FS_OUT),
            end_s=float(e50 / FS_OUT),
            reps=blk.reps,
            rep_peaks_idx=seg_peaks_l if seg_peaks_l else seg_peaks_r,
        ))
        cursor_200 = end_200

    targets5_left = build_targets5(
        n50=n50,
        rep_peaks_50=all_peaks_l_50,
        rep_sin_50=sin_l_all[idx50],
        rep_cos_50=cos_l_all[idx50],
        active_50=act_l_all[idx50],
    )
    targets5_right = build_targets5(
        n50=n50,
        rep_peaks_50=all_peaks_r_50,
        rep_sin_50=sin_r_all[idx50],
        rep_cos_50=cos_r_all[idx50],
        active_50=act_r_all[idx50],
    )
    active_mask = np.maximum(act_l_all[idx50], act_r_all[idx50]).astype(np.float32)

    return ContinuousTimelineResult(
        fs=FS_OUT,
        timestamps=timestamps,
        left_watch=left_watch,
        right_watch=right_watch,
        frame_exercise_id=frame_exercise_id,
        frame_phase=frame_phase,
        frame_set_index=frame_set_index,
        frame_rep_index=frame_rep_index,
        active_mask=active_mask,
        targets5_left=targets5_left,
        targets5_right=targets5_right,
        segments=segments,
        metadata={
            "exercises": list(ex_list),
            "sets_per_exercise": int(sets_per_exercise),
            "total_sets": int(set_counter),
            "total_reps": int(sum(s.reps for s in segments)),
            "include_drop_set": bool(include_drop_set),
            "seed": int(seed),
            "left_crown_left": bool(profile["l_crown_left"]),
            "right_crown_left": bool(profile["r_crown_left"]),
        },
    )
