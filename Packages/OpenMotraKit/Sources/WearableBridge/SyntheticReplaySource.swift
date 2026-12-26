import Foundation
import simd

/// Deterministic synthetic IMU generator for testing, simulator demos, and CI regression suites.
/// Models realistic wrist kinematics across **24 canonical exercises** spanning:
/// - Free weights (barbells, dumbbells, kettlebells: higher 3D stabilization wobble & eccentric asymmetry)
/// - Guided gym machines & Smith machines (rail-constrained trajectory, low off-axis wobble, crisp end-stop impulse)
/// - Cable machines (smooth constant tension, low wobble, symmetric concentric/eccentric)
/// - Bodyweight movements
public enum SyntheticWorkoutGenerator {

    public struct SetSpec: Sendable, Codable, Equatable {
        public let exerciseID: String
        public let repCount: Int
        public let repDurationSeconds: Double
        public let sampleRateHz: Double
        public let leadInRestSeconds: Double
        public let leadOutRestSeconds: Double
        public let placement: SensorPlacement
        public let heartRateBaseBPM: Double

        public init(
            exerciseID: String,
            repCount: Int,
            repDurationSeconds: Double = 2.0,
            sampleRateHz: Double = 50.0,
            leadInRestSeconds: Double = 2.0,
            leadOutRestSeconds: Double = 3.5,
            placement: SensorPlacement = .leftWrist,
            heartRateBaseBPM: Double = 128.0
        ) {
            self.exerciseID = exerciseID
            self.repCount = repCount
            self.repDurationSeconds = repDurationSeconds
            self.sampleRateHz = sampleRateHz
            self.leadInRestSeconds = leadInRestSeconds
            self.leadOutRestSeconds = leadOutRestSeconds
            self.placement = placement
            self.heartRateBaseBPM = heartRateBaseBPM
        }
    }

    public static let canonicalExerciseIDs: [String] = [
 // Free weights (8)
        "barbell_bench_press",
        "dumbbell_bicep_curl",
        "overhead_press",
        "barbell_back_squat",
        "lateral_raise",
        "barbell_row",
        "romanian_deadlift",
        "kettlebell_swing",
 // Guided gym machines & Smith machines (10)
        "machine_chest_press",
        "pec_deck",
        "machine_shoulder_press",
        "chest_supported_row",
        "machine_preacher_curl",
        "machine_tricep_extension",
        "hack_squat",
        "leg_press",
        "smith_bench_press",
        "smith_squat",
 // Cable machines (4)
        "lat_pulldown",
        "seated_cable_row",
        "cable_chest_fly",
        "tricep_pushdown",
 // Bodyweight (2)
        "push_up",
        "pull_up",
    ]

 /// Kinematic profile describing canonical wrist posture, movement axis, and equipment-modality physics.
    private struct KinematicProfile {
        let gravity: SIMD3<Double>
        let accelAxis: SIMD3<Double>
        let accelAmplitudeG: Double
        let gyroAxis: SIMD3<Double>
        let gyroAmplitudeRadS: Double
 /// Off-axis stabilization sway (free weights high, cables mid, guided machines very low).
        let offAxisWobble: Double
 /// Crisp rail/weight-stack turnaround deceleration impulse (guided machines high, free weights low).
        let endStopImpulse: Double
 /// Concentric/eccentric harmonic asymmetry (free weights high, constant-tension cables low).
        let harmonicAsymmetry: Double
    }

