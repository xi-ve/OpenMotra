import Foundation
import simd
import Testing
@testable import WearableBridge
@testable import OpenKineticCore
@testable import OpenMotraDomain

@Suite("OpenMotra V5 Extensions: ZUPT VBT, Quat World-Frame, LVP 1RM, Pocket Fusion, Zero-Shot & TTA")
struct V5ExtensionsTests {

 // MARK: - Helpers

 /// Generates a pure analytical 50 cm sinusoidal vertical lift (`x(t) = (rom/2)*(1 - cos(2*pi*t/T))`)
 /// with optional constant accelerometer bias (g) and optional continuous wrist rotation quaternion.
    private static func makeSinusoidalVerticalLift(
        reps: Int = 5,
        repPeriodSeconds: Double = 2.0,
        romMeters: Double = 0.50,
        sampleRateHz: Double = 50.0,
        biasG: Double = 0.0,
        rotateWrist: Bool = false,
        useWorldToBodyQuatConvention: Bool = false
    ) -> (frames: [NormalizedIMUFrame], turnarounds: [Int]) {
        let gMPS2 = 9.80665
        let totalSamples = Int((Double(reps) * repPeriodSeconds * sampleRateHz).rounded()) + 1
        let omega = 2.0 * Double.pi / repPeriodSeconds
        let ampPos = romMeters * 0.5
        let ampAccMPS2 = ampPos * omega * omega

        var frames: [NormalizedIMUFrame] = []
        frames.reserveCapacity(totalSamples)

        for i in 0..<totalSamples {
            let t = Double(i) / sampleRateHz
 // x(t) = A*(1 - cos(w*t)) => v(t) = A*w*sin(w*t) => a(t) = A*w^2*cos(w*t)
            let aWorldZ_g = (ampAccMPS2 * cos(omega * t)) / gMPS2 + biasG
            let worldAccel = SIMD3<Double>(0, 0, aWorldZ_g)
            let worldGrav = SIMD3<Double>(0, 0, -1.0)

            let bodyAccel: SIMD3<Double>
            let bodyGrav: SIMD3<Double>
            let quat: SIMD4<Double>?

            if rotateWrist {
 // Continuous ±90° wrist supination/pronation around Y + gentle tilt around X
                let yawAngle = (Double.pi * 0.5) * sin(omega * t * 0.7)
                let rollAngle = (Double.pi * 0.35) * cos(omega * t * 0.5)
                let qY = simd_quatd(angle: yawAngle, axis: SIMD3(0, 1, 0))
                let qX = simd_quatd(angle: rollAngle, axis: SIMD3(1, 0, 0))
                let qBodyToWorld = simd_normalize(qY * qX)
                let qWorldToBody = qBodyToWorld.inverse

                bodyAccel = qWorldToBody.act(worldAccel)
                bodyGrav = qWorldToBody.act(worldGrav)
                let storedQ = useWorldToBodyQuatConvention ? qWorldToBody : qBodyToWorld
                quat = SIMD4<Double>(storedQ.vector.x, storedQ.vector.y, storedQ.vector.z, storedQ.vector.w)
            } else {
                bodyAccel = worldAccel
                bodyGrav = worldGrav
                quat = nil
            }

            frames.append(
                NormalizedIMUFrame(
                    timestamp: t,
                    userAccel: bodyAccel,
                    gravity: bodyGrav,
                    rotationRate: SIMD3(0, 0, 0),
                    attitudeQuat: quat,
                    placement: .leftWrist
                )
            )
        }

        let samplesPerRep = Int((repPeriodSeconds * sampleRateHz).rounded())
        let turnarounds = (0...reps).map { min(totalSamples - 1, $0 * samplesPerRep) }
        return (frames, turnarounds)
    }

 // MARK: - 1. Neural-Turnaround ZUPT VBT + ROM (cm)

