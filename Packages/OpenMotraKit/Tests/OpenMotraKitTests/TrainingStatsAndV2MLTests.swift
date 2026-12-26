import Foundation
import Testing
#if canImport(CoreML)
import CoreML
#endif
@testable import WearableBridge
@testable import OpenKineticCore
@testable import OpenMotraDomain

@Suite("Training Stats Engine & V2 ML Runtime Tests")
struct TrainingStatsAndV2MLTests {

    @Test("V2 CoreML helpers: right-wrist canonicalization, Hann weights, plateau-safe peaks, and neural/DSP rep fusion")
    func testV2KineticCoreHelpers() {
        #if canImport(CoreML)
 // 1. Right-wrist sagittal reflection: polar (-x,+y,+z), axial gyro (+x,-y,-z)
        let rw = NormalizedIMUFrame(
            timestamp: 1.0,
            userAccel: SIMD3(0.4, -0.3, 0.2),
            gravity: SIMD3(0.1, -0.95, 0.25),
            rotationRate: SIMD3(1.2, -0.8, 0.5),
            placement: .rightWrist
        )
        let canon = CoreMLKineticModelBridge.canonicalizedLeftWrist(rw)
        #expect(canon.placement == .leftWrist)
        #expect(abs(canon.userAccel.x - (-0.4)) < 1e-6)
        #expect(abs(canon.userAccel.y - (-0.3)) < 1e-6)
        #expect(abs(canon.userAccel.z - 0.2) < 1e-6)
        #expect(abs(canon.gravity.x - (-0.1)) < 1e-6)
        #expect(abs(canon.gravity.y - (-0.95)) < 1e-6)
        #expect(abs(canon.rotationRate.x - 1.2) < 1e-6)
        #expect(abs(canon.rotationRate.y - 0.8) < 1e-6)
        #expect(abs(canon.rotationRate.z - (-0.5)) < 1e-6)

 // Crown-left R_z(pi) = (-x,-y,+z) composes cleanly with right-wrist sagittal reflection
        let rwCrownLeft = NormalizedIMUFrame(
            timestamp: 1.0,
            userAccel: SIMD3(-0.4, 0.3, 0.2),
            gravity: SIMD3(-0.1, 0.95, 0.25),
            rotationRate: SIMD3(-1.2, 0.8, 0.5),
            placement: .rightWrist
        )
        let rwCanon = rwCrownLeft.canonicalizedForWatchCrown(isCrownLeft: true).canonicalizedToLeftWrist()
        #expect(rwCanon == canon)

 // Left wrist stays untouched
        let lw = NormalizedIMUFrame(
            timestamp: 1.0,
            userAccel: SIMD3(0.4, -0.3, 0.2),
            gravity: SIMD3(0.1, -0.95, 0.25),
            rotationRate: SIMD3(1.2, -0.8, 0.5),
            placement: .leftWrist
        )
        #expect(CoreMLKineticModelBridge.canonicalizedLeftWrist(lw) == lw)
        #expect(lw.canonicalizedForWatchCrown(isCrownLeft: false) == lw)

 // 2. Hann interior weights clipped to [0.05, 1.0]
        let hann = CoreMLKineticModelBridge.makeHannInteriorWeights(length: 256)
        #expect(hann.count == 256)
        #expect(abs(hann[0] - 0.05) < 1e-6)
        #expect(abs(hann[255] - 0.05) < 1e-6)
        #expect(hann[128] > 0.99)

 // 3. Strict peak picker resists FP16 flat-top plateau double counts
        var plateau = Array(repeating: 0.05, count: 100)
        plateau[30] = 0.85
        plateau[31] = 0.85
        plateau[32] = 0.85
        plateau[65] = 0.90
        plateau[66] = 0.90
        #expect(CoreMLKineticModelBridge.strictPeakCount(plateau, minSpacing: 20, threshold: 0.40) == 2)

 // 4. V2 neural/DSP fusion trusts neural count even when DSP diverges by > 3 reps (fixes V1 bug)
        let neural10 = NeuralRepCountResult(repCount: 10, densityIntegral: 10.1, peakCount: 10, meanActiveProbability: 0.78)
        #expect(KineticEngine.fuseRepCounts(dspReps: 5, neuralResult: neural10, minRepsForSet: 2) == 10)
        #expect(KineticEngine.fuseRepCounts(dspReps: 9, neuralResult: neural10, minRepsForSet: 2) == 10)
 // Zero neural reps falls back to DSP rather than returning 0
        let neuralZero = NeuralRepCountResult(repCount: 0, densityIntegral: 0.1, peakCount: 0, meanActiveProbability: 0.05)
        #expect(KineticEngine.fuseRepCounts(dspReps: 4, neuralResult: neuralZero, minRepsForSet: 2) == 4)
        #endif
    }