    private static func profile(for exerciseID: String) -> KinematicProfile {
        switch exerciseID {
 // --- FREE WEIGHTS (high stabilization wobble, gravity asymmetry, soft reversal) ---
        case "barbell_bench_press", "dumbbell_bench_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.05, -0.15, -0.98)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.12, 0.99)),
                accelAmplitudeG: 0.62,
                gyroAxis: simd_normalize(SIMD3(0.95, 0.25, 0.15)),
                gyroAmplitudeRadS: 0.92,
                offAxisWobble: 0.17, endStopImpulse: 0.05, harmonicAsymmetry: 0.21
            )
        case "dumbbell_bicep_curl", "barbell_bicep_curl", "hammer_curl":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.10, -0.92, -0.38)),
                accelAxis: simd_normalize(SIMD3(0.12, 0.80, 0.58)),
                accelAmplitudeG: 0.52,
                gyroAxis: simd_normalize(SIMD3(0.98, 0.10, 0.12)),
                gyroAmplitudeRadS: 2.35,
                offAxisWobble: 0.16, endStopImpulse: 0.04, harmonicAsymmetry: 0.20
            )
        case "overhead_press", "dumbbell_shoulder_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.05, -0.99, -0.10)),
                accelAxis: simd_normalize(SIMD3(0.06, 0.99, 0.10)),
                accelAmplitudeG: 0.74,
                gyroAxis: simd_normalize(SIMD3(0.65, 0.15, 0.74)),
                gyroAmplitudeRadS: 0.95,
                offAxisWobble: 0.18, endStopImpulse: 0.05, harmonicAsymmetry: 0.22
            )
        case "barbell_back_squat", "goblet_squat", "bodyweight_squat":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(-0.35, -0.90, -0.25)),
                accelAxis: simd_normalize(SIMD3(0.15, 0.96, 0.20)),
                accelAmplitudeG: 0.58,
                gyroAxis: simd_normalize(SIMD3(0.45, 0.30, 0.84)),
                gyroAmplitudeRadS: 0.55,
                offAxisWobble: 0.16, endStopImpulse: 0.06, harmonicAsymmetry: 0.19
            )
        case "lateral_raise":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.75, -0.64, -0.14)),
                accelAxis: simd_normalize(SIMD3(0.70, 0.70, 0.10)),
                accelAmplitudeG: 0.55,
                gyroAxis: simd_normalize(SIMD3(0.15, 0.25, 0.96)),
                gyroAmplitudeRadS: 2.10,
                offAxisWobble: 0.15, endStopImpulse: 0.04, harmonicAsymmetry: 0.19
            )
        case "barbell_row", "dumbbell_row":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.12, -0.78, -0.61)),
                accelAxis: simd_normalize(SIMD3(0.10, 0.72, -0.68)),
                accelAmplitudeG: 0.65,
                gyroAxis: simd_normalize(SIMD3(0.88, 0.35, 0.31)),
                gyroAmplitudeRadS: 1.35,
                offAxisWobble: 0.17, endStopImpulse: 0.06, harmonicAsymmetry: 0.20
            )
        case "romanian_deadlift", "dumbbell_rdl":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.08, -0.84, 0.54)),
                accelAxis: simd_normalize(SIMD3(0.05, 0.88, 0.47)),
                accelAmplitudeG: 0.56,
                gyroAxis: simd_normalize(SIMD3(0.90, 0.20, 0.38)),
                gyroAmplitudeRadS: 0.72,
                offAxisWobble: 0.15, endStopImpulse: 0.05, harmonicAsymmetry: 0.22
            )
        case "kettlebell_swing":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.02, -0.72, 0.69)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.65, 0.75)),
                accelAmplitudeG: 1.05,
                gyroAxis: simd_normalize(SIMD3(0.99, 0.08, 0.10)),
                gyroAmplitudeRadS: 2.95,
                offAxisWobble: 0.14, endStopImpulse: 0.06, harmonicAsymmetry: 0.24
            )

 // --- GUIDED GYM MACHINES & SMITH MACHINES (ultra-low wobble, crisp end-stop impulse, low gyro) ---
        case "machine_chest_press", "incline_machine_chest_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.12, -0.86, 0.50)),
                accelAxis: simd_normalize(SIMD3(0.10, 0.22, 0.97)),
                accelAmplitudeG: 0.60,
                gyroAxis: simd_normalize(SIMD3(0.92, 0.18, 0.15)),
                gyroAmplitudeRadS: 0.38,
                offAxisWobble: 0.018, endStopImpulse: 0.34, harmonicAsymmetry: 0.09
            )
        case "pec_deck":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.62, -0.72, 0.31)),
                accelAxis: simd_normalize(SIMD3(0.86, 0.12, 0.49)),
                accelAmplitudeG: 0.48,
                gyroAxis: simd_normalize(SIMD3(0.12, 0.94, 0.32)),
                gyroAmplitudeRadS: 1.15,
                offAxisWobble: 0.020, endStopImpulse: 0.32, harmonicAsymmetry: 0.08
            )
        case "machine_shoulder_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.18, -0.97, -0.14)),
                accelAxis: simd_normalize(SIMD3(0.12, 0.98, 0.08)),
                accelAmplitudeG: 0.68,
                gyroAxis: simd_normalize(SIMD3(0.28, 0.18, 0.94)),
                gyroAmplitudeRadS: 0.35,
                offAxisWobble: 0.016, endStopImpulse: 0.36, harmonicAsymmetry: 0.09
            )
        case "chest_supported_row":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.20, -0.80, -0.56)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.28, -0.95)),
                accelAmplitudeG: 0.58,
                gyroAxis: simd_normalize(SIMD3(0.94, 0.22, 0.25)),
                gyroAmplitudeRadS: 0.42,
                offAxisWobble: 0.020, endStopImpulse: 0.33, harmonicAsymmetry: 0.09
            )
        case "machine_preacher_curl":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.08, -0.76, -0.64)),
                accelAxis: simd_normalize(SIMD3(0.06, 0.72, -0.69)),
                accelAmplitudeG: 0.46,
                gyroAxis: simd_normalize(SIMD3(0.99, 0.05, 0.05)),
                gyroAmplitudeRadS: 1.78,
                offAxisWobble: 0.017, endStopImpulse: 0.30, harmonicAsymmetry: 0.08
            )
        case "machine_tricep_extension":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.10, -0.90, 0.42)),
                accelAxis: simd_normalize(SIMD3(0.12, -0.95, 0.28)),
                accelAmplitudeG: 0.50,
                gyroAxis: simd_normalize(SIMD3(0.97, 0.12, 0.10)),
                gyroAmplitudeRadS: 1.62,
                offAxisWobble: 0.018, endStopImpulse: 0.32, harmonicAsymmetry: 0.08
            )
        case "hack_squat":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(-0.22, -0.84, 0.49)),
                accelAxis: simd_normalize(SIMD3(0.06, 0.80, 0.59)),
                accelAmplitudeG: 0.54,
                gyroAxis: simd_normalize(SIMD3(0.25, 0.25, 0.93)),
                gyroAmplitudeRadS: 0.24,
                offAxisWobble: 0.015, endStopImpulse: 0.38, harmonicAsymmetry: 0.10
            )
        case "leg_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(-0.18, -0.46, -0.87)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.45, 0.89)),
                accelAmplitudeG: 0.44,
                gyroAxis: simd_normalize(SIMD3(0.75, 0.35, 0.55)),
                gyroAmplitudeRadS: 0.22,
                offAxisWobble: 0.015, endStopImpulse: 0.39, harmonicAsymmetry: 0.10
            )
        case "smith_bench_press":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.04, -0.14, -0.99)),
                accelAxis: simd_normalize(SIMD3(0.02, 0.04, 0.99)),
                accelAmplitudeG: 0.62,
                gyroAxis: simd_normalize(SIMD3(0.97, 0.12, 0.10)),
                gyroAmplitudeRadS: 0.30,
                offAxisWobble: 0.016, endStopImpulse: 0.35, harmonicAsymmetry: 0.10
            )
        case "smith_squat":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(-0.32, -0.92, -0.22)),
                accelAxis: simd_normalize(SIMD3(0.03, 0.99, 0.06)),
                accelAmplitudeG: 0.58,
                gyroAxis: simd_normalize(SIMD3(0.40, 0.22, 0.89)),
                gyroAmplitudeRadS: 0.25,
                offAxisWobble: 0.016, endStopImpulse: 0.36, harmonicAsymmetry: 0.10
            )

 // --- CABLE MACHINES (smooth constant tension, low wobble, very symmetric) ---
        case "lat_pulldown", "close_grip_lat_pulldown":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.26, -0.93, 0.26)),
                accelAxis: simd_normalize(SIMD3(0.22, -0.94, 0.25)),
                accelAmplitudeG: 0.64,
                gyroAxis: simd_normalize(SIMD3(0.72, 0.45, 0.52)),
                gyroAmplitudeRadS: 1.48,
                offAxisWobble: 0.072, endStopImpulse: 0.12, harmonicAsymmetry: 0.04
            )
        case "seated_cable_row":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.16, -0.94, -0.29)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.14, -0.98)),
                accelAmplitudeG: 0.56,
                gyroAxis: simd_normalize(SIMD3(0.84, 0.30, 0.44)),
                gyroAmplitudeRadS: 0.92,
                offAxisWobble: 0.068, endStopImpulse: 0.11, harmonicAsymmetry: 0.04
            )
        case "cable_chest_fly":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.68, -0.68, 0.27)),
                accelAxis: simd_normalize(SIMD3(0.82, -0.18, 0.54)),
                accelAmplitudeG: 0.52,
                gyroAxis: simd_normalize(SIMD3(0.22, 0.88, 0.42)),
                gyroAmplitudeRadS: 1.38,
                offAxisWobble: 0.076, endStopImpulse: 0.10, harmonicAsymmetry: 0.05
            )
        case "tricep_pushdown":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.14, -0.88, -0.45)),
                accelAxis: simd_normalize(SIMD3(0.18, -0.82, -0.54)),
                accelAmplitudeG: 0.48,
                gyroAxis: simd_normalize(SIMD3(0.96, 0.15, 0.22)),
                gyroAmplitudeRadS: 2.20,
                offAxisWobble: 0.066, endStopImpulse: 0.12, harmonicAsymmetry: 0.04
            )

 // --- BODYWEIGHT ---
        case "push_up":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.06, -0.96, 0.26)),
                accelAxis: simd_normalize(SIMD3(0.12, -0.22, 0.97)),
                accelAmplitudeG: 0.50,
                gyroAxis: simd_normalize(SIMD3(0.80, 0.40, 0.44)),
                gyroAmplitudeRadS: 0.60,
                offAxisWobble: 0.10, endStopImpulse: 0.08, harmonicAsymmetry: 0.15
            )
        case "pull_up", "chin_up":
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.12, -0.98, 0.15)),
                accelAxis: simd_normalize(SIMD3(0.08, 0.95, 0.28)),
                accelAmplitudeG: 0.66,
                gyroAxis: simd_normalize(SIMD3(0.88, 0.30, 0.36)),
                gyroAmplitudeRadS: 0.78,
                offAxisWobble: 0.11, endStopImpulse: 0.09, harmonicAsymmetry: 0.16
            )

        default:
            return KinematicProfile(
                gravity: simd_normalize(SIMD3(0.0, -0.95, -0.31)),
                accelAxis: simd_normalize(SIMD3(0.1, 0.92, 0.38)),
                accelAmplitudeG: 0.60,
                gyroAxis: simd_normalize(SIMD3(0.85, 0.35, 0.38)),
                gyroAmplitudeRadS: 1.40,
                offAxisWobble: 0.14, endStopImpulse: 0.06, harmonicAsymmetry: 0.18
            )
        }
    }

    private static func orthogonalUnit(to axis: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let ref = abs(axis.x) < 0.8 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        let u = simd_normalize(simd_cross(axis, ref))
        let v = simd_normalize(simd_cross(axis, u))
        return (u, v)
    }

 /// Generates a deterministic sequence of `NormalizedIMUFrame` samples for a single set.
    public static func generateSet(_ spec: SetSpec, startTimestamp: TimeInterval = 0) -> [NormalizedIMUFrame] {
        let dt = 1.0 / max(10.0, spec.sampleRateHz)
        let activeDuration = Double(spec.repCount) * spec.repDurationSeconds
        let totalDuration = spec.leadInRestSeconds + activeDuration + spec.leadOutRestSeconds
        let sampleCount = Int(totalDuration * spec.sampleRateHz)
        let profile = profile(for: spec.exerciseID)
        let (orthU, orthV) = orthogonalUnit(to: profile.accelAxis)
        let (gOrthU, gOrthV) = orthogonalUnit(to: profile.gyroAxis)

        var frames: [NormalizedIMUFrame] = []
        frames.reserveCapacity(sampleCount)

        for i in 0..<sampleCount {
            let localT = Double(i) * dt
            let timestamp = startTimestamp + localT

            let noiseAccel = SIMD3<Double>(
                0.012 * sin(localT * 17.3 + 0.3),
                0.012 * cos(localT * 23.1 + 1.1),
                0.012 * sin(localT * 29.7 + 2.2)
            )
            let noiseGyro = SIMD3<Double>(
                0.025 * cos(localT * 19.7 + 0.5),
                0.025 * sin(localT * 27.3 + 1.4),
                0.025 * cos(localT * 31.1 + 0.9)
            )

            let activeT = localT - spec.leadInRestSeconds
            let isInSet = activeT >= 0 && activeT <= activeDuration

            let userAccel: SIMD3<Double>
            let rotationRate: SIMD3<Double>
            let hr: Double

            if isInSet {
                let rampIn = min(1.0, activeT / 0.25)
                let rampOut = min(1.0, (activeDuration - activeT) / 0.25)
                let env = max(0.0, min(rampIn, rampOut))

                let phase = (activeT / spec.repDurationSeconds) * 2.0 * .pi
 // Eccentric/concentric harmonic asymmetry
                let accelWave = (sin(phase) + profile.harmonicAsymmetry * sin(2.0 * phase)) * env
 // Guided machine weight-stack / rail end-stop turnaround pulse at phase == pi/2 and 3pi/2
                let endStop = profile.endStopImpulse * (pow(sin(phase), 10.0) * (sin(phase) >= 0 ? 1.0 : -1.0)) * env
                let gyroWave = cos(phase) * env

 // Off-axis stabilization sway (orthogonal to primary movement axis)
                let swayU = profile.offAxisWobble * profile.accelAmplitudeG * sin(localT * 6.7 + 0.8) * env
                let swayV = profile.offAxisWobble * profile.accelAmplitudeG * cos(localT * 8.3 + 1.5) * env
                let gSwayU = profile.offAxisWobble * 1.4 * cos(localT * 7.1 + 0.4) * env
                let gSwayV = profile.offAxisWobble * 1.4 * sin(localT * 9.2 + 2.1) * env

                userAccel = profile.accelAxis * (profile.accelAmplitudeG * (accelWave + endStop))
                    + orthU * swayU
                    + orthV * swayV
                    + noiseAccel

                rotationRate = profile.gyroAxis * (profile.gyroAmplitudeRadS * gyroWave)
                    + gOrthU * gSwayU
                    + gOrthV * gSwayV
                    + noiseGyro

                hr = spec.heartRateBaseBPM + 14.0 * (activeT / max(1.0, activeDuration))
            } else {
                userAccel = noiseAccel
                rotationRate = noiseGyro
                hr = max(72.0, spec.heartRateBaseBPM - 10.0)
            }

            frames.append(
                NormalizedIMUFrame(
                    timestamp: timestamp,
                    userAccel: userAccel,
                    gravity: profile.gravity,
                    rotationRate: rotationRate,
                    attitudeQuat: nil,
                    heartRateBPM: hr,
                    placement: spec.placement
                )
            )
        }

        return frames
    }
}

