"""
OpenMotra Stage-B V2 Clean-Room Neural Architectures (Thermos-Hardened for Apple Watch ANE):

1. OpenExerciseClassifier (~570 KB FP16):
   - Input:  (B, 12, 160) -> 50 Hz x 3.2 s canonical left-wrist Apple CMDeviceMotion stream:
             [userAccel(3), gyro(3), gravity(3), |a|, |g|, a_vert]
   - Stem:   Parallel multi-scale Conv1d (k=3 || k=7 || k=15) -> 64 ch
   - Body:   6-block Residual Depthwise-Separable TCN + Squeeze-and-Excitation (64 -> 128 -> 192)
   - Pool:   Temporal Statistics Pooling (Mean + Std + Max = 576-D)
   - Embed:  Linear -> BN -> SiLU -> Linear -> LayerNorm -> L2Normalize(eps=1e-4) -> 64-D unit vector
   - Head:   Sub-Center CosFace (K=2 sub-centers/class, 18 real classes incl. `non_exercise`)
   - Export: Dual outputs `logits` (1, 18) temperature-calibrated + `embedding` (1, 64)

2. OpenRepCounter (~272 KB FP16):
   - Input:  (B, 8, 256) -> 50 Hz x 5.12 s [userAccel(3), gyro(3), |a|, |g|]
   - Body:   1D Multi-Scale U-Net (L: 256 -> 128 -> 64 -> 128 -> 256, max dilation=8, NearestUpsample)
   - Output: (B, 5, 256) -> [sin(phase), cos(phase), peak_prob, rep_density, active_prob]
             where sum(rep_density) over a set equals the exact fractional repetition count.
"""

from __future__ import annotations

import torch
import torch.nn as nn
import torch.nn.functional as F