    @Test("ZUPT VBT cancels accelerometer bias and recovers exact MCV and ROM in cm")
    func zuptCancelsBiasAndRecoversExactMCVAndROM() {
        let (frames, turnarounds) = Self.makeSinusoidalVerticalLift(
            reps: 5,
            repPeriodSeconds: 2.0,
            romMeters: 0.50,
            biasG: 0.25 // Large 0.25 g constant bias that would wreck naive double integration
        )
        let metrics = VelocityBasedTrainingEngine.analyze(
            frames: frames,
            repCount: 5,
            sampleRateHz: 50.0,
            repTurnaroundIndices: turnarounds
        )

        #expect(metrics != nil)
        guard let m = metrics else { return }
        #expect(m.usedZUPT == true)
 // Analytical mean concentric velocity for 0.50 m over 1.0 s concentric phase = 0.50 m/s
        #expect(abs(m.meanConcentricVelocityMPS - 0.50) <= 0.06)
 // Analytical ROM = 50 cm
        #expect(m.meanROMCm != nil)
        if let romCm = m.meanROMCm {
            #expect(abs(romCm - 50.0) <= 4.0)
        }
        #expect(m.romConsistencyPercent >= 95.0)
        #expect(m.formattedROMText != nil)
    }

    @Test("CoreML strictPeakIndices extracts exact turnaround indices matching strictPeakCount")
    func strictPeakIndicesMatchesCount() {
        #if canImport(CoreML)
        var series = Array(repeating: 0.05, count: 200)
        for p in [30, 80, 130, 175] {
            series[p - 1] = 0.65
            series[p] = 0.92
            series[p + 1] = 0.65
        }
        let indices = CoreMLKineticModelBridge.strictPeakIndices(series, minSpacing: 24, threshold: 0.40)
        #expect(indices == [30, 80, 130, 175])
        #expect(CoreMLKineticModelBridge.strictPeakCount(series, minSpacing: 24, threshold: 0.40) == 4)
        #endif
    }

 // MARK: - 2. Quaternion World-Frame Wrist Rotation Invariance

    @Test("Quaternion world-frame VBT stays accurate under continuous ±90 deg wrist rotation in both conventions")
    func quaternionWorldFrameInvariantToWristTwist() {
        for worldToBody in [false, true] {
            let (frames, turnarounds) = Self.makeSinusoidalVerticalLift(
                reps: 5,
                repPeriodSeconds: 2.0,
                romMeters: 0.50,
                biasG: 0.0,
                rotateWrist: true,
                useWorldToBodyQuatConvention: worldToBody
            )
            let metrics = VelocityBasedTrainingEngine.analyze(
                frames: frames,
                repCount: 5,
                sampleRateHz: 50.0,
                repTurnaroundIndices: turnarounds
            )
            #expect(metrics != nil)
            guard let m = metrics else { continue }
            #expect(m.usedZUPT == true)
            #expect(abs(m.meanConcentricVelocityMPS - 0.50) <= 0.07)
            if let romCm = m.meanROMCm {
                #expect(abs(romCm - 50.0) <= 5.0)
            } else {
                Issue.record("Expected non-nil meanROMCm for rotated wrist lift (worldToBody=\(worldToBody))")
            }
        }
    }

 // MARK: - 3. Backwards-Compatible Codable & WatchSync Compaction

