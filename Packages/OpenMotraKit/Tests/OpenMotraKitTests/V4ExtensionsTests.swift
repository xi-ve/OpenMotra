import Foundation
import simd
import Testing
@testable import WearableBridge
@testable import OpenKineticCore
@testable import OpenMotraDomain

@Suite("V4 Extensions: VBT, Priors, Contrastive Learning, Polar PMD, AirPods, HRV Recovery & Importers")
struct V4ExtensionsTests {

 // MARK: - 1. Velocity-Based Training (VBT) & Right-Wrist Parity

    @Test("VBT engine computes velocity, velocity loss %, RIR, tempo, ROM, and right-wrist mirror parity")
    func vbtEngineAnalyzesSteadyVsFatiguingAndRightWrist() throws {
        func makeSyntheticLiftFrames(repCount: Int, decayPerRep: Double, placement: SensorPlacement = .leftWrist) -> [NormalizedIMUFrame] {
            let fs = 50.0
            let dt = 1.0 / fs
            let repSec = 2.0
            let totalSamples = Int(Double(repCount) * repSec * fs)
            let xSign = (placement == .rightWrist) ? -1.0 : 1.0
            var frames: [NormalizedIMUFrame] = []
            frames.reserveCapacity(totalSamples)
            for i in 0..<totalSamples {
                let t = Double(i) * dt
                let repIdx = min(repCount - 1, Int(t / repSec))
                let phase = (t.truncatingRemainder(dividingBy: repSec)) / repSec
                let ampScale = max(0.35, 1.0 - Double(repIdx) * decayPerRep)
                let a = ampScale * 0.45 * sin(2.0 * .pi * phase)
                frames.append(
                    NormalizedIMUFrame(
                        timestamp: t,
                        userAccel: SIMD3(xSign * a * 0.6, 0.01, a * 0.8),
                        gravity: SIMD3(0, 0, -1),
                        rotationRate: SIMD3(0.1, xSign * 0.05, 0.0),
                        placement: placement
                    )
                )
            }
            return frames
        }

        let steady = try #require(VelocityBasedTrainingEngine.analyze(
            frames: makeSyntheticLiftFrames(repCount: 6, decayPerRep: 0.01),
            repCount: 6
        ))
        let fatiguing = try #require(VelocityBasedTrainingEngine.analyze(
            frames: makeSyntheticLiftFrames(repCount: 6, decayPerRep: 0.11),
            repCount: 6
        ))

        #expect(steady.meanConcentricVelocityMPS > 0.05)
        #expect(steady.peakConcentricVelocityMPS >= steady.meanConcentricVelocityMPS)
        #expect(fatiguing.velocityLossPercent > steady.velocityLossPercent + 15.0)
        #expect(fatiguing.estimatedRIR < steady.estimatedRIR)
        #expect(steady.romConsistencyPercent > 80.0)
        #expect(steady.tempoNotation.split(separator: "-").count == 4)
        #expect(steady.compactBadgeText.contains("m/s"))

 // Right-wrist mirrored canonical axis matches left-wrist VBT exactly
        let leftFrames = makeSyntheticLiftFrames(repCount: 6, decayPerRep: 0.08, placement: .leftWrist)
        let rightFrames = makeSyntheticLiftFrames(repCount: 6, decayPerRep: 0.08, placement: .rightWrist)
            .map { $0.canonicalizedToLeftWrist() }
        let leftAxis = SIMD3<Double>(0.6, 0, 0.8)
        let rightRawAxis = SIMD3<Double>(-0.6, 0, 0.8)
        let rightCanonicalAxis = SIMD3<Double>(-rightRawAxis.x, rightRawAxis.y, rightRawAxis.z)
        let vbtL = try #require(VelocityBasedTrainingEngine.analyze(frames: leftFrames, repCount: 6, dominantAxis: leftAxis))
        let vbtR = try #require(VelocityBasedTrainingEngine.analyze(frames: rightFrames, repCount: 6, dominantAxis: rightCanonicalAxis))
        #expect(abs(vbtL.meanConcentricVelocityMPS - vbtR.meanConcentricVelocityMPS) < 0.02)
        #expect(abs(vbtL.velocityLossPercent - vbtR.velocityLossPercent) < 1.0)

 // Backward-compatible Codable + compact Watch sync stripping
        let setWithVBT = WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 6, velocityMetrics: fatiguing)
        let data = try JSONEncoder().encode(setWithVBT)
        let decoded = try JSONDecoder().decode(WorkoutSetLog.self, from: data)
        #expect(decoded.velocityMetrics == fatiguing)
        #expect(setWithVBT.compactForWatchSync().velocityMetrics?.repVelocitiesMPS.isEmpty == true)

        let legacyJSON = #"{"setIndex":1,"weightKg":60,"reps":8}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(WorkoutSetLog.self, from: legacyJSON)
        #expect(legacyDecoded.velocityMetrics == nil)
    }

 // MARK: - 2. Bayesian Context Prior & Watch Compaction

    @Test("Bayesian context prior resolves gym/history/session ambiguities without overriding strong IMU or user lock")
    func bayesianContextPriorBenchmark() throws {
        let catalog = ExerciseCatalog()

        let pullHistory: [WorkoutSession] = (0..<12).map { idx in
            WorkoutSession(
                title: "Pull \(idx)",
                startedAt: Date().addingTimeInterval(-Double(idx + 1) * 86_400),
                endedAt: Date().addingTimeInterval(-Double(idx + 1) * 86_400 + 2700),
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "dumbbell_row",
                        exerciseName: "Dumbbell Row",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 28, reps: 10),
                            WorkoutSetLog(setIndex: 2, weightKg: 28, reps: 10),
                            WorkoutSetLog(setIndex: 3, weightKg: 28, reps: 10),
                        ]
                    ),
                    WorkoutExerciseLog(
                        exerciseID: "bicep_curl",
                        exerciseName: "Dumbbell Bicep Curl",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 14, reps: 12),
                            WorkoutSetLog(setIndex: 2, weightKg: 14, reps: 12),
                        ]
                    ),
                ]
            )
        }
        let activePull = WorkoutSession(
            title: "Pull Today",
            exercises: [
                WorkoutExerciseLog(exerciseID: "dumbbell_row", exerciseName: "Dumbbell Row", sets: [
                    WorkoutSetLog(setIndex: 1, weightKg: 30, reps: 10)
                ])
            ]
        )

        let prior = ExerciseContextPriorBuilder.build(
            gym: .homeDumbbells,
            history: pullHistory,
            activeWorkout: activePull,
            catalog: catalog,
            priorStrength: 0.45
        )

 // Ambiguous 52/48 IMU tie between cable row (unavailable) and dumbbell row (available + frequent + active)
        let ambiguous = [
            ExercisePrediction(exerciseID: "seated_cable_row", confidence: 0.52, source: .coreML),
            ExercisePrediction(exerciseID: "dumbbell_row", confidence: 0.48, source: .coreML),
        ]
        #expect(prior.apply(to: ambiguous).first?.exerciseID == "dumbbell_row")

 // Strong 94% raw IMU evidence still wins even if equipment wasn't listed
        let overwhelming = [
            ExercisePrediction(exerciseID: "seated_cable_row", confidence: 0.94, source: .coreML),
            ExercisePrediction(exerciseID: "dumbbell_row", confidence: 0.06, source: .coreML),
        ]
        #expect(prior.apply(to: overwhelming).first?.exerciseID == "seated_cable_row")

 // User-locked predictions must NEVER be reordered
        let locked = [
            ExercisePrediction(exerciseID: "lat_pulldown", confidence: 0.99, source: .userLocked),
            ExercisePrediction(exerciseID: "dumbbell_row", confidence: 0.01, source: .coreML),
        ]
        #expect(prior.apply(to: locked).first?.exerciseID == "lat_pulldown")

 // Commercial gym leaves availableExerciseIDs empty so custom/aliased IDs never receive a false penalty
        let commercialPrior = ExerciseContextPriorBuilder.buildCompactForWatch(
            gym: .commercialGym,
            history: pullHistory,
            catalog: catalog
        )
        #expect(commercialPrior.availableExerciseIDs.isEmpty)
        let watchPayload = WatchSyncPreferencesPayload(weightUnit: .kg, preferences: .default, maxHeartRateBPM: 190, contextPrior: commercialPrior)
        let encoded = try JSONEncoder().encode(watchPayload)
        let decoded = try JSONDecoder().decode(WatchSyncPreferencesPayload.self, from: encoded)
        #expect(decoded.contextPrior == commercialPrior)
    }

 // MARK: - 3. Contrastive Negative Feedback (Zero Phantom Prototypes)

    @Test("PersonalKineticProfile separates negative rejections from positive prototypes and never boosts rejected classes")
    func contrastiveCorrectionNeverCreatesPhantomPrototype() {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openmotra_v4_contrast_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let profile = PersonalKineticProfile(storageURL: tmpURL)
        let sig = MotionSignature(values: [Double](repeating: 0.25, count: MotionSignature.dimension))
        var embA = [Float](repeating: 0, count: 64)
        embA[0] = 0.85
        embA[1] = 0.52

 // User corrects an uncalibrated non-canonical machine class ("seated_leg_curl" -> "machine_chest_press")
        profile.recordCorrection(
            predictedWrongID: "seated_leg_curl",
            actualExerciseID: "machine_chest_press",
            signature: sig,
            neuralEmbedding: embA
        )

 // MUST NOT create a phantom calibration entry for "seated_leg_curl"!
        #expect(profile.learnedExerciseCount() == 1)
        #expect(profile.calibrationCount(for: "seated_leg_curl") == 0)
        #expect(profile.calibrationCount(for: "machine_chest_press") == 1)

 // Classifying that exact signature must NOT return "seated_leg_curl" as a .personalProfile match
        let preds = profile.classify(signature: sig, neuralEmbedding: embA)
        #expect(!preds.contains(where: { $0.exerciseID == "seated_leg_curl" && $0.source == .personalProfile }))
        #expect(preds.first?.exerciseID == "machine_chest_press")

 // Contrastive penalty is active and survives reload from disk
        let pen = profile.negativeContrastPenalty(for: "seated_leg_curl", neuralEmbedding: embA)
        #expect(pen > 0.15)
        let reloaded = PersonalKineticProfile(storageURL: tmpURL)
        #expect(reloaded.learnedExerciseCount() == 1)
        #expect(abs(reloaded.negativeContrastPenalty(for: "seated_leg_curl", neuralEmbedding: embA) - pen) < 1e-4)
    }

 // MARK: - 4. AirPods Head-Motion Fusion & Raw Labeled IMU Capture

    @Test("AirPods head-motion fusion triggers quiet-wrist squat detection and captures canonical LabeledIMURecorder CSV")
    func airPodsHeadMotionFusionAndCanonicalCSV() throws {
        func runQuietWristSquat(withHeadMotion: Bool) -> CompletedSetDetection? {
            let engine = KineticEngine(enableCoreML: false)
            engine.captureRawIMUCSV = true

            let fs = 50.0
            let dt = 1.0 / fs
            let totalSec = 17.5 // 0.5s lead-in + 6 reps * 2.1s + 4.4s rest
            let totalSamples = Int(totalSec * fs)
            var completed: CompletedSetDetection?

            for i in 0..<totalSamples {
                let t = Double(i) * dt
                let isActive = t >= 0.5 && t <= 13.1
                let phase = (t - 0.5) / 2.1
 // Quiet wrist resting on barbell/handles: sub-threshold accel alone (~0.05g)
                let wristY = isActive ? 0.04 * sin(2.0 * .pi * phase) : 0.0
                let wristFrame = NormalizedIMUFrame(
                    timestamp: t,
                    userAccel: SIMD3(0.0, wristY, 0.0),
                    gravity: SIMD3(0, -1, 0),
                    rotationRate: SIMD3(0.01, 0.01, 0.01),
                    placement: .leftWrist
                )
                if withHeadMotion {
 // Crisp vertical AirPods head acceleration (~0.42g) during squats
                    let headY = isActive ? 0.42 * sin(2.0 * .pi * phase) : 0.0
                    let headFrame = HeadphoneMotionAdapter.makeNormalizedFrame(
                        timestamp: t,
                        userAccel: SIMD3(0, headY, 0),
                        gravity: SIMD3(0, -1, 0),
                        rotationRate: SIMD3(0.02, 0, 0)
                    )
                    engine.ingestAuxiliaryHeadphoneFrame(headFrame)
                }
                if let det = engine.process(frame: wristFrame).completedSet {
                    completed = det
                }
            }
            return completed
        }

 // Without AirPods head motion, sub-threshold quiet wrist does NOT fire a set
        #expect(runQuietWristSquat(withHeadMotion: false) == nil)

 // With AirPods head motion fused in, the quiet-wrist squat IS detected cleanly
        let det = try #require(runQuietWristSquat(withHeadMotion: true))
        #expect(det.repCount >= 4)
        let csv = try #require(det.rawIMUCSV)
        let lines = csv.split(whereSeparator: \.isNewline)
        #expect(lines.first?.hasPrefix("# exercise_id=") == true)
        #expect(lines.count >= 50)
        #expect(lines[1] == "timestamp,ax,ay,az,gx,gy,gz,grav_x,grav_y,grav_z,hr_bpm,placement")
    }

 // MARK: - 5. Polar H10 / Verity Sense Open BLE PMD & Bluetooth SIG R-R HRV

    @Test("Polar PMD decoder supports 8/16/24-bit uncompressed & delta frames, CoreMotion sign, end timestamps, and R-R RMSSD")
    func polarPMDProtocolCompliance() throws {
        let cmd = PolarPMDDecoder.buildStartAccelerometerCommand(sampleRateHz: 50, resolutionBits: 16, rangeG: 8)
        #expect(cmd.count == 14 && cmd[0] == 0x02 && cmd[1] == 0x02 && cmd[4] == 50 && cmd[8] == 16 && cmd[12] == 8)

 // Real Polar H10 16-bit uncompressed ACC uses frameType = 0x01 (NOT 0x00!)
 // Stationary upright strap reports specific force = (0, +1000 mG, 0); accelerating upward = +1300 mG
        var pkt1 = Data([0x02])
        var endTs1: UInt64 = 1_060_000_000 // last sample at 1.06s
        withUnsafeBytes(of: endTs1.littleEndian) { pkt1.append(contentsOf: $0) }
        pkt1.append(0x01) // 16-bit uncompressed
        for s in [(Int16(0), Int16(1000), Int16(0)), (Int16(0), Int16(1300), Int16(0)), (Int16(0), Int16(1000), Int16(0))] {
            withUnsafeBytes(of: s.0.littleEndian) { pkt1.append(contentsOf: $0) }
            withUnsafeBytes(of: s.1.littleEndian) { pkt1.append(contentsOf: $0) }
            withUnsafeBytes(of: s.2.littleEndian) { pkt1.append(contentsOf: $0) }
        }
        var tracker = PolarPMDGravityTracker()
        let f1 = PolarPMDDecoder.decodeAccelerometerData(pkt1, sampleRateHz: 50.0, placement: .chest, latestHeartRateBPM: 140, gravityTracker: &tracker)
        #expect(f1.count == 3)
 // End-anchored timestamps: [1.02, 1.04, 1.06]
        #expect(abs(f1[0].timestamp - 1.02) < 1e-6)
        #expect(abs(f1[2].timestamp - 1.06) < 1e-6)
 // Apple CoreMotion sign: downward gravity ≈ (0, -1, 0), upward acceleration -> positive verticalAccel!
        #expect(f1[0].gravity.y < -0.95)
        #expect(f1[1].verticalAccel > 0.20)

 // Real Polar H10 16-bit delta-compressed ACC uses frameType = 0x81 (bit7=delta | 0x01=16-bit)
        var pkt2 = Data([0x02])
        endTs1 = 1_120_000_000 // last sample at 1.12s (3 samples -> 1.08, 1.10, 1.12, strictly monotonic!)
        withUnsafeBytes(of: endTs1.littleEndian) { pkt2.append(contentsOf: $0) }
        pkt2.append(0x81)
        for v in [Int16(0), Int16(1000), Int16(0)] {
            withUnsafeBytes(of: v.littleEndian) { pkt2.append(contentsOf: $0) }
        }
        pkt2.append(4) // 4-bit signed deltas
        pkt2.append(2) // 2 delta triplets -> 3 total samples
        pkt2.append(contentsOf: [UInt8(0xD2), UInt8(0xF1), UInt8(0xE4)])
        let f2 = PolarPMDDecoder.decodeAccelerometerData(pkt2, sampleRateHz: 50.0, placement: .chest, gravityTracker: &tracker)
        #expect(f2.count == 3)
        #expect(f2[0].timestamp > f1[2].timestamp)
        #expect(f2.allSatisfy { $0.hasFiniteIMU })

 // Standard Bluetooth SIG 0x2A37 Heart Rate + R-R + ectopic-filtered RMSSD
        var hrData = Data([0x10, 62])
        for rrTicks in [UInt16(960), UInt16(1024)] {
            withUnsafeBytes(of: rrTicks.littleEndian) { hrData.append(contentsOf: $0) }
        }
        let hrPacket = try #require(BluetoothHeartRateDecoder.decodeHeartRateWithRR(hrData))
        #expect(hrPacket.bpm == 62 && hrPacket.rrIntervalsMs.count == 2)
        #expect(abs(hrPacket.rrIntervalsMs[0] - 937.5) < 0.1)
        let rmssd = try #require(BluetoothHeartRateDecoder.computeRMSSD(rrIntervalsMs: [900, 940, 910, 950, 1900, 920]))
        #expect(rmssd > 25.0 && rmssd < 55.0)
    }

 // MARK: - 6. Systemic HRV/RHR/Sleep Recovery & Auto-Deload

    @Test("Systemic recovery skips missing HRV baseline and flags genuine overreaching for deload")
    func systemicRecoveryAndAutoDeload() {
        let now = Date()
        let freshMap = RecoveryEngine.calculate(sessions: [], now: now)

 // Low HRV without a personal baseline MUST NOT trigger a false penalty against a hardcoded 55 ms fallback
        let noBaselineBio = HealthBiometricsSnapshot(hrvSDNNMs: 32, hrvBaseline7DayMs: nil)
        let noBaselineAssess = RecoveryEngine.assessSystemicReadiness(
            sessions: [],
            recoveryMap: freshMap,
            biometrics: noBaselineBio,
            now: now
        )
        #expect(noBaselineAssess.hrvDeltaPercent == nil)
        #expect(noBaselineAssess.systemicModifierPercent == 0)
        #expect(noBaselineAssess.deloadSeverity == .none)

 // High-volume 7-day block + depressed HRV (-28% vs personal baseline), elevated RHR (+7 bpm), poor sleep (4.8h)
        let heavySessions: [WorkoutSession] = (0..<6).map { day in
            let dt = now.addingTimeInterval(-Double(day) * 86_400 - 3600)
            let sets = (1...12).map { idx in
                WorkoutSetLog(setIndex: idx, weightKg: 100, reps: 8, setType: .working, rpe: 9.2, completedAt: dt)
            }
            return WorkoutSession(
                title: "Heavy Day \(day)",
                startedAt: dt.addingTimeInterval(-3600),
                endedAt: dt,
                exercises: [WorkoutExerciseLog(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press", sets: sets)],
                perceivedExertion: 9
            )
        }
        let fatiguedMap = RecoveryEngine.calculate(sessions: heavySessions, now: now)
        let stressedBio = HealthBiometricsSnapshot(
            restingHeartRateBPM: 61,
            hrvSDNNMs: 49,
            restingHeartRateBaseline7DayBPM: 54,
            hrvBaseline7DayMs: 68,
            lastNightSleepHours: 4.8
        )
        let stressedAssess = RecoveryEngine.assessSystemicReadiness(
            sessions: heavySessions,
            recoveryMap: fatiguedMap,
            biometrics: stressedBio,
            now: now
        )
        #expect(stressedAssess.deloadSeverity == .recommended)
        #expect(stressedAssess.deloadGuidance != nil)
        #expect(stressedAssess.hardSetsLast7Days == 72)
        #expect(stressedAssess.combinedReadinessPercent < 60)
    }

 // MARK: - 7. Hevy/Strong CSV Security, European Decimal Commas & ProgramSharePack Protection

    @Test("Hevy UTF-8 BOM, European semicolon Strong CSV with decimal commas, NaN/Inf safety & ProgramSharePack security")
    func hevyStrongAndProgramJSONSecurity() throws {
        let catalog = ExerciseCatalog()

 // UTF-8 BOM Hevy CSV with supersets + malformed NaN/Inf row that MUST NOT crash or poison JSON encoding
        let hevyCSV = "\u{FEFF}" + """
        title,start_time,end_time,description,exercise_title,superset_id,exercise_notes,set_index,set_type,weight_kg,reps,distance_km,duration_seconds,rpe
        "Upper Power","24 Dec 2025, 18:00","24 Dec 2025, 18:52","Felt strong","Bench Press (Barbell)","0","Paused",0,warmup,60,8,,,6
        "Upper Power","24 Dec 2025, 18:00","24 Dec 2025, 18:52","Felt strong","Bench Press (Barbell)","0","Paused",1,normal,100,5,,,8.5
        "Upper Power","24 Dec 2025, 18:00","24 Dec 2025, 18:52","Felt strong","Barbell Row","0","",0,normal,Inf,NaN,,,99
        """
        #expect(ExternalWorkoutCSVImporter.detectFormat(csvText: hevyCSV) == .hevy)
        let hevySummary = MotraCSVImporter.importCSV(hevyCSV, catalog: catalog)
        #expect(hevySummary.sessions.count == 1)
        #expect(hevySummary.sessions[0].title == "Upper Power")
        let ss0 = hevySummary.sessions[0].exercises[0].supersetGroupID
        let ss1 = hevySummary.sessions[0].exercises[1].supersetGroupID
        #expect(ss0 != nil && ss0 == ss1)
 // Shared superset cycling helper
        #expect(hevySummary.sessions[0].exercises.nextSupersetPartnerExerciseID(after: hevySummary.sessions[0].exercises[0].exerciseID) == hevySummary.sessions[0].exercises[1].exerciseID)
 // Must encode to JSON cleanly without throwing on Infinity/NaN
        let encodedSessions = try JSONEncoder().encode(hevySummary.sessions)
        #expect(!encodedSessions.isEmpty)

 // European semicolon Strong CSV with UNQUOTED decimal commas (82,5 and 8,5) & commas inside notes
        let strongCSV = """
        Date;Workout Name;Duration;Exercise Name;Set Order;Weight;Reps;Distance;Seconds;Notes;Workout Notes;RPE
        2025-12-20 09:30:00;Leg Day;1h 5m;Squat (Barbell);W;62,5;5;0;0;;Good depth, steady;
        2025-12-20 09:30:00;Leg Day;1h 5m;Squat (Barbell);1;122,5;5;0;0;Top set, felt fast;Good depth, steady;8,5
        2025-12-20 09:30:00;Leg Day;1h 5m;Squat (Barbell);Rest Timer;0;0;0;120;;Good depth, steady;
        """
        #expect(ExternalWorkoutCSVImporter.detectFormat(csvText: strongCSV) == .strong)
        let strongSummary = MotraCSVImporter.importCSV(strongCSV, catalog: catalog)
        #expect(strongSummary.sessions.count == 1)
        let sets = strongSummary.sessions[0].exercises[0].sets
        #expect(sets.count == 2)
        #expect(abs(sets[0].weightKg - 62.5) < 0.01)
        #expect(abs(sets[1].weightKg - 122.5) < 0.01)
        #expect(sets[1].reps == 5)
        #expect(sets[1].notes == "Top set, felt fast")
        #expect(abs((sets[1].rpe ?? 0) - 8.5) < 0.01)

 // Untrusted ProgramSharePack cannot hijack built-in IDs or OOM-crash on unbounded targetSets
        let maliciousPack = ProgramSharePack(
            programName: "Untrusted",
            templates: [
                WorkoutTemplate(
                    name: "Huge",
                    exercises: [
                        TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Bench", targetSets: 100_000_000, targetRepMin: 5, targetRepMax: 8)
                    ]
                )
            ],
            customExercises: [
                ExerciseDefinition(id: "barbell_bench_press", name: "HIJACKED", primaryMuscles: [.calves], equipment: .bodyweight, movementPattern: .core),
                ExerciseDefinition(id: "viking_press", name: "Viking Press", primaryMuscles: [.frontDelts], equipment: .machine, movementPattern: .verticalPush),
            ]
        )
        let rawPack = try maliciousPack.encodeJSON()
        let builtInIDs = Set(catalog.allExercises.map(\.id))
        let safePack = try ProgramSharePack.decodeJSON(rawPack, protectedBuiltInIDs: builtInIDs)
        #expect(safePack.templates[0].exercises[0].targetSets == ProgramSharePack.maxTargetSets)
        #expect(!safePack.customExercises.contains(where: { $0.id == "barbell_bench_press" }))
        #expect(safePack.customExercises.contains(where: { $0.id == "viking_press" }))
    }
}