class SqueezeExcite1d(nn.Module):
    def __init__(self, channels: int, reduction: int = 4):
        super().__init__()
        mid = max(8, channels // reduction)
        self.fc1 = nn.Conv1d(channels, mid, kernel_size=1)
        self.fc2 = nn.Conv1d(mid, channels, kernel_size=1)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        w = x.mean(dim=-1, keepdim=True)
        w = torch.sigmoid(self.fc2(F.silu(self.fc1(w))))
        return x * w


class DepthwiseSeparableConv1d(nn.Module):
    def __init__(
        self,
        in_ch: int,
        out_ch: int,
        kernel_size: int = 5,
        dilation: int = 1,
        dropout: float = 0.10,
        use_se: bool = True,
        norm_type: str = "bn",
    ):
        super().__init__()
        padding = (kernel_size - 1) * dilation // 2
        self.depthwise = nn.Conv1d(
            in_ch, in_ch, kernel_size=kernel_size, padding=padding, dilation=dilation, groups=in_ch, bias=False
        )
        self.pointwise = nn.Conv1d(in_ch, out_ch, kernel_size=1, bias=False)
        self.norm = nn.GroupNorm(8, out_ch) if norm_type == "gn" else nn.BatchNorm1d(out_ch)
        self.act = nn.SiLU()
        self.se = SqueezeExcite1d(out_ch) if use_se else nn.Identity()
        self.drop = nn.Dropout(dropout)
        self.residual = nn.Conv1d(in_ch, out_ch, kernel_size=1, bias=False) if in_ch != out_ch else nn.Identity()

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = self.drop(self.se(self.act(self.norm(self.pointwise(self.depthwise(x))))))
        return out + self.residual(x)


class MultiScaleStem1d(nn.Module):
    """Parallel k=3 (60 ms impact), k=7 (140 ms stroke), k=15 (300 ms posture sweep) stem."""

    def __init__(self, in_ch: int = 12):
        super().__init__()
        self.b3 = nn.Conv1d(in_ch, 16, kernel_size=3, padding=1, bias=False)
        self.b7 = nn.Conv1d(in_ch, 32, kernel_size=7, padding=3, bias=False)
        self.b15 = nn.Conv1d(in_ch, 16, kernel_size=15, padding=7, bias=False)
        self.norm = nn.BatchNorm1d(64)
        self.act = nn.SiLU()

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        cat = torch.cat([self.b3(x), self.b7(x), self.b15(x)], dim=1)
        return self.act(self.norm(cat))


class OpenExerciseClassifier(nn.Module):
    """
    V2 Multi-Scale SE-ResTCN + Temporal Stats Pooling + Sub-Center CosFace (K=2).
    Input:  (B, 12, 160)
    Output: raw cosine similarities (B, num_classes) and L2-normalized 64-D embedding (B, 64)
    """

    def __init__(
        self,
        num_classes: int = 18,
        in_channels: int = 12,
        embedding_dim: int = 64,
        sub_centers: int = 2,
        cos_scale: float = 16.0,
    ):
        super().__init__()
        self.num_classes = num_classes
        self.in_channels = in_channels
        self.embedding_dim = embedding_dim
        self.sub_centers = sub_centers
        self.cos_scale = cos_scale

        self.stem = MultiScaleStem1d(in_channels)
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
        # Mean + Std + Max pooling = 192 * 3 = 576
        self.embed_proj = nn.Sequential(
            nn.Linear(192 * 3, 192, bias=False),
            nn.BatchNorm1d(192),
            nn.SiLU(),
            nn.Dropout(0.20),
            nn.Linear(192, embedding_dim, bias=False),
            nn.LayerNorm(embedding_dim),
        )
        # Sub-Center CosFace weight matrix (no bias -> pure angular clustering on S^63)
        self.weight = nn.Parameter(torch.empty(num_classes * sub_centers, embedding_dim))
        nn.init.xavier_uniform_(self.weight)

    def encode(self, imu_window: torch.Tensor) -> torch.Tensor:
        x = self.stem(imu_window)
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

    def forward_train(self, imu_window: torch.Tensor, targets: torch.Tensor, margin: float = 0.15) -> tuple[torch.Tensor, torch.Tensor]:
        emb = self.encode(imu_window)
        cos_c = self.cosine_scores(emb)
        one_hot = F.one_hot(targets, num_classes=self.num_classes).to(cos_c.dtype)
        logits = self.cos_scale * (cos_c - margin * one_hot)
        return logits, emb

    def forward_with_embedding(self, imu_window: torch.Tensor, temperature: float = 1.0) -> tuple[torch.Tensor, torch.Tensor]:
        emb = self.encode(imu_window)
        cos_c = self.cosine_scores(emb)
        logits = (self.cos_scale / max(0.05, temperature)) * cos_c
        return logits, emb

    def forward(self, imu_window: torch.Tensor) -> torch.Tensor:
        logits, _ = self.forward_with_embedding(imu_window)
        return logits


class OpenRepCounter(nn.Module):
    """
    V2 1D Multi-Scale U-Net Rep Counter (~272 KB FP16, max dilation=8, GroupNorm, ANE-friendly).
    Uses GroupNorm(8, C) throughout to eliminate BatchNorm train/eval distribution shift and
    EMA running-stat desync between active lifting sets and rest windows.
    Input:  (B, 8, 256) -> 50 Hz x 5.12 s [userAccel(3), gyro(3), |a|, |g|]
    Training output (raw):    (B, 5, 256) = [sin_tanh, cos_tanh, peak_logit, density_raw, active_logit]
    Inference output (final): (B, 5, 256) = [sin_phase, cos_phase, peak_prob, rep_density, active_prob]
    """

    def __init__(self, in_channels: int = 8):
        super().__init__()
        self.in_channels = in_channels
        # Level 0: L = 256, C = 32
        self.enc0 = nn.Sequential(
            nn.Conv1d(in_channels, 32, kernel_size=7, padding=3, bias=False),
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
        # Level 2 Bottleneck: L = 64, C = 96 (max d=8 -> >5.5s receptive field cleanly!)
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
            self.head.bias[2] = -3.0  # sparse peak prior (~0.047)
            self.head.bias[3] = -4.0  # low initial density prior (~0.018/frame)

    def forward_raw(self, imu_window: torch.Tensor) -> torch.Tensor:
        e0 = self.enc0(imu_window)            # (B, 32, 256)
        e1 = self.down1(e0)                   # (B, 64, 128)
        b = self.down2(e1)                    # (B, 96, 64)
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