    @Test("TrainingStatsEngine computes accurate totals, streaks, tonnage equivalents, and edge cases")
    func testTrainingStatsEngine() throws {
        let catalog = ExerciseCatalog()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let anchor = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 19, minute: 0)))

 // 1. Empty history edge case
        let empty = TrainingStatsEngine.compute(sessions: [], range: .allTime, catalog: catalog, now: anchor, calendar: cal)
        #expect(empty.totalWorkouts == 0)
        #expect(empty.totalVolumeKg == 0)
        #expect(empty.tonnageComparison == nil)
        #expect(empty.favoriteWeekday == nil)
        #expect(empty.topExercises.isEmpty)

 // 2. Rich multi-week history including strength, cardio, dumbbell per-hand, and unclosed session (endedAt == nil)
        let s1 = WorkoutSession(
            title: "Push A",
            startedAt: anchor,
            endedAt: anchor.addingTimeInterval(3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 100, reps: 10, detectedAutomatically: true),
                        WorkoutSetLog(setIndex: 2, weightKg: 100, reps: 10, detectedAutomatically: true),
                    ]
                ),
                WorkoutExerciseLog(
                    exerciseID: "dumbbell_bicep_curl",
                    exerciseName: "Dumbbell Bicep Curl",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 20, reps: 10, detectedAutomatically: false),
                    ]
                ),
            ],
            averageHeartRateBPM: 140,
            activeCalories: 420,
            perceivedExertion: 8,
            heartRateZones: HeartRateZones(zone1Seconds: 100, zone2Seconds: 400, zone3Seconds: 800, zone4Seconds: 300, zone5Seconds: 60)
        )
        let s2 = WorkoutSession(
            title: "Pull B",
            startedAt: anchor.addingTimeInterval(-7 * 86400),
            endedAt: anchor.addingTimeInterval(-7 * 86400 + 2700),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "lat_pulldown",
                    exerciseName: "Lat Pulldown",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 70, reps: 10, detectedAutomatically: true),
                    ]
                )
            ],
            averageHeartRateBPM: 130,
            activeCalories: 310,
            perceivedExertion: 7
        )
        let s3OldCardio = WorkoutSession(
            title: "Morning Run",
            startedAt: anchor.addingTimeInterval(-60 * 86400 - 11 * 3600),
            endedAt: nil,
            exercises: [],
            activeCalories: 280,
            workoutCategory: .cardio
        )

        let allStats = TrainingStatsEngine.compute(
            sessions: [s1, s2, s3OldCardio],
            range: .allTime,
            dumbbellMode: .perHand,
            catalog: catalog,
            now: anchor,
            calendar: cal
        )
        #expect(allStats.totalWorkouts == 3)
        #expect(allStats.strengthWorkouts == 2)
        #expect(allStats.cardioWorkouts == 1)
        #expect(abs(allStats.totalVolumeKg - 3100.0) < 0.01)
        #expect(allStats.totalSets == 4)
        #expect(allStats.totalReps == 40)
        #expect(allStats.uniqueExercisesCount == 3)
        #expect(abs(allStats.totalDurationSeconds - 6300.0) < 1.0)
        #expect(abs(allStats.totalActiveCalories - 1010.0) < 0.01)
        #expect(allStats.longestWeeklyStreak == 2)
        #expect(allStats.favoriteWeekday?.fullName == "Monday")
        #expect(allStats.peakTimeOfDay == .evening)
        #expect(allStats.heaviestSession?.sessionID == s1.id)
        #expect(allStats.heaviestLift?.exerciseID == "barbell_bench_press")
        #expect(allStats.heaviestLift?.weightKg == 100.0)
        #expect(allStats.longestSession?.sessionID == s1.id)
        #expect(allStats.tonnageComparison?.objectName == "Cars")
        #expect(abs((allStats.autoTrackedSetRatio ?? 0) - 0.75) < 0.01)
        #expect(allStats.averageHeartRateBPM == 135.0)
        #expect(allStats.averageEffortRPE == 7.5)
        #expect(allStats.aggregateHeartRateZones?.zone3Seconds == 800)

 // 3. 30D range filters out the 60-day-old cardio session and preserves exact trend volume sum
        let thirtyStats = TrainingStatsEngine.compute(
            sessions: [s1, s2, s3OldCardio],
            range: .thirtyDays,
            dumbbellMode: .combined,
            catalog: catalog,
            now: anchor,
            calendar: cal
        )
        #expect(thirtyStats.totalWorkouts == 2)
        #expect(thirtyStats.cardioWorkouts == 0)
        #expect(abs(thirtyStats.totalVolumeKg - 2900.0) < 0.01)
        let thirtyTrendSum = thirtyStats.volumeTrend.reduce(0.0) { $0 + $1.volumeKg }
        #expect(abs(thirtyTrendSum - thirtyStats.totalVolumeKg) < 0.01)

 // 4. Unclosed session exposes nil completedDurationSeconds; uncompleted sets do not inflate volume
        #expect(s3OldCardio.completedDurationSeconds == nil)
        let withUncompleted = WorkoutSession(
            title: "Partial",
            startedAt: anchor,
            endedAt: anchor.addingTimeInterval(1800),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 10, isCompleted: true),
                        WorkoutSetLog(setIndex: 2, weightKg: 100, reps: 10, isCompleted: false),
                    ]
                )
            ]
        )
        let partialStats = TrainingStatsEngine.compute(sessions: [withUncompleted], range: .allTime, catalog: catalog, now: anchor, calendar: cal)
        #expect(abs(partialStats.totalVolumeKg - 800.0) < 0.01)
        #expect(abs(partialStats.volumeTrend.reduce(0.0) { $0 + $1.volumeKg } - 800.0) < 0.01)

 // 5. Streak locale invariant: Saturday + Sunday in US locale (firstWeekday = 1) never yields current > longest
        var usCal = Calendar(identifier: .gregorian)
        usCal.timeZone = TimeZone(secondsFromGMT: 0)!
        usCal.firstWeekday = 1 // Sunday
        let sat = try #require(usCal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12)))
        let sun = try #require(usCal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12)))
        let satSunStats = TrainingStatsEngine.compute(
            sessions: [
                WorkoutSession(title: "Sat", startedAt: sat, endedAt: sat.addingTimeInterval(1800)),
                WorkoutSession(title: "Sun", startedAt: sun, endedAt: sun.addingTimeInterval(1800)),
            ],
            range: .allTime,
            catalog: catalog,
            now: sun,
            calendar: usCal
        )
        #expect(satSunStats.currentWeeklyStreak == 1)
        #expect(satSunStats.longestWeeklyStreak == 1)
        #expect(satSunStats.longestWeeklyStreak >= satSunStats.currentWeeklyStreak)

 // 6. >24-month history switches cleanly to quarterly buckets with exact volume conservation
        let old2024 = try #require(cal.date(from: DateComponents(year: 2024, month: 3, day: 15, hour: 10)))
        let multiYear = [
            WorkoutSession(
                title: "2024 Lift",
                startedAt: old2024,
                endedAt: old2024.addingTimeInterval(2400),
                exercises: [WorkoutExerciseLog(exerciseID: "barbell_back_squat", exerciseName: "Squat", sets: [WorkoutSetLog(setIndex: 1, weightKg: 100, reps: 5)])]
            ),
            s1,
        ]
        let multiStats = TrainingStatsEngine.compute(sessions: multiYear, range: .allTime, catalog: catalog, now: anchor, calendar: cal)
        #expect(multiStats.volumeTrendGranularity == .quarterly)
        #expect(abs(multiStats.volumeTrend.reduce(0.0) { $0 + $1.volumeKg } - multiStats.totalVolumeKg) < 0.01)
    }

    @Test("TrainingStatsEngine handles large 18-month 180-workout history with zero NaNs and rich analytics")
    func testTrainingStatsOnLargeMultiMonthHistory() throws {
        let catalog = ExerciseCatalog()
        let anchor = Date(timeIntervalSince1970: 1_798_220_000)
        let exercisePool: [(id: String, name: String, weight: Double, reps: Int)] = [
            ("barbell_bench_press", "Barbell Bench Press", 90, 8),
            ("lat_pulldown", "Lat Pulldown", 75, 10),
            ("machine_chest_press", "Machine Chest Press", 70, 10),
            ("barbell_back_squat", "Barbell Back Squat", 120, 5),
            ("dumbbell_bicep_curl", "Dumbbell Bicep Curl", 16, 12),
            ("cable_tricep_pushdown", "Cable Tricep Pushdown", 35, 12),
        ]
        let sessions: [WorkoutSession] = (0..<180).map { i in
            let start = anchor.addingTimeInterval(-Double(i) * 3.0 * 86400)
            let exA = exercisePool[i % exercisePool.count]
            let exB = exercisePool[(i + 2) % exercisePool.count]
            return WorkoutSession(
                title: "Strength Session \(i + 1)",
                startedAt: start,
                endedAt: start.addingTimeInterval(3600),
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: exA.id,
                        exerciseName: exA.name,
                        sets: (1...4).map { s in
                            WorkoutSetLog(setIndex: s, weightKg: exA.weight, reps: exA.reps, setType: .working, isCompleted: true)
                        }
                    ),
                    WorkoutExerciseLog(
                        exerciseID: exB.id,
                        exerciseName: exB.name,
                        sets: (1...3).map { s in
                            WorkoutSetLog(setIndex: s, weightKg: exB.weight, reps: exB.reps, setType: .working, isCompleted: true)
                        }
                    ),
                ],
                averageHeartRateBPM: 134,
                activeCalories: 460,
                perceivedExertion: 7
            )
        }

        for range in StatsTimeRange.allCases {
            let stats = TrainingStatsEngine.compute(
                sessions: sessions,
                range: range,
                dumbbellMode: .perHand,
                catalog: catalog,
                now: anchor
            )
            #expect(stats.totalVolumeKg.isFinite && stats.totalVolumeKg >= 0)
            #expect(stats.averageWorkoutsPerWeek.isFinite && stats.averageWorkoutsPerWeek >= 0)
            #expect(stats.totalDurationSeconds.isFinite && stats.totalDurationSeconds >= 0)
            #expect(stats.weekdayDistribution.count == 7)
            #expect(stats.longestWeeklyStreak >= stats.currentWeeklyStreak)
            let trendSum = stats.volumeTrend.reduce(0.0) { $0 + $1.volumeKg }
            #expect(abs(trendSum - stats.totalVolumeKg) < 0.01, "Trend sum mismatch for \(range.label): \(trendSum) vs \(stats.totalVolumeKg)")
            #expect(Set(stats.volumeTrend.map(\.id)).count == stats.volumeTrend.count)
        }

        let all = TrainingStatsEngine.compute(
            sessions: sessions,
            range: .allTime,
            dumbbellMode: .perHand,
            catalog: catalog,
            now: anchor
        )
        #expect(all.totalWorkouts == 180)
        #expect(all.volumeTrendGranularity == .monthly)
        #expect(all.volumeTrend.count >= 18)
        #expect(all.totalVolumeKg > 100_000)
        #expect(all.totalSets > 1_000)
        #expect(all.tonnageComparison != nil)
        #expect(all.heaviestSession != nil)
        #expect(all.heaviestLift != nil)
        #expect(all.longestSession != nil)
        #expect(all.favoriteWeekday != nil)
        #expect(all.peakTimeOfDay != nil)
        #expect(all.topExercises.count == 5)
        #expect(!all.muscleDistribution.isEmpty)
        #expect(all.longestWeeklyStreak >= 2)
    }

    @Test("Stage-B V2 CoreML models classify real unseen human wrist-IMU lifts, mirror right-wrist, reject rest, and count reps")
    func testStageBCoreMLV2RealHumanAndRepCounting() throws {
        #if canImport(CoreML)
 // Portable repo root resolution via #filePath (works on any machine/checkout path)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OpenMotraKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // OpenMotraKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // OpenMotra repo root
        let modelsDir = repoRoot.appendingPathComponent("Apps/SharedResources/Models")
        let clsPkg = modelsDir.appendingPathComponent("OpenExerciseClassifier.mlpackage")
        let repPkg = modelsDir.appendingPathComponent("OpenRepCounter.mlpackage")
        guard FileManager.default.fileExists(atPath: clsPkg.path),
              FileManager.default.fileExists(atPath: repPkg.path) else { return }

        let compiledCls = try MLModel.compileModel(at: clsPkg)
        let compiledRep = try MLModel.compileModel(at: repPkg)
        defer {
            try? FileManager.default.removeItem(at: compiledCls)
            try? FileManager.default.removeItem(at: compiledRep)
        }

        let tempBundleDir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenMotraMLV2Test-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: tempBundleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBundleDir) }
        try FileManager.default.copyItem(at: compiledCls, to: tempBundleDir.appendingPathComponent("OpenExerciseClassifier.mlmodelc"))
        try FileManager.default.copyItem(at: compiledRep, to: tempBundleDir.appendingPathComponent("OpenRepCounter.mlmodelc"))

        let bundle = try #require(Bundle(url: tempBundleDir))
        let bridge = CoreMLKineticModelBridge(bundle: bundle)
        #expect(bridge.isExerciseModelLoaded)
        #expect(bridge.isRepModelLoaded)
        #expect(bridge.classifierInputChannels == 12)
        #expect(bridge.classifierWindowFrames == 160)
        #expect(bridge.repCounterInputChannels == 8)
        #expect(bridge.repCounterWindowFrames == 256)
        #expect(bridge.exerciseClassLabels.count == 38)
        #expect(bridge.exerciseClassLabels.contains("machine_tricep_press"))
        #expect(bridge.exerciseClassLabels.contains("cable_v_handle_seated_row"))
        #expect(bridge.exerciseClassLabels.contains("preacher_curl"))
        #expect(bridge.exerciseClassLabels.contains("dumbbell_forearm_curl"))
        #expect(bridge.exerciseClassLabels.contains("leg_press"))
        #expect(bridge.exerciseClassLabels.contains("seated_leg_curl"))
        #expect(bridge.exerciseClassLabels.contains("hip_adductor_machine"))

        let fixturesDir = repoRoot.appendingPathComponent("Tests/Fixtures/real_unseen_imu")
        let realCases: [(file: String, expectedID: String, expectedReps: Int)] = [
            ("dumbbell_bicep_curl.csv", "dumbbell_bicep_curl", 10),
            ("barbell_back_squat.csv", "barbell_back_squat", 10),
            ("overhead_press.csv", "overhead_press", 10),
            ("lateral_raise.csv", "lateral_raise", 10),
            ("barbell_row.csv", "barbell_row", 11),
            ("push_up.csv", "push_up", 11),
            ("overhead_tricep_extension.csv", "overhead_tricep_extension", 10),
        ]

        var repErrors: [Int] = []
        for tc in realCases {
            let frames = try Self.loadIMUFixtureCSV(at: fixturesDir.appendingPathComponent(tc.file))
            #expect(frames.count >= 160)

            let out = bridge.predictExerciseWithEmbedding(windowFrames: frames)
            #expect(
                out.predictions.first?.exerciseID == tc.expectedID,
                "CoreML V2 expected \(tc.expectedID), got \(out.predictions.first?.exerciseID ?? "nil") (\(out.predictions.first?.confidence ?? 0))"
            )
            #expect(out.nonExerciseProbability < 0.25)
            let emb = try #require(out.embedding)
            #expect(emb.count == 64)
            let norm = sqrt(emb.reduce(Float(0)) { $0 + $1 * $1 })
            #expect(abs(norm - 1.0) < 0.02)

            let repRes = try #require(bridge.analyzeNeuralReps(frames: frames))
            let err = abs(repRes.repCount - tc.expectedReps)
            repErrors.append(err)
            #expect(
                err <= 2,
                "CoreML V2 neural rep count mismatch for \(tc.expectedID): expected \(tc.expectedReps), got \(repRes.repCount) (dens=\(repRes.densityIntegral))"
            )

 // Verify right-wrist sagittal mirror AND right-wrist crown-left produce IDENTICAL classification & rep counts
            let mirroredRight = frames.map { f in
                NormalizedIMUFrame(
                    timestamp: f.timestamp,
                    userAccel: SIMD3(-f.userAccel.x, f.userAccel.y, f.userAccel.z),
                    gravity: SIMD3(-f.gravity.x, f.gravity.y, f.gravity.z),
                    rotationRate: SIMD3(f.rotationRate.x, -f.rotationRate.y, -f.rotationRate.z),
                    placement: .rightWrist
                )
            }
            let rightOut = bridge.predictExerciseWithEmbedding(windowFrames: mirroredRight)
            #expect(rightOut.predictions.first?.exerciseID == tc.expectedID)
            let rightReps = try #require(bridge.analyzeNeuralReps(frames: mirroredRight))
            #expect(rightReps.repCount == repRes.repCount)

            let mirroredRightCrownLeft = mirroredRight.map { f in
                NormalizedIMUFrame(
                    timestamp: f.timestamp,
                    userAccel: SIMD3(-f.userAccel.x, -f.userAccel.y, f.userAccel.z),
                    gravity: SIMD3(-f.gravity.x, -f.gravity.y, f.gravity.z),
                    rotationRate: SIMD3(-f.rotationRate.x, -f.rotationRate.y, f.rotationRate.z),
                    placement: .rightWrist
                ).canonicalizedForWatchCrown(isCrownLeft: true)
            }
            let rwCLOut = bridge.predictExerciseWithEmbedding(windowFrames: mirroredRightCrownLeft)
            #expect(rwCLOut.predictions.first?.exerciseID == tc.expectedID)
            let rwCLReps = try #require(bridge.analyzeNeuralReps(frames: mirroredRightCrownLeft))
            #expect(rwCLReps.repCount == repRes.repCount)
        }

        let meanAbsErr = Double(repErrors.reduce(0, +)) / Double(repErrors.count)
        let oboaCount = repErrors.filter { $0 <= 1 }.count
        #expect(meanAbsErr <= 0.9, "Expected mean MAE <= 0.9 reps across unseen real sets, got \(meanAbsErr)")
        #expect(oboaCount >= 6, "Expected >= 6/7 real unseen sets within ±1 rep, got \(oboaCount)/7")

 // Verify real unseen rest chunk is rejected cleanly as non_exercise with 0 neural reps
        let restFrames = try Self.loadIMUFixtureCSV(at: fixturesDir.appendingPathComponent("non_exercise_rest.csv"))
        let restCls = bridge.predictExerciseWithEmbedding(windowFrames: restFrames)
        #expect(restCls.nonExerciseProbability > 0.70)
        let restReps = try #require(bridge.analyzeNeuralReps(frames: restFrames))
        #expect(restReps.repCount == 0)

 // Verify corrupt NaN/Infinity BLE packet does not poison CoreML inference
        let zeroVec = SIMD3<Double>(0, 0, 0)
        let downGrav = SIMD3<Double>(0, -1, 0)
        let nanAccel = SIMD3<Double>(Double.nan, Double.infinity, -Double.infinity)
        let nanGrav = SIMD3<Double>(Double.nan, -1, 0)
        let nanGyro = SIMD3<Double>(Double.infinity, Double.nan, 0)
        var corruptFrames: [NormalizedIMUFrame] = []
        corruptFrames.reserveCapacity(256)
        for i in 0..<256 {
            corruptFrames.append(NormalizedIMUFrame(
                timestamp: Double(i) / 50.0,
                userAccel: i == 50 ? nanAccel : zeroVec,
                gravity: i == 50 ? nanGrav : downGrav,
                rotationRate: i == 50 ? nanGyro : zeroVec,
                placement: .leftWrist
            ))
        }
        let corruptCls = bridge.predictExerciseWithEmbedding(windowFrames: corruptFrames)
        #expect(corruptCls.nonExerciseProbability.isFinite)
        #expect(corruptCls.predictions.allSatisfy { $0.confidence.isFinite })
        let corruptReps = try #require(bridge.analyzeNeuralReps(frames: corruptFrames))
        #expect(corruptReps.densityIntegral.isFinite && corruptReps.repCount == 0)

 // Verify V5 L1 fix: dead-zero grav==0 buffer is rejected as non_exercise (>= 0.90) with 0 reps
        let deadZeroFrames = (0..<160).map { i in
            NormalizedIMUFrame(
                timestamp: Double(i) / 50.0,
                userAccel: zeroVec,
                gravity: zeroVec,
                rotationRate: zeroVec,
                placement: .leftWrist
            )
        }
        let deadZeroCls = bridge.predictExerciseWithEmbedding(windowFrames: deadZeroFrames)
        #expect(deadZeroCls.nonExerciseProbability >= 0.90)
        let deadZeroReps = try #require(bridge.analyzeNeuralReps(frames: deadZeroFrames))
        #expect(deadZeroReps.repCount == 0 && deadZeroReps.peakIndices.isEmpty)

 // Verify exercise-agnostic rep counter generalizes to synthetic out-of-distribution waveforms
        for exID in ["machine_chest_press", "lat_pulldown", "dumbbell_bicep_curl", "barbell_bench_press"] {
            let frames = SyntheticWorkoutGenerator.generateSet(
                .init(exerciseID: exID, repCount: 6, repDurationSeconds: 1.8, leadInRestSeconds: 0, leadOutRestSeconds: 0)
            )
            let neuralReps = try #require(bridge.countNeuralReps(frames: frames))
            #expect(abs(neuralReps - 6) <= 2)
        }

 // End-to-end KineticEngine + V2 CoreML integration tests (lazy load, NaN BLE immunity, personalization, ghost filter)
        let profile = PersonalKineticProfile()
        let engine = KineticEngine(enableCoreML: false, modelBundle: bundle)
        #expect(!engine.isCoreMLClassifierActive)
        engine.useNeuralModels = true
        #expect(engine.isCoreMLClassifierActive)
        #expect(engine.isCoreMLRepCounterActive)

 // 1. BLE decoder rejects NaN/Inf packets & KineticEngine IIR filters remain unpoisoned after corrupt frame
        var badPacket = Data(count: 28)
        let nanBits = Float.nan.bitPattern.littleEndian
        withUnsafeBytes(of: nanBits) { badPacket.replaceSubrange(0..<4, with: $0) }
        #expect(OpenKineticBLEPacketDecoder.decodeOpenKineticIMU(badPacket) == nil)

        let badFrame = NormalizedIMUFrame(
            timestamp: 0.0,
            userAccel: SIMD3(Double.nan, Double.infinity, 0),
            gravity: SIMD3(0, -1, 0),
            rotationRate: SIMD3(Double.nan, 0, 0),
            placement: .leftWrist
        )
        let badOut = engine.process(frame: badFrame)
        #expect(badOut.signalEnergy.isFinite)

 // Feed real unseen curl set + 5s quiet rest tail through KineticEngine
        let curlFrames = try Self.loadIMUFixtureCSV(at: fixturesDir.appendingPathComponent("dumbbell_bicep_curl.csv"))
        let curlTail = Self.appendQuietRestTail(to: curlFrames, seconds: 5.0)
        var curlDet: CompletedSetDetection?
        for f in curlTail {
            if let done = engine.process(frame: f).completedSet {
                curlDet = done
            }
        }
        let detectedCurl = try #require(curlDet)
        #expect(detectedCurl.primaryExerciseID == "dumbbell_bicep_curl")
        #expect(detectedCurl.repCountSource == .hybridCoreMLDSP)
        #expect(abs(detectedCurl.repCount - 10) <= 1)
        #expect(detectedCurl.velocityMetrics?.usedZUPT == true)
        let curlEmb = try #require(detectedCurl.neuralEmbedding)
        #expect(curlEmb.count == 64)

 // 2. Calibrating a custom non-CoreML exercise with the 64-D embedding wins over generic CoreML fallback!
        let personalEngine = KineticEngine(profile: profile, enableCoreML: true, modelBundle: bundle)
        profile.recordConfirmation(
            exerciseID: "ez_bar_preacher_curl",
            signature: detectedCurl.signature,
            neuralEmbedding: curlEmb
        )
        var personalizedDet: CompletedSetDetection?
        for f in curlTail {
            if let done = personalEngine.process(frame: f).completedSet {
                personalizedDet = done
            }
        }
        #expect(personalizedDet?.primaryExerciseID == "ez_bar_preacher_curl")
        #expect(personalizedDet?.topPredictions.first?.source == .personalProfile)

 // Unrelated squat set is NOT stolen by the calibrated curl!
        personalEngine.reset()
        let squatFrames = try Self.loadIMUFixtureCSV(at: fixturesDir.appendingPathComponent("barbell_back_squat.csv"))
        let squatTail = Self.appendQuietRestTail(to: squatFrames, seconds: 5.0)
        var squatDet: CompletedSetDetection?
        for f in squatTail {
            if let done = personalEngine.process(frame: f).completedSet {
                squatDet = done
            }
        }
        #expect(squatDet?.primaryExerciseID == "barbell_back_squat")
        if let sd = squatDet {
            #expect(abs(sd.repCount - 10) <= 1)
        }

 // 3. Real unseen rest stream does not emit a phantom set and leaves phase .idle
        let ghostEngine = KineticEngine(enableCoreML: true, modelBundle: bundle)
        let restTail = Self.appendQuietRestTail(to: restFrames, seconds: 5.0)
        var ghostDet: CompletedSetDetection?
        var lastPhase: KineticEnginePhase = .idle
        for f in restTail {
            let out = ghostEngine.process(frame: f)
            lastPhase = out.phase
            if let done = out.completedSet { ghostDet = done }
        }
        #expect(ghostDet == nil)
        #expect(lastPhase == .idle)
        #endif
    }

    @Test("WeightUnit groups thousands consistently for display while keeping TextField formattedValue ungrouped")
    func testWeightUnitGroupingAndEdgeCases() {
 // Sub-1000 integers and half-steps
        #expect(WeightUnit.kg.formatted(0) == "0 kg")
        #expect(WeightUnit.kg.formatted(-0.05) == "0 kg")
        #expect(WeightUnit.kg.formatted(20) == "20 kg")
        #expect(WeightUnit.kg.formatted(22.5) == "22.5 kg")
        #expect(WeightUnit.kg.formatted(999.5) == "999.5 kg")

 // Boundary rollover and realistic session volumes >= 1,000
        #expect(WeightUnit.kg.formatted(999.9) == "1,000 kg")
        #expect(WeightUnit.kg.formatted(1000) == "1,000 kg")
        #expect(WeightUnit.kg.formatted(2943) == "2,943 kg")
        #expect(WeightUnit.kg.formatted(3159.5) == "3,159.5 kg")
        #expect(WeightUnit.kg.formatted(4373) == "4,373 kg")
        #expect(WeightUnit.kg.formatted(12328) == "12,328 kg")
        #expect(WeightUnit.kg.formatted(1_234_567.5) == "1,234,567.5 kg")

 // Pounds conversions >= 1,000
        #expect(WeightUnit.lbs.formatted(460) == "1,014 lbs")
        #expect(WeightUnit.lbs.formatted(12328) == "27,178.5 lbs")
        #expect(WeightUnit.lbs.formattedLoad(500, isPerHandDumbbell: true) == "1,102.5 lbs ×2")

 // Negative delta (e.g., body weight change), overflow, and non-finite guards
        #expect(WeightUnit.kg.formatted(-5.5) == "-5.5 kg")
        #expect(WeightUnit.kg.formatted(-1250) == "-1,250 kg")
        #expect(WeightUnit.kg.formatted(.nan) == "0 kg")
        #expect(WeightUnit.kg.formatted(.infinity) == "0 kg")
        #expect(WeightUnit.kg.formatted(-.infinity) == "0 kg")
        #expect(WeightUnit.kg.formatted(1e308) == "0 kg")
        #expect(WeightUnit.lbs.formatted(1e308) == "0 lbs")
        #expect(WeightUnit.formattedDisplayNumber(3159.5) == "3,159.5")
        #expect(WeightUnit.formattedDisplayNumber(.nan) == "0")
        #expect(WeightUnit.formattedDisplayNumber(1e308) == "0")

 // formattedValue MUST remain ungrouped so Decimal/Double TextField parsing never breaks
        #expect(WeightUnit.kg.formattedValue(12328) == "12328")
        #expect(WeightUnit.kg.formattedValue(3159.5) == "3159.5")
        #expect(WeightUnit.kg.formattedValue(-0.05) == "0")
        #expect(WeightUnit.kg.formattedValue(.nan) == "0")
        #expect(WeightUnit.lbs.formattedValue(1e308) == "0")

 // parseInput handles dot-decimal, European comma-decimal, and grouped dot-decimal text
        #expect(WeightUnit.parseInput("22.5") == 22.5)
        #expect(WeightUnit.parseInput("22,5") == 22.5)
        #expect(WeightUnit.parseInput("1,250.5") == 1250.5)
        #expect(WeightUnit.parseInput("  1000 ") == 1000.0)
        #expect(WeightUnit.parseInput("") == nil)
        #expect(WeightUnit.parseInput("abc") == nil)

 // Compact & Total volume boundaries and non-finite/huge negative safety
        #expect(WeightUnit.formattedCompactValue(999.4) == "999")
        #expect(WeightUnit.formattedCompactValue(999.5) == "1k")
        #expect(WeightUnit.formattedCompactValue(999_499) == "999k")
        #expect(WeightUnit.formattedCompactValue(999_500) == "1.0M")
        #expect(WeightUnit.formattedCompactValue(-1_500) == "-2k")
        #expect(WeightUnit.formattedCompactValue(-1e20).hasPrefix("-"))
        #expect(WeightUnit.formattedCompactValue(.nan) == "0")
        #expect(WeightUnit.kg.formattedTotalVolume(999_999.4) == "999,999 kg")
        #expect(WeightUnit.kg.formattedTotalVolume(999_999.6) == "1.00M kg")
        #expect(WeightUnit.kg.formattedTotalVolume(48_364) == "48,364 kg")
        #expect(WeightUnit.kg.formattedTotalVolume(.nan) == "0 kg")
        #expect(WeightUnit.lbs.formattedTotalVolume(1e308) == "0 lbs")

 // TonnageComparison groups large counts, guards non-finite/huge, and fixes 470 kg singular piano
        let huge = TonnageComparison(count: 1234, objectName: "Shuttles", symbolName: "airplane")
        #expect(huge.formattedSummary == "≈ 1,234 Shuttles")
        #expect(TonnageComparison(count: .nan, objectName: "Cars", symbolName: "car.fill").formattedSummary == "≈ 0 Cars")
        #expect(TonnageComparison(count: .infinity, objectName: "Cars", symbolName: "car.fill").formattedSummary == "≈ 0 Cars")
        #expect(TrainingStatsEngine.tonnageComparison(forKg: .infinity) == nil)
        #expect(TrainingStatsEngine.tonnageComparison(forKg: 470)?.formattedSummary == "≈ 1 Grand Piano")
        #expect(TrainingStatsEngine.tonnageComparison(forKg: 420)?.formattedSummary == "≈ 0.9 Grand Pianos")

 // HeartRateZones.formatDuration guards non-finite/overflow and groups >= 1,000h
        #expect(HeartRateZones.formatDuration(.nan) == "0s")
        #expect(HeartRateZones.formatDuration(.infinity) == "0s")
        #expect(HeartRateZones.formatDuration(1200 * 3600 + 15 * 60) == "1,200h 15m")
    }

    @Test("completedEffectiveVolumeKg excludes uncompleted sets and matches TrainingStatsEngine exactly")
    func testCompletedEffectiveVolumeParity() {
        let catalog = ExerciseCatalog()
        let anchor = Date(timeIntervalSince1970: 1_766_300_000)

        let bench = WorkoutExerciseLog(
            exerciseID: "barbell_bench_press",
            exerciseName: "Barbell Bench Press",
            sets: [
                WorkoutSetLog(setIndex: 1, weightKg: 100, reps: 8, isCompleted: true),
                WorkoutSetLog(setIndex: 2, weightKg: 100, reps: 8, isCompleted: false),
            ]
        )
        let dbCurl = WorkoutExerciseLog(
            exerciseID: "dumbbell_bicep_curl",
            exerciseName: "Dumbbell Bicep Curl",
            sets: [
                WorkoutSetLog(setIndex: 1, weightKg: 15, reps: 10, isCompleted: true),
                WorkoutSetLog(setIndex: 2, weightKg: 15, reps: 12, isCompleted: false),
            ]
        )
        let unstarted = WorkoutExerciseLog(
            exerciseID: "lat_pulldown",
            exerciseName: "Lat Pulldown",
            sets: [
                WorkoutSetLog(setIndex: 1, weightKg: 70, reps: 10, isCompleted: false),
            ]
        )
        let session = WorkoutSession(
            title: "Mixed Partial",
            startedAt: anchor,
            endedAt: anchor.addingTimeInterval(2400),
            exercises: [bench, dbCurl, unstarted]
        )

 // Completed volume excludes uncompleted sets while honoring dumbbell per-hand mode
        #expect(session.completedSetsCount == 2)
        #expect(abs(bench.completedEffectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog) - 800.0) < 0.01)
        #expect(abs(dbCurl.completedEffectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog) - 300.0) < 0.01)
        #expect(abs(dbCurl.completedEffectiveVolumeKg(dumbbellMode: .combined, catalog: catalog) - 150.0) < 0.01)
        #expect(unstarted.completedEffectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog) == 0.0)

        let perHandCompleted = session.completedEffectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog)
        let combinedCompleted = session.completedEffectiveVolumeKg(dumbbellMode: .combined, catalog: catalog)
        #expect(abs(perHandCompleted - 1100.0) < 0.01)
        #expect(abs(combinedCompleted - 950.0) < 0.01)
 // Legacy effectiveVolumeKg still includes planned/uncompleted sets
        #expect(session.effectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog) > perHandCompleted)

 // Exact parity with TrainingStatsEngine for both dumbbell display modes
        for mode in [DumbbellWeightMode.perHand, .combined] {
            let stats = TrainingStatsEngine.compute(
                sessions: [session],
                range: .allTime,
                dumbbellMode: mode,
                catalog: catalog,
                now: anchor
            )
            let expected = session.completedEffectiveVolumeKg(dumbbellMode: mode, catalog: catalog)
            #expect(abs(stats.totalVolumeKg - expected) < 0.01)
            #expect(abs((stats.heaviestSession?.volumeKg ?? -1) - expected) < 0.01)
            #expect(stats.totalSets == session.completedSetsCount)
        }

 // Empty / all-uncompleted session yields 0 completed volume, 0 completed sets,
 // zero muscle fatigue in RecoveryEngine, and does not inflate Smart Weight 1RM.
        let emptySession = WorkoutSession(title: "Planned Only", startedAt: anchor, endedAt: anchor.addingTimeInterval(1800), exercises: [unstarted])
        #expect(emptySession.completedSetsCount == 0)
        #expect(emptySession.completedEffectiveVolumeKg(dumbbellMode: .perHand, catalog: catalog) == 0.0)

        let plannedRecovery = RecoveryEngine.calculate(sessions: [emptySession], catalog: catalog, now: anchor.addingTimeInterval(3600))
        #expect(plannedRecovery[.lats]?.readinessPercent == 100)

        if let latDef = catalog.exercise(id: "lat_pulldown") {
            let smartOnPlanned = AdaptiveWorkoutPlanner.suggestSmartWeight(for: latDef, history: [emptySession], gym: .commercialGym)
            #expect(smartOnPlanned.previousBest1RMKg == nil)
        }
    }

    private static func appendQuietRestTail(to frames: [NormalizedIMUFrame], seconds: Double) -> [NormalizedIMUFrame] {
        guard let last = frames.last else { return frames }
        var out = frames
        let count = Int(seconds * 50.0)
        for i in 1...count {
            out.append(NormalizedIMUFrame(
                timestamp: last.timestamp + Double(i) * 0.02,
                userAccel: SIMD3(0, 0, 0),
                gravity: last.gravity,
                rotationRate: SIMD3(0, 0, 0),
                placement: last.placement
            ))
        }
        return out
    }

    private static func loadIMUFixtureCSV(at url: URL) throws -> [NormalizedIMUFrame] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var frames: [NormalizedIMUFrame] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") || line.hasPrefix("timestamp") { continue }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 10,
                  let ts = Double(cols[0]),
                  let ax = Double(cols[1]), let ay = Double(cols[2]), let az = Double(cols[3]),
                  let gx = Double(cols[4]), let gy = Double(cols[5]), let gz = Double(cols[6]),
                  let grx = Double(cols[7]), let gry = Double(cols[8]), let grz = Double(cols[9])
            else { continue }
            frames.append(NormalizedIMUFrame(
                timestamp: ts,
                userAccel: SIMD3(ax, ay, az),
                gravity: SIMD3(grx, gry, grz),
                rotationRate: SIMD3(gx, gy, gz),
                placement: .leftWrist
            ))
        }
        return frames
    }
}
