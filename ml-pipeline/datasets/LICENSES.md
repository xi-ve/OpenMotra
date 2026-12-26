# Open Wrist-IMU Datasets for OpenMotra ML Pipeline

All Stage-B models in `OpenMotra` MUST be trained exclusively on openly licensed datasets, synthetic simulations, or opt-in user-contributed `LabeledIMURecorder` traces, and **never** on proprietary extracted weights or closed third-party app binaries.

## Active Stage-B V2 Training Datasets

1. **Microsoft RecoFit (`microsoft/Exercise-Recognition-from-Wearable-Sensors`)**
   - **License:** Community Data License Agreement – Permissive, Version 2.0 (`CDLA-Permissive-2.0`), which permits unrestricted training and redistribution of derived model weights.
   - **Sensors:** 50 Hz 6-axis wrist/arm IMU (master right arm + slave left arm), 94 human subjects, 75 exact labeled activity classes including gym lifts and explicit non-exercise/hard-negative segments.
   - **Source:** Morris et al., CHI 2014 ("RecoFit: Using a Wearable Sensor to Find, Recognize, and Count Repetitive Exercises").

2. **MM-Fit (Strömbäck et al., IMWUT 2020)**
   - **License:** MIT License (`MIT`).
   - **Sensors:** 100 Hz dual-wrist smartwatch accelerometer + gyroscope (`sw_l`, `sw_r`), 21 full gym workouts with official subject-disjoint train/val/test partitions and exact per-set repetition counts.

## Additional Recommended Open Datasets

1. **RecGym (UCI Machine Learning Repository)**
   - **Sensors:** Wrist, pocket, and calf IMU (3-axis accelerometer + gyroscope) at 20 Hz + capacitance.
   - **Coverage:** 11 gym exercises (arm curls, bench press, squats, leg curls, etc.) + null/transition class across 50 multi-session recordings.
   - **Usage:** Resample to 50 Hz via cubic interpolation and align axes into `NormalizedIMUFrame` format.

2. **MM-Fit (ETH Zurich / Open Multi-Modal Fitness Dataset)**
   - **Sensors:** Smartwatch + smartphone IMU synchronized with optical motion capture and per-rep ground-truth timestamps.
   - **Coverage:** Strength training lifts specifically annotated for both exercise classification and repetition counting.

3. **Smartwatch IMU Upper-Limb Movement Dataset (Mendeley Data)**
   - **Sensors:** Dual-wrist Apple Watch inertial recordings (accelerometer, gyroscope, gravity, quaternions).
   - **Coverage:** Canonical upper-limb movements (elbow/shoulder flexion, pronation/supination).

4. **Gym Workout IMU Dataset (Kaggle)**
   - **Sensors:** Wrist-mounted IMU per-set strength training traces.

5. **OpenMotra Community Opt-In Traces (`LabeledIMURecorder`)**
   - Recorded directly from `OpenMotraWatch` or OpenKinetic BLE IMU straps in clean CSV format (`timestamp,ax,ay,az,gx,gy,gz,grav_x,grav_y,grav_z,hr_bpm,placement`), anonymized locally before optional sharing.
