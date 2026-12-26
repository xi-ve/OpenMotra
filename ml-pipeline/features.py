"""
Shared IMU Feature Engineering, Split Constants, and Rep-Counter Stitching Utilities.

Pure NumPy module (zero PyTorch/CoreML import cost) shared across:
  - `train_real_models.py` (V2 training)
  - `train_v3_hybrid.py` (V3.1 hybrid training)
  - `biomech_sim/kinematics.py` (train-only MM-Fit noise residuals)
  - `biomech_sim/evaluator.py` (live neural studio evaluation)
  - `export/export_coreml_v2.py` (CoreML FP16 parity verification)

Matches Swift `CoreMLKineticModelBridge.swift` & `WearableTypes.swift` 100%.
"""

from __future__ import annotations

from typing import List, Tuple

import numpy as np

# Official Strömbäck et al. (IMWUT 2020) MM-Fit subject-disjoint partition (zero subject leakage!)
MMFIT_TRAIN_WORKOUTS = frozenset({
    "mmfit_w01", "mmfit_w02", "mmfit_w03", "mmfit_w04", "mmfit_w06",
    "mmfit_w07", "mmfit_w08", "mmfit_w09", "mmfit_w10", "mmfit_w11",
    "mmfit_w16", "mmfit_w17", "mmfit_w18",
})
MMFIT_VAL_WORKOUTS = frozenset({"mmfit_w14", "mmfit_w15", "mmfit_w19"})
MMFIT_TEST_WORKOUTS = frozenset({"mmfit_w00", "mmfit_w05", "mmfit_w12", "mmfit_w13", "mmfit_w20"})

CLS_WINDOW = 160  # 3.20 s at 50 Hz
REP_WINDOW = 256  # 5.12 s at 50 Hz


def make_hann_interior_weights(window_len: int = REP_WINDOW) -> np.ndarray:
    """Interior-weighted blend curve (0.05 at edges -> 1.0 in interior) eliminating boundary artifacts."""
    w = np.hanning(window_len).astype(np.float32)
    return np.clip(w, 0.05, 1.0)


HANN_W = make_hann_interior_weights(REP_WINDOW)


def stream9_to_cls12(st9: np.ndarray) -> np.ndarray:
    """Builds 12-ch classifier tensor: [userAccel(3), gyro(3), gravity(3), |a|, |g|, a_vert]."""
    acc = st9[0:3]
    gyr = st9[3:6]
    grav = st9[6:9]
    a_mag = np.sqrt(np.sum(acc * acc, axis=0, keepdims=True) + 1e-8)
    g_mag = np.sqrt(np.sum(gyr * gyr, axis=0, keepdims=True) + 1e-8)
    a_vert = -np.sum(acc * grav, axis=0, keepdims=True)  # upward vertical acceleration
    return np.vstack([acc, gyr, grav, a_mag, g_mag, a_vert]).astype(np.float32)


def stream6_to_rep8(st6: np.ndarray) -> np.ndarray:
    """Builds 8-ch rep-counter tensor: [userAccel(3), gyro(3), |a|, |g|]."""
    acc = st6[0:3]
    gyr = st6[3:6]
    a_mag = np.sqrt(np.sum(acc * acc, axis=0, keepdims=True) + 1e-8)
    g_mag = np.sqrt(np.sum(gyr * gyr, axis=0, keepdims=True) + 1e-8)
    return np.vstack([acc, gyr, a_mag, g_mag]).astype(np.float32)