/// Replay/simulator sensor source that streams pre-recorded or synthetic `NormalizedIMUFrame` arrays in real time.
public actor ReplaySensorSource: WearableSensorSource {
    public let descriptor: WearableDescriptor
    private var framesToReplay: [NormalizedIMUFrame]
    private var playbackSpeed: Double
    private var streamTask: Task<Void, Never>?
    private var continuation: AsyncStream<NormalizedIMUFrame>.Continuation?

    public init(
        name: String = "OpenMotra Simulator Watch",
        frames: [NormalizedIMUFrame] = [],
        playbackSpeed: Double = 1.0
    ) {
        self.descriptor = WearableDescriptor(
            id: "openmotra.replay.simulator",
            name: name,
            manufacturer: "OpenMotra Virtual",
            transport: .syntheticReplay,
            capabilities: [.accelerometer, .gyroscope, .heartRate, .haptics, .standaloneWorkout],
            nominalSampleRateHz: 50.0
        )
        self.framesToReplay = frames
        self.playbackSpeed = max(0.1, playbackSpeed)
    }

    public func load(frames: [NormalizedIMUFrame], playbackSpeed: Double = 1.0) {
        self.framesToReplay = frames
        self.playbackSpeed = max(0.1, playbackSpeed)
    }

    public nonisolated func frameStream() -> AsyncStream<NormalizedIMUFrame> {
        AsyncStream { continuation in
            Task {
                await self.setContinuation(continuation)
            }
        }
    }

    private func setContinuation(_ continuation: AsyncStream<NormalizedIMUFrame>.Continuation) {
        self.continuation = continuation
    }

    public func startStreaming(placement: SensorPlacement) async throws {
        streamTask?.cancel()
        let frames = self.framesToReplay
        let speed = self.playbackSpeed
        let cont = self.continuation

        streamTask = Task {
            var previousTimestamp: TimeInterval?
            for frame in frames {
                if Task.isCancelled { break }
                if let prev = previousTimestamp {
                    let delta = max(0, (frame.timestamp - prev) / speed)
                    if delta > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(delta * 1_000_000_000))
                    }
                }
                previousTimestamp = frame.timestamp
                cont?.yield(frame)
            }
        }
    }

    public func stopStreaming() async {
        streamTask?.cancel()
        streamTask = nil
    }
}