    @Test("Legacy V4 SetVelocityMetrics and WorkoutPreferences JSON decode cleanly with V5 defaults")
    func backwardsCompatibleCodableAndWatchCompaction() throws {
        let legacyMetricsJSON = """
        {
          "meanConcentricVelocityMPS": 0.62,
          "peakConcentricVelocityMPS": 0.91,
          "velocityLossPercent": 14.5,
          "estimatedRIR": 3.0,
          "meanEccentricSeconds": 2.0,
          "meanConcentricSeconds": 1.0,
          "tempoNotation": "2-0-1-0",
          "romConsistencyPercent": 92.0,
          "repVelocitiesMPS": [0.68, 0.64, 0.58]
        }
        """
        let decoded = try JSONDecoder().decode(SetVelocityMetrics.self, from: Data(legacyMetricsJSON.utf8))
        #expect(decoded.meanConcentricVelocityMPS == 0.62)
        #expect(decoded.meanROMCm == nil)
        #expect(decoded.usedZUPT == false)

        let v5Set = WorkoutSetLog(
            setIndex: 1,
            weightKg: 80,
            reps: 6,
            velocityMetrics: SetVelocityMetrics(
                meanConcentricVelocityMPS: 0.54,
                peakConcentricVelocityMPS: 0.80,
                velocityLossPercent: 12.0,
                estimatedRIR: 3.0,
                meanEccentricSeconds: 2.0,
                meanConcentricSeconds: 1.0,
                tempoNotation: "2-0-1-0",
                romConsistencyPercent: 96.0,
                repVelocitiesMPS: [0.58, 0.55, 0.51],
                meanROMCm: 48.0,
                usedZUPT: true
            )
        )
        let compacted = v5Set.compactForWatchSync()
        #expect(compacted.velocityMetrics?.repVelocitiesMPS.isEmpty == true)
        #expect(compacted.velocityMetrics?.meanROMCm == 48.0)
        #expect(compacted.velocityMetrics?.usedZUPT == true)

        let legacyPrefsJSON = #"{"smartWeightsEnabled": true, "headphoneMotionEnabled": true}"#
        let prefs = try JSONDecoder().decode(WorkoutPreferences.self, from: Data(legacyPrefsJSON.utf8))
        #expect(prefs.headphoneMotionEnabled == true)
        #expect(prefs.pocketMotionEnabled == false)
    }

 // MARK: - 4. Load-Velocity Profile (LVP) & Daily Auto-1RM Engine

    @Test("LoadVelocityProfileEngine recovers exact 1RM and detects daily bar-speed readiness shifts")
    func loadVelocityProfileRecovers1RMAndReadiness() {
        let now = Date()
        let priorDay = now.addingTimeInterval(-4 * 86_400)

 // Exact linear curve: v = 1.45 - 0.01 * load => at Bench MVT (0.17 m/s), 1RM = 128.0 kg
        let baselinePoints: [LoadVelocityPoint] = [
            LoadVelocityPoint(date: priorDay, loadKg: 60, meanVelocityMPS: 0.85, velocityLossPercent: 8),
            LoadVelocityPoint(date: priorDay, loadKg: 80, meanVelocityMPS: 0.65, velocityLossPercent: 10),
            LoadVelocityPoint(date: priorDay, loadKg: 100, meanVelocityMPS: 0.45, velocityLossPercent: 14),
            LoadVelocityPoint(date: priorDay, loadKg: 110, meanVelocityMPS: 0.35, velocityLossPercent: 18),
        ]

        let bench = ExerciseCatalog.shared.exercise(id: "barbell_bench_press")
            ?? ExerciseDefinition(
                id: "barbell_bench_press",
                name: "Barbell Bench Press",
                primaryMuscles: [.chest],
                equipment: .barbell,
                movementPattern: .horizontalPush
            )
        let mvt = LoadVelocityProfileEngine.minimumVelocityThresholdMPS(for: bench.movementPattern)
        #expect(abs(mvt - 0.17) < 1e-6)

        let lvp = LoadVelocityProfileEngine.fit(
            exerciseID: bench.id,
            points: baselinePoints,
            minimumVelocityThresholdMPS: mvt,
            referenceDate: now
        )
        #expect(lvp != nil)
        guard let profile = lvp else { return }
        #expect(abs(profile.estimated1RMKg - 128.0) <= 1.0)
        #expect(profile.rSquared >= 0.99)
        #expect(abs(profile.targetLoadKg(forVelocityMPS: 0.55) - 90.0) <= 1.0)

 // Add today's snappy warmup set (+10.8% faster at 80 kg -> 0.72 vs expected 0.65 m/s)
        let withFastToday = baselinePoints + [
            LoadVelocityPoint(date: now, loadKg: 80, meanVelocityMPS: 0.72, velocityLossPercent: 6)
        ]
        let readyProfile = LoadVelocityProfileEngine.fit(
            exerciseID: bench.id,
            points: withFastToday,
            minimumVelocityThresholdMPS: mvt,
            referenceDate: now
        )
        #expect(readyProfile?.dailyReadinessPercent != nil)
        if let readiness = readyProfile?.dailyReadinessPercent, let delta = readyProfile?.recentVelocityDeltaPercent {
            #expect(readiness >= 108)
            #expect(delta >= 8.0)
        }

 // Reject noisy / flat / positive-slope / narrow-load data
        let flatLoads = [
            LoadVelocityPoint(date: now, loadKg: 60, meanVelocityMPS: 0.70),
            LoadVelocityPoint(date: now, loadKg: 62, meanVelocityMPS: 0.68),
            LoadVelocityPoint(date: now, loadKg: 62, meanVelocityMPS: 0.66),
        ]
        #expect(LoadVelocityProfileEngine.fit(exerciseID: bench.id, points: flatLoads, minimumVelocityThresholdMPS: mvt) == nil)

        let positiveSlope = [
            LoadVelocityPoint(date: now, loadKg: 60, meanVelocityMPS: 0.40),
            LoadVelocityPoint(date: now, loadKg: 80, meanVelocityMPS: 0.60),
            LoadVelocityPoint(date: now, loadKg: 100, meanVelocityMPS: 0.80),
        ]
        #expect(LoadVelocityProfileEngine.fit(exerciseID: bench.id, points: positiveSlope, minimumVelocityThresholdMPS: mvt) == nil)
    }

