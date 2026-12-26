# Real Unseen-Subject Wrist-IMU Regression Fixtures

These 50 Hz AHRS-canonicalized Apple Watch `CMDeviceMotion`-frame CSV traces are extracted from the official held-out test partition (`w00`) of **MM-Fit** (Strömbäck et al., *MM-Fit: Multimodal Deep Learning for Automatic Exercise Logging across Sensing Devices*, IMWUT 2020), distributed under the **MIT License**.

None of these subjects appear in OpenMotra's training or validation splits. They are used by `swift test` to verify end-to-end Swift CoreML FP16 V2 exercise classification, 64-D L2 embedding extraction, Hann-stitched density-integral rep counting, right-wrist mirroring, and non-exercise rejection without requiring external dataset downloads.