def extract_set_windows_for_cls(stream_9xT: np.ndarray, n_windows: int = 5) -> np.ndarray:
    """Extracts 1..n_windows evenly spaced 3.2s (160-frame) 9-ch windows across [8%..92%] of a set."""
    T = stream_9xT.shape[1]
    if T < CLS_WINDOW:
        pad_l = (CLS_WINDOW - T) // 2
        pad_r = CLS_WINDOW - T - pad_l
        padded = np.pad(stream_9xT, ((0, 0), (pad_l, pad_r)), mode="edge")
        return padded[None, :, :].astype(np.float32)
    margin = min(20, max(0, (T - CLS_WINDOW) // 8))
    max_start = T - CLS_WINDOW - margin
    if max_start <= margin or n_windows <= 1:
        starts = [(T - CLS_WINDOW) // 2]
    else:
        starts = sorted(set(int(round(x)) for x in np.linspace(margin, max_start, n_windows)))
    return np.stack([stream_9xT[:, s:s + CLS_WINDOW] for s in starts]).astype(np.float32)


def strict_peak_count(peak_probs: np.ndarray, min_spacing: int = 24, threshold: float = 0.40) -> int:
    """Strict local-maximum peak picker (matches Swift CoreMLKineticModelBridge.strictPeakCount)."""
    n = len(peak_probs)
    if n < 5:
        return 0
    peaks: List[int] = []
    for i in range(2, n - 2):
        v = float(peak_probs[i])
        if v < threshold:
            continue
        if (
            v >= peak_probs[i - 1]
            and v > peak_probs[i + 1]
            and v >= peak_probs[i - 2]
            and v >= peak_probs[i + 2]
        ):
            if peaks and (i - peaks[-1]) < min_spacing:
                if v > peak_probs[peaks[-1]]:
                    peaks[-1] = i
            else:
                peaks.append(i)
    return len(peaks)


def build_rep_window_slices(stream6: np.ndarray, rep_window: int = REP_WINDOW) -> Tuple[List[int], np.ndarray]:
    """
    Slices a variable-length (6, T) stream into 8-ch OpenRepCounter windows using 50% overlap
    and a right-aligned tail window (matches train_real_models.py & CoreMLKineticModelBridge.swift).
    """
    T = stream6.shape[1]
    if T <= rep_window:
        seg = np.pad(stream6, ((0, 0), (0, rep_window - T)), mode="constant")
        return [0], stream6_to_rep8(seg)[None, :, :]
    stride = rep_window // 2
    starts = list(range(0, T - rep_window + 1, stride))
    if starts[-1] + rep_window < T:
        starts.append(T - rep_window)
    batch = np.stack([stream6_to_rep8(stream6[:, s:s + rep_window]) for s in starts], axis=0)
    return starts, batch


def stitch_rep_predictions(
    starts: List[int],
    preds: np.ndarray,
    T: int,
    rep_window: int = REP_WINDOW,
    hann_w: np.ndarray = HANN_W,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """
    50%-overlap Hann-blended + edge-boosted stitching matching train_real_models.py and Swift.
    Returns (peak_prob[T], rep_density[T], active_prob[T]).
    """
    if T <= rep_window:
        return preds[0, 2, :T].copy(), preds[0, 3, :T].copy(), preds[0, 4, :T].copy()

    edge_boost = min(64, rep_window // 4)
    num_peak = np.zeros(T, dtype=np.float32)
    num_dens = np.zeros(T, dtype=np.float32)
    num_act = np.zeros(T, dtype=np.float32)
    den_w = np.zeros(T, dtype=np.float32)

    for b_idx, s in enumerate(starts):
        w = hann_w[:rep_window].copy()
        if s == 0:
            w[:edge_boost] = np.maximum(w[:edge_boost], 0.5)
        if s + rep_window == T:
            w[-edge_boost:] = np.maximum(w[-edge_boost:], 0.5)
        num_peak[s:s + rep_window] += preds[b_idx, 2] * w
        num_dens[s:s + rep_window] += preds[b_idx, 3] * w
        num_act[s:s + rep_window] += preds[b_idx, 4] * w
        den_w[s:s + rep_window] += w

    inv_w = 1.0 / np.maximum(den_w, 1e-6)
    return num_peak * inv_w, num_dens * inv_w, num_act * inv_w


def count_reps_from_stitched(
    peak_p: np.ndarray,
    density: np.ndarray,
    min_spacing: int = 24,
    threshold: float = 0.40,
) -> Tuple[int, float, int]:
    """Exact Swift/V2 rep-count post-processing: density integral with rest-gating."""
    dens_sum = float(np.sum(density))
    pk_count = strict_peak_count(peak_p, min_spacing=min_spacing, threshold=threshold)
    final_reps = 0 if (dens_sum < 0.65 and pk_count == 0) else int(round(dens_sum))
    return final_reps, dens_sum, pk_count


def is_watch_ghost_rejected(non_ex_prob: float, rep_pred: int, dens_sum: float) -> bool:
    """
    Canonical Apple Watch non-exercise ghost-set rejection gate.
    Returns True when a candidate window is rejected as non-exercise (not a ghost set).
    """
    nep = float(non_ex_prob)
    very_strong = nep >= 0.88
    strong = nep >= 0.72 and (rep_pred == 0 or dens_sum < 1.2)
    zero_rep = rep_pred == 0 and dens_sum < 0.55 and nep >= 0.50
    return bool(very_strong or strong or zero_rep)
