"""
OpenMotra V5.0 Neural Architectures: watchOS 10+ CoreML FP16 Drop-In Compatible (< 1.0 MB):

1. `OpenExerciseClassifierV5` (~725 KB FP16):
   - Exact drop-in CoreML I/O contract (ZERO Swift breaking change!):
       Input:  `imu_window` (B, 12, 160) -> [userAccel(3), gyro(3), gravity(3), |a|, |g|, a_vert]
       Output: `logits` (B, 38) + `embedding` (B, 64) L2-normalized unit vector
   - Inside PyTorch/CoreML forward pass (`TriHarGeometricFrontEnd`):
       (a) Raw 12-ch stream
       (b) 7 mathematically exact SO(3)-invariant geometric channels:
           [||a||, ||w||, dot(a, g), dot(w, g), dot(a, w), ||a x g||, ||w x g||]
           Invariant to arbitrary 3D Watch strap twist/roll!
       (c) 6 noise-floor-stabilized per-window RMS-normalized shape channels:
           a / (rms(a) + 0.04), w / (rms(w) + 0.15)
           Aligns slow heavy 0.08-0.17 g commercial-gym sets with fast 0.50 g home sets
           without amplifying pure silence!
       -> Concatenates `[raw 12, so3_geom 7, rms_norm 6]` = 25 channels into Multi-Scale
          SE-ResNet / Dilated-TCN backbone + Temporal Stats Pooling (Mean+Std+Max) + 64-D
          Sub-Center CosFace (K=3 sub-centers/class for multi-machine biomechanical modes).
   - Training-time Hierarchical Multi-Task Auxiliary Heads on the shared 64-D embedding:
       - `pattern_head`:   12 movement patterns from `exercises.json`
       - `equipment_head`:  5 equipment families (barbell, dumbbell, cable, machine, bodyweight)
       - `region_head`:     4 body regions (upperPush, upperPull, lower, core)
     Dropped automatically during inference / CoreML export (`forward_with_embedding`).

2. `OpenRepCounterV5` (~475 KB FP16):
   - Exact drop-in CoreML I/O contract:
       Input:  `imu_window` (B, 8, 256) -> [userAccel(3), gyro(3), |a|, |g|]
       Output: `rep_signal` (B, 5, 256) -> [sin, cos, peak_prob, rep_density, active_prob]
   - Adds internal noise-floor-stabilized RMS shape channels (`a / (rms_a + 0.04)`,
     `w / (rms_w + 0.15)`, `|a| / (rms_a + 0.04)`, `|w| / (rms_w + 0.15)`) concatenated with
     the raw 8 channels (16-ch -> proven 1D GroupNorm Multi-Scale U-Net), resolving slow
     heavy-gym amplitude attenuation while keeping dead-zero silence strictly at zero.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Dict, List, Sequence, Tuple

import torch
import torch.nn as nn
import torch.nn.functional as F

from models.open_kinetic_net import DepthwiseSeparableConv1d, MultiScaleStem1d

MOVEMENT_PATTERNS_12: Tuple[str, ...] = (
    "carry",
    "core",
    "hinge",
    "horizontalPull",
    "horizontalPush",
    "isolationCurl",
    "isolationExtension",
    "lateralRaise",
    "lunge",
    "squat",
    "verticalPull",
    "verticalPush",
)

EQUIPMENT_FAMILIES_5: Tuple[str, ...] = (
    "barbell",
    "dumbbell",
    "cable",
    "machine",
    "bodyweight",
)

BODY_REGIONS_4: Tuple[str, ...] = (
    "upperPush",
    "upperPull",
    "lower",
    "core",
)

_EQUIPMENT_MAP: Dict[str, str] = {
    "barbell": "barbell",
    "ezBar": "barbell",
    "trapBar": "barbell",
    "dumbbell": "dumbbell",
    "kettlebell": "dumbbell",
    "cable": "cable",
    "resistanceBand": "cable",
    "machine": "machine",
    "smithMachine": "machine",
    "bodyweight": "bodyweight",
    "pullUpBar": "bodyweight",
    "dipBars": "bodyweight",
}

_LOWER_MUSCLES = frozenset({"quads", "glutes", "hamstrings", "calves", "adductors", "abductors"})


def _infer_body_region(pattern: str, primary_muscles: Sequence[str]) -> str:
    muscles = set(primary_muscles)
    if pattern == "core" or "core" in muscles:
        return "core"
    if pattern in ("squat", "lunge", "hinge") or bool(muscles & _LOWER_MUSCLES):
        return "lower"
    if pattern in ("horizontalPush", "verticalPush", "lateralRaise"):
        return "upperPush"
    if pattern == "isolationExtension" and "triceps" in muscles:
        return "upperPush"
    return "upperPull"


def build_hierarchy_lookup_tables(
    classes: Sequence[str],
    catalog_json: Path,
) -> Dict[str, torch.Tensor]:
    """
    Maps each class index in `classes` to `(pattern_idx, equipment_idx, region_idx)` using
    `exercises.json`. `non_exercise` (or unknown classes) receives `-100` (`ignore_index`).
    """
    pat_to_i = {p: i for i, p in enumerate(MOVEMENT_PATTERNS_12)}
    eq_to_i = {e: i for i, e in enumerate(EQUIPMENT_FAMILIES_5)}
    reg_to_i = {r: i for i, r in enumerate(BODY_REGIONS_4)}

    by_id: Dict[str, dict] = {}
    if catalog_json.exists():
        for item in json.loads(catalog_json.read_text(encoding="utf-8")):
            by_id[str(item["id"])] = item

    pat_ids: List[int] = []
    eq_ids: List[int] = []
    reg_ids: List[int] = []
    for cid in classes:
        if cid == "non_exercise" or cid not in by_id:
            pat_ids.append(-100)
            eq_ids.append(-100)
            reg_ids.append(-100)
            continue
        it = by_id[cid]
        pat = str(it.get("movementPattern", "horizontalPush"))
        eq_raw = str(it.get("equipment", "dumbbell"))
        eq = _EQUIPMENT_MAP.get(eq_raw, "dumbbell")
        reg = _infer_body_region(pat, it.get("primaryMuscles", []))
        pat_ids.append(pat_to_i.get(pat, -100))
        eq_ids.append(eq_to_i.get(eq, -100))
        reg_ids.append(reg_to_i.get(reg, -100))

    return {
        "pattern": torch.tensor(pat_ids, dtype=torch.long),
        "equipment": torch.tensor(eq_ids, dtype=torch.long),
        "region": torch.tensor(reg_ids, dtype=torch.long),
    }


def _cross3(u: torch.Tensor, v: torch.Tensor) -> torch.Tensor:
    """Pure elementwise 3D cross product for `(B, 3, T)` tensors (100% CoreML watchOS 10+ FP16 safe)."""
    cx = u[:, 1:2, :] * v[:, 2:3, :] - u[:, 2:3, :] * v[:, 1:2, :]
    cy = u[:, 2:3, :] * v[:, 0:1, :] - u[:, 0:1, :] * v[:, 2:3, :]
    cz = u[:, 0:1, :] * v[:, 1:2, :] - u[:, 1:2, :] * v[:, 0:1, :]
    return torch.cat([cx, cy, cz], dim=1)


class TriHarGeometricFrontEnd(nn.Module):
    """
    TRI-HAR SO(3)-Invariant Geometric + RMS-Stabilized Shape Front-End (12 ch -> 25 ch).
    All epsilons >= 1e-4 for rock-solid CoreML watchOS 10+ FP16 numerical stability.
    """

    def __init__(self, acc_floor: float = 0.04, gyro_floor: float = 0.15, eps: float = 1e-4):
        super().__init__()
        self.acc_floor = float(acc_floor)
        self.gyro_floor = float(gyro_floor)
        self.eps = float(eps)

    def compute_so3_invariants(self, imu_window: torch.Tensor) -> torch.Tensor:
        """Returns 7 exact SO(3)-invariant channels: `[||a||, ||w||, a.g, w.g, a.w, ||a x g||, ||w x g||]`."""
        a = imu_window[:, 0:3, :]
        w = imu_window[:, 3:6, :]
        g = imu_window[:, 6:9, :]

        a_mag = torch.sqrt(torch.sum(a * a, dim=1, keepdim=True) + self.eps)
        w_mag = torch.sqrt(torch.sum(w * w, dim=1, keepdim=True) + self.eps)
        a_dot_g = torch.sum(a * g, dim=1, keepdim=True)
        w_dot_g = torch.sum(w * g, dim=1, keepdim=True)
        a_dot_w = torch.sum(a * w, dim=1, keepdim=True)

        axg = _cross3(a, g)
        wxg = _cross3(w, g)
        axg_mag = torch.sqrt(torch.sum(axg * axg, dim=1, keepdim=True) + self.eps)
        wxg_mag = torch.sqrt(torch.sum(wxg * wxg, dim=1, keepdim=True) + self.eps)

        return torch.cat([a_mag, w_mag, a_dot_g, w_dot_g, a_dot_w, axg_mag, wxg_mag], dim=1)

    def compute_rms_shape(self, imu_window: torch.Tensor) -> torch.Tensor:
        """Returns 6 noise-floor-stabilized shape channels: `[a/(rms_a+0.04), w/(rms_w+0.15)]`."""
        a = imu_window[:, 0:3, :]
        w = imu_window[:, 3:6, :]
        rms_a = torch.sqrt(torch.mean(a * a, dim=(1, 2), keepdim=True) + self.eps)
        rms_w = torch.sqrt(torch.mean(w * w, dim=(1, 2), keepdim=True) + self.eps)
        a_shape = a / (rms_a + self.acc_floor)
        w_shape = w / (rms_w + self.gyro_floor)
        return torch.cat([a_shape, w_shape], dim=1)

    def forward(self, imu_window: torch.Tensor) -> torch.Tensor:
        geom = self.compute_so3_invariants(imu_window)
        shape = self.compute_rms_shape(imu_window)
        return torch.cat([imu_window, geom, shape], dim=1)  # (B, 25, T)


class OpenExerciseClassifierV5(nn.Module):
    """
    V5.0 TRI-HAR SO(3)-Invariant + Shape-Normalized Multi-Scale SE-ResTCN Classifier
    with Sub-Center CosFace (K=3) and training-time Hierarchical Multi-Task Auxiliary Heads.

    Exact CoreML I/O contract:
      - Input:  (B, 12, 160)
      - Output: logits (B, num_classes) + embedding (B, 64)
    """

    def __init__(
        self,
        num_classes: int = 38,
        in_channels: int = 12,
        embedding_dim: int = 64,
        sub_centers: int = 3,
        cos_scale: float = 16.0,
        num_patterns: int = len(MOVEMENT_PATTERNS_12),
        num_equipment: int = len(EQUIPMENT_FAMILIES_5),
        num_regions: int = len(BODY_REGIONS_4),
    ):
        super().__init__()
        self.num_classes = num_classes
        self.in_channels = in_channels
        self.embedding_dim = embedding_dim
        self.sub_centers = sub_centers
        self.cos_scale = cos_scale

        self.frontend = TriHarGeometricFrontEnd(acc_floor=0.04, gyro_floor=0.15, eps=1e-4)
        self.stem = MultiScaleStem1d(in_ch=25)
        self.blocks = nn.Sequential(
            DepthwiseSeparableConv1d(64, 64, kernel_size=5, dilation=1, dropout=0.10, use_se=True),
            DepthwiseSeparableConv1d(64, 64, kernel_size=5, dilation=2, dropout=0.10, use_se=True),
            nn.MaxPool1d(2),  # 160 -> 80
            DepthwiseSeparableConv1d(64, 128, kernel_size=5, dilation=1, dropout=0.12, use_se=True),
            DepthwiseSeparableConv1d(128, 128, kernel_size=5, dilation=2, dropout=0.12, use_se=True),
            nn.MaxPool1d(2),  # 80 -> 40
            DepthwiseSeparableConv1d(128, 128, kernel_size=3, dilation=2, dropout=0.14, use_se=True),
            DepthwiseSeparableConv1d(128, 192, kernel_size=3, dilation=2, dropout=0.15, use_se=True),
        )
        self.embed_proj = nn.Sequential(
            nn.Linear(192 * 3, 192, bias=False),
            nn.BatchNorm1d(192),
            nn.SiLU(),
            nn.Dropout(0.20),
            nn.Linear(192, embedding_dim, bias=False),
            nn.LayerNorm(embedding_dim),
        )
        self.weight = nn.Parameter(torch.empty(num_classes * sub_centers, embedding_dim))
        nn.init.xavier_uniform_(self.weight)

        # Lightweight training-time hierarchical auxiliary heads on the shared 64-D embedding
        self.pattern_head = nn.Linear(embedding_dim, num_patterns)
        self.equipment_head = nn.Linear(embedding_dim, num_equipment)
        self.region_head = nn.Linear(embedding_dim, num_regions)

    def encode(self, imu_window: torch.Tensor) -> torch.Tensor:
        x25 = self.frontend(imu_window)
        x = self.stem(x25)
        x = self.blocks(x)
        mean_p = x.mean(dim=-1)
        var_p = ((x - mean_p.unsqueeze(-1)) ** 2).mean(dim=-1)
        std_p = torch.sqrt(torch.clamp(var_p, min=1e-4))
        max_p = x.amax(dim=-1)
        pooled = torch.cat([mean_p, std_p, max_p], dim=1)
        emb = self.embed_proj(pooled)
        return F.normalize(emb, p=2, dim=1, eps=1e-4)

    def cosine_scores(self, emb: torch.Tensor) -> torch.Tensor:
        w_norm = F.normalize(self.weight, p=2, dim=1, eps=1e-4)
        cos_all = F.linear(emb, w_norm).view(emb.shape[0], self.num_classes, self.sub_centers)
        return cos_all.amax(dim=-1)

    def forward_train(
        self,
        imu_window: torch.Tensor,
        targets: torch.Tensor,
        margin: float = 0.15,
    ) -> Tuple[torch.Tensor, torch.Tensor, Dict[str, torch.Tensor]]:
        emb = self.encode(imu_window)
        cos_c = self.cosine_scores(emb)
        one_hot = F.one_hot(targets, num_classes=self.num_classes).to(cos_c.dtype)
        logits = self.cos_scale * (cos_c - margin * one_hot)
        aux = {
            "pattern": self.pattern_head(emb),
            "equipment": self.equipment_head(emb),
            "region": self.region_head(emb),
        }
        return logits, emb, aux

    def forward_with_embedding(
        self,
        imu_window: torch.Tensor,
        temperature: float = 1.0,
    ) -> Tuple[torch.Tensor, torch.Tensor]:
        emb = self.encode(imu_window)
        cos_c = self.cosine_scores(emb)
        logits = (self.cos_scale / max(0.05, temperature)) * cos_c
        return logits, emb

    def forward(self, imu_window: torch.Tensor) -> torch.Tensor:
        logits, _ = self.forward_with_embedding(imu_window)
        return logits


class OpenRepCounterV5(nn.Module):
    """
    V5.0 1D Multi-Scale GroupNorm U-Net Rep Counter with Internal RMS-Stabilized Shape Front-End.
    Exact CoreML I/O contract:
      - Input:  (B, 8, 256) -> [userAccel(3), gyro(3), |a|, |g|]
      - Output: (B, 5, 256) -> [sin_phase, cos_phase, peak_prob, rep_density, active_prob]
    """

    def __init__(self, in_channels: int = 8, acc_floor: float = 0.12, gyro_floor: float = 0.40, eps: float = 1e-4):
        super().__init__()
        self.in_channels = in_channels
        self.acc_floor = float(acc_floor)
        self.gyro_floor = float(gyro_floor)
        self.eps = float(eps)

        # Level 0: L = 256, C = 32 (takes raw 8-ch + RMS-stabilized shape 8-ch = 16-ch)
        self.enc0 = nn.Sequential(
            nn.Conv1d(16, 32, kernel_size=7, padding=3, bias=False),
            nn.GroupNorm(8, 32),
            nn.SiLU(),
            DepthwiseSeparableConv1d(32, 32, kernel_size=5, dilation=1, dropout=0.10, use_se=True, norm_type="gn"),
        )
        # Level 1: L = 128, C = 64
        self.down1 = nn.Sequential(
            nn.Conv1d(32, 64, kernel_size=3, stride=2, padding=1, bias=False),
            nn.GroupNorm(8, 64),
            nn.SiLU(),
            DepthwiseSeparableConv1d(64, 64, kernel_size=5, dilation=1, dropout=0.12, use_se=True, norm_type="gn"),
            DepthwiseSeparableConv1d(64, 64, kernel_size=5, dilation=2, dropout=0.12, use_se=True, norm_type="gn"),
        )
        # Level 2 Bottleneck: L = 64, C = 96
        self.down2 = nn.Sequential(
            nn.Conv1d(64, 96, kernel_size=3, stride=2, padding=1, bias=False),
            nn.GroupNorm(8, 96),
            nn.SiLU(),
            DepthwiseSeparableConv1d(96, 96, kernel_size=5, dilation=1, dropout=0.12, use_se=True, norm_type="gn"),
            DepthwiseSeparableConv1d(96, 96, kernel_size=5, dilation=2, dropout=0.12, use_se=True, norm_type="gn"),
            DepthwiseSeparableConv1d(96, 96, kernel_size=5, dilation=4, dropout=0.14, use_se=True, norm_type="gn"),
            DepthwiseSeparableConv1d(96, 96, kernel_size=5, dilation=8, dropout=0.14, use_se=True, norm_type="gn"),
        )
        # Decoder Level 1: L = 128, C = 64
        self.dec1 = nn.Sequential(
            nn.Conv1d(96 + 64, 64, kernel_size=1, bias=False),
            nn.GroupNorm(8, 64),
            nn.SiLU(),
            DepthwiseSeparableConv1d(64, 64, kernel_size=5, dilation=1, dropout=0.10, use_se=True, norm_type="gn"),
        )
        # Decoder Level 0: L = 256, C = 32
        self.dec0 = nn.Sequential(
            nn.Conv1d(64 + 32, 32, kernel_size=1, bias=False),
            nn.GroupNorm(8, 32),
            nn.SiLU(),
            DepthwiseSeparableConv1d(32, 32, kernel_size=5, dilation=1, dropout=0.06, use_se=True, norm_type="gn"),
        )
        self.head = nn.Conv1d(32, 5, kernel_size=1)
        with torch.no_grad():
            self.head.bias.zero_()
            self.head.bias[2] = -3.0
            self.head.bias[3] = -5.0  # crisp zero-silence prior

    def _augment_input_channels(self, imu_window: torch.Tensor) -> torch.Tensor:
        a = imu_window[:, 0:3, :]
        w = imu_window[:, 3:6, :]
        a_mag = imu_window[:, 6:7, :]
        w_mag = imu_window[:, 7:8, :]
        rms_a = torch.sqrt(torch.mean(a * a, dim=(1, 2), keepdim=True) + self.eps)
        rms_w = torch.sqrt(torch.mean(w * w, dim=(1, 2), keepdim=True) + self.eps)
        inv_a = 1.0 / (rms_a + self.acc_floor)
        inv_w = 1.0 / (rms_w + self.gyro_floor)
        return torch.cat([
            imu_window,
            a * inv_a,
            w * inv_w,
            a_mag * inv_a,
            w_mag * inv_w,
        ], dim=1)  # (B, 16, T)

    def forward_raw(self, imu_window: torch.Tensor) -> torch.Tensor:
        x16 = self._augment_input_channels(imu_window)
        e0 = self.enc0(x16)
        e1 = self.down1(e0)
        b = self.down2(e1)
        u1 = F.interpolate(b, scale_factor=2.0, mode="nearest")
        d1 = self.dec1(torch.cat([u1, e1], dim=1))
        u0 = F.interpolate(d1, scale_factor=2.0, mode="nearest")
        d0 = self.dec0(torch.cat([u0, e0], dim=1))
        return self.head(d0)

    def forward(self, imu_window: torch.Tensor) -> torch.Tensor:
        raw = self.forward_raw(imu_window)
        sin_cos = torch.tanh(raw[:, 0:2, :])
        peak_prob = torch.sigmoid(raw[:, 2:3, :])
        active_prob = torch.sigmoid(raw[:, 4:5, :])
        rep_density = F.softplus(raw[:, 3:4, :])
        return torch.cat([sin_cos, peak_prob, rep_density, active_prob], dim=1)