 // MARK: - 5. Pocket-iPhone Thigh Motion Fusion

    @Test("Pocket iPhone thigh fusion captures quiet-wrist leg-machine sets that stationary wrists miss")
    func pocketMotionFusionDetectsQuietWristLegMachineSet() {
        func runSimulation(includePocketThigh: Bool) -> CompletedSetDetection? {
            let engine = KineticEngine(enableCoreML: false)
            var completed: CompletedSetDetection?
            let dt = 1.0 / 50.0
            let totalFrames = 650 // 13 seconds: 0.8s rest + 8.0s active (4 reps @ 2s) + 4.2s rest

            for i in 0..<totalFrames {
                let t = Double(i) * dt
                let isActive = t >= 0.8 && t <= 8.8
 // Wrists rest nearly motionless on seated leg-extension / leg-press side handles
                let wristFrame = NormalizedIMUFrame(
                    timestamp: t,
                    userAccel: SIMD3(0.005 * sin(t * 2.0), 0.005 * cos(t * 2.0), 0.002),
                    gravity: SIMD3(0, -1, 0),
                    rotationRate: SIMD3(0.01, 0.01, 0.01),
                    placement: .leftWrist
                )

                if includePocketThigh {
                    let phase = 2.0 * Double.pi * (t - 0.8) / 2.0
                    let thighAccZ = isActive ? 0.48 * sin(phase) : 0.005
                    let thighPitchX = isActive ? 1.45 * cos(phase) : 0.01
                    let pocketFrame = PocketMotionAdapter.makeNormalizedFrame(
                        timestamp: t,
                        userAccel: SIMD3(0.04, 0.02, thighAccZ),
                        gravity: SIMD3(0, 0, -1),
                        rotationRate: SIMD3(thighPitchX, 0.05, 0.02)
                    )
                    engine.ingestAuxiliaryPocketFrame(pocketFrame)
                }

                let out = engine.process(frame: wristFrame)
                if let det = out.completedSet {
                    completed = det
                }
            }
            return completed
        }

        let withoutPocket = runSimulation(includePocketThigh: false)
        let withPocket = runSimulation(includePocketThigh: true)

        #expect(withoutPocket == nil)
        #expect(withPocket != nil)
        if let det = withPocket {
            #expect(det.repCount >= 2)
        }
    }

 // MARK: - 6. Zero-Shot Hierarchical Semantic Matcher & Online TTA

    @Test("Zero-shot matcher ranks biomechanically compatible unseen lifts without overriding confident CoreML")
    func zeroShotMatcherRespectsConfidenceAndModality() {
 // Construct a horizontal guided-machine signature (low verticalRatio, ultra-high linearity & endStopSharpness)
        var vals = Array(repeating: 0.1, count: MotionSignature.dimension)
        vals[0] = 0.2; vals[1] = -0.3; vals[2] = -0.92 // horizontal forearm
        vals[12] = 0.12 // low vertical ratio
        vals[13] = 0.15 // low gyro/accel
        vals[17] = 0.35 // moderate accel RMS
        vals[18] = 0.12 // low gyro RMS
        vals[20] = 0.996 // guided rail linearity
        vals[21] = 0.97  // planar gyro
        vals[22] = 0.42  // crisp weight stack end-stop
        vals[23] = 0.95  // symmetric
        let machineSig = MotionSignature(values: vals)

        let zeroShot = ZeroShotExerciseMatcher.match(
            signature: machineSig,
            modality: .guidedMachine,
            gym: .commercialGym,
            catalog: .shared,
            topK: 5
        )
        #expect(!zeroShot.isEmpty)
        #expect(zeroShot.allSatisfy { $0.source == .zeroShotSemantic })
 // Top zero-shot match for a guided machine signature must be machine or smithMachine equipment
        if let topID = zeroShot.first?.exerciseID, let topDef = ExerciseCatalog.shared.exercise(id: topID) {
            #expect(topDef.equipment == .machine || topDef.equipment == .smithMachine)
        }

 // Confident CoreML prediction must NEVER be demoted or overridden
        let confidentML = [
            ExercisePrediction(exerciseID: "barbell_bench_press", confidence: 0.86, source: .coreML)
        ]
        let augmentedHigh = ZeroShotExerciseMatcher.augmentPredictions(
            confidentML,
            signature: machineSig,
            modality: .guidedMachine,
            gym: .commercialGym,
            catalog: .shared
        )
        #expect(augmentedHigh.first?.exerciseID == "barbell_bench_press")
        #expect(augmentedHigh.first?.source == .coreML)
        #expect(augmentedHigh.count > 1)

 // User-locked prediction must return untouched
        let locked = [ExercisePrediction(exerciseID: "barbell_back_squat", confidence: 1.0, source: .userLocked)]
        let augmentedLocked = ZeroShotExerciseMatcher.augmentPredictions(
            locked,
            signature: machineSig,
            modality: .guidedMachine,
            gym: .commercialGym,
            catalog: .shared
        )
        #expect(augmentedLocked == locked)

 // Low-confidence uncertain prediction gets enriched with matching guided-machine catalog options
        let uncertain = [ExercisePrediction(exerciseID: "dumbbell_bicep_curl", confidence: 0.21, source: .coreML)]
        let augmentedLow = ZeroShotExerciseMatcher.augmentPredictions(
            uncertain,
            signature: machineSig,
            modality: .guidedMachine,
            gym: .commercialGym,
            catalog: .shared
        )
        #expect(augmentedLow.first?.source == .zeroShotSemantic)
    }

    @Test("Online TTA adapts active threshold smoothly for slow heavy sets and clamps safely above rest noise")
    func onlineTTAAdaptsAndClampsSafely() {
        let engine = KineticEngine(enableCoreML: false)
        let defaultThresh = engine.config.activeEnergyThreshold
        #expect(engine.adaptedActiveEnergyThreshold == defaultThresh)

 // High-amplitude athlete stays right at default threshold
        engine.seedObservedWorkingEnergy(0.55)
        #expect(engine.adaptedActiveEnergyThreshold == defaultThresh)

 // Slow heavy commercial-gym lifter (~0.22 working energy) adapts downward safely
        engine.reset()
        engine.seedObservedWorkingEnergy(0.24)
        #expect(engine.adaptedActiveEnergyThreshold < defaultThresh)
        #expect(engine.adaptedActiveEnergyThreshold >= 0.10)

 // Extremely small energy never collapses below safe 0.10 rest floor
        engine.seedObservedWorkingEnergy(0.08)
        engine.seedObservedWorkingEnergy(0.08)
        #expect(engine.adaptedActiveEnergyThreshold >= 0.10)
    }
}
