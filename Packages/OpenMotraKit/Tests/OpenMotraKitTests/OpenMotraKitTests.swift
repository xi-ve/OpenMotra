import Foundation
import Testing
#if canImport(CoreML)
import CoreML
#endif
@testable import WearableBridge
@testable import OpenKineticCore
@testable import OpenMotraDomain

@Suite("OpenMotraKit Core Engine & Domain Tests")
struct OpenMotraKitTests {

    @Test("DSP rep counter accurately counts reps across free weights, machines, and cables")
    func testRepCountingAccuracy() {
        let testCases: [(exercise: String, reps: Int, duration: Double)] = [
            ("barbell_bench_press", 8, 2.0),
            ("dumbbell_bicep_curl", 10, 1.8),
            ("barbell_back_squat", 5, 2.6),
            ("overhead_press", 6, 2.1),
            ("lateral_raise", 12, 1.6),
            ("barbell_row", 8, 1.9),
            ("machine_chest_press", 8, 1.9),
            ("pec_deck", 10, 1.8),
            ("hack_squat", 8, 2.2),
            ("lat_pulldown", 10, 1.9),
        ]

        for tc in testCases {
            let engine = KineticEngine(enableCoreML: false)
            let frames = SyntheticWorkoutGenerator.generateSet(
                .init(
                    exerciseID: tc.exercise,
                    repCount: tc.reps,
                    repDurationSeconds: tc.duration,
                    leadInRestSeconds: 2.0,
                    leadOutRestSeconds: 3.5
                )
            )

            var completed: [CompletedSetDetection] = []
            for f in frames {
                let out = engine.process(frame: f)
                if let set = out.completedSet {
                    completed.append(set)
                }
            }

            #expect(completed.count == 1, "Expected 1 completed set for \(tc.exercise), got \(completed.count)")
            if let detected = completed.first {
                #expect(
                    abs(detected.repCount - tc.reps) <= 1,
                    "Rep count mismatch for \(tc.exercise): expected \(tc.reps), got \(detected.repCount)"
                )
                #expect(
                    detected.primaryExerciseID == tc.exercise,
                    "Expected \(tc.exercise) to classify cleanly, got \(detected.primaryExerciseID ?? "nil")"
                )
            }
        }
    }

    @Test("Equipment modality classifier accurately separates Guided Machines, Cables, and Free Weights")
    func testMachineVsCableVsFreeWeightDetection() {
        let expectations: [(exercise: String, modality: EquipmentModality)] = [
            ("machine_chest_press", .guidedMachine),
            ("pec_deck", .guidedMachine),
            ("hack_squat", .guidedMachine),
            ("smith_bench_press", .guidedMachine),
            ("lat_pulldown", .cableMachine),
            ("tricep_pushdown", .cableMachine),
            ("barbell_bench_press", .freeWeight),
            ("dumbbell_bicep_curl", .freeWeight),
        ]

        for item in expectations {
            let frames = SyntheticWorkoutGenerator.generateSet(
                .init(exerciseID: item.exercise, repCount: 6, repDurationSeconds: 1.9, leadInRestSeconds: 0, leadOutRestSeconds: 0)
            )
            let sig = ExerciseFeatureExtractor.extract(from: frames, estimatedCadenceHz: 1.0 / 1.9)
            let result = EquipmentModalityClassifier.classify(signature: sig)
            #expect(
                result.modality == item.modality,
                "Modality mismatch for \(item.exercise): expected \(item.modality.rawValue), got \(result.modality.rawValue) (lin=\(sig.trajectoryLinearity), plan=\(sig.gyroPlanarity), endStop=\(sig.endStopSharpness), sym=\(sig.velocitySymmetry))"
            )
        }
    }

    @Test("Personal Kinetic Profile learns a brand new custom exercise locally on-device")
    func testOnDevicePersonalAdaptation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profileURL = tmpDir.appendingPathComponent("personal_profile.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let profile = PersonalKineticProfile(storageURL: profileURL)
        var values: [Double] = [
            0.65, -0.55, 0.52,
            0.25, 0.85, 0.45,
            0.42, 0.65, 0.31,
            0.70, 0.55, 0.80,
            0.50, 0.72,
            0.40, 0.30, 0.86,
            0.84, 1.10, 0.55,
            0.97, 0.96, 0.45, 0.88
        ]
        values = Array(values.prefix(MotionSignature.dimension))
        let customSig = MotionSignature(values: values)

        profile.recordConfirmation(exerciseID: "custom_kettlebell_windmill", signature: customSig)
        #expect(profile.learnedExerciseCount() == 1)

        let reloaded = PersonalKineticProfile(storageURL: profileURL)
        let predictions = reloaded.classify(signature: customSig, topK: 3)
        #expect(predictions.first?.exerciseID == "custom_kettlebell_windmill")
        #expect(predictions.first?.source == .personalProfile)
    }

    @Test("BLE Heart Rate (0x2A37) and OpenKinetic 28-byte IMU packet decoders")
    func testBLEPacketDecoders() {
        #if canImport(CoreBluetooth)
        let hr8 = Data([0x00, 142])
        #expect(OpenKineticBLEPacketDecoder.decodeHeartRateBPM(hr8) == 142.0)

        let hr16 = Data([0x01, 0xB9, 0x00])
        #expect(OpenKineticBLEPacketDecoder.decodeHeartRateBPM(hr16) == 185.0)

        var packet = Data()
        let floats: [Float] = [0.1, 0.9, -0.2, 0.5, -0.4, 1.2]
        for f in floats {
            var bits = f.bitPattern.littleEndian
            packet.append(Data(bytes: &bits, count: 4))
        }
        var tsMs = UInt32(12500).littleEndian
        packet.append(Data(bytes: &tsMs, count: 4))

        let decoded = OpenKineticBLEPacketDecoder.decodeOpenKineticIMU(packet, placement: .rightWrist, latestHeartRateBPM: 142)
        #expect(decoded != nil)
        #expect(abs((decoded?.timestamp ?? 0) - 12.5) < 0.001)
        #expect(abs((decoded?.userAccel.y ?? 0) - 0.9) < 0.001)
        #expect(decoded?.heartRateBPM == 142)
        #expect(decoded?.placement == .rightWrist)
        #endif
    }

    @Test("Exercise catalog loads 420+ unique exercises and resolves machine & Motra aliases")
    func testExerciseCatalogAndAliasResolution() {
        let catalog = ExerciseCatalog()
        let all = catalog.allExercises
        #expect(all.count >= 420, "Expected >= 420 exercises, got \(all.count)")
        let uniqueIDs = Set(all.map(\.id))
        #expect(uniqueIDs.count == all.count, "Duplicate exercise IDs found in exercises.json")

        #expect(catalog.matchImportedName("Bench Press")?.id == "barbell_bench_press")
        #expect(catalog.matchImportedName("Chest Press Machine")?.id == "machine_chest_press")
        #expect(catalog.matchImportedName("Pec Deck")?.id == "pec_deck")
        #expect(catalog.matchImportedName("Leg Press")?.id == "leg_press")
        #expect(catalog.matchImportedName("Hack Squat")?.id == "hack_squat")
        #expect(catalog.matchImportedName("DB Curl")?.id == "dumbbell_bicep_curl")
        #expect(catalog.matchImportedName("RDL")?.id == "romanian_deadlift")
        #expect(catalog.matchImportedName("Face Pulls")?.id == "face_pull")
        #expect(catalog.matchImportedName("Wide Grip Lat Pulldown")?.id == "lat_pulldown")
    }

    @Test("PlateCalculator returns exact Olympic plate stacks for kg and lbs bars")
    func testPlateCalculator() {
        let kgPlan = PlateCalculator.calculate(targetWeightKg: 100.0, barWeightKg: 20.0, unit: .kg)
        #expect(kgPlan.platesPerSide == [25, 15])
        #expect(abs(kgPlan.achievedWeightKg - 100.0) < 0.01)

        let lbsTargetKg = WeightUnit.lbs.toKilograms(225.0)
        let lbsPlan = PlateCalculator.calculate(targetWeightKg: lbsTargetKg, barWeightKg: 20.0, unit: .lbs)
        #expect(lbsPlan.platesPerSide == [45, 45])
    }

    @Test("Muscle Recovery Engine calculates fatigue decay and honors 1-tap manual override")
    func testRecoveryEngineAndManualOverride() {
        let now = Date()
        let heavyPush = WorkoutSession(
            title: "Push Day",
            startedAt: now.addingTimeInterval(-3 * 3600),
            endedAt: now.addingTimeInterval(-2 * 3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: (1...6).map { WorkoutSetLog(setIndex: $0, weightKg: 80, reps: 10) }
                )
            ]
        )

        let baseline = RecoveryEngine.calculate(sessions: [heavyPush], now: now)
        #expect(baseline[.chest]!.readinessPercent < 60)
        #expect(baseline[.quads]!.readinessPercent == 100)

        let override = MuscleRecoveryOverride(muscle: .chest, readinessPercent: 95, setAt: now, durationHours: 24)
        let overridden = RecoveryEngine.calculate(sessions: [heavyPush], overrides: [.chest: override], now: now)
        #expect(overridden[.chest]?.readinessPercent == 95)
        #expect(overridden[.chest]?.isManuallyOverridden == true)
    }

    @Test("Adaptive Workout Planner progresses Smart Weights and respects Gym Builder equipment")
    func testSmartWeightsAndGymBuilder() {
        let catalog = ExerciseCatalog()
        let bench = catalog.exercise(id: "barbell_bench_press")!

        let pastSession = WorkoutSession(
            title: "Upper",
            startedAt: Date().addingTimeInterval(-72 * 3600),
            endedAt: Date().addingTimeInterval(-71 * 3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 12),
                        WorkoutSetLog(setIndex: 2, weightKg: 80, reps: 12),
                        WorkoutSetLog(setIndex: 3, weightKg: 80, reps: 12),
                    ]
                )
            ]
        )

        let rec = AdaptiveWorkoutPlanner.suggestSmartWeight(for: bench, history: [pastSession], gym: .commercialGym, targetRepMin: 8, targetRepMax: 12)
        #expect(rec.recommendedWeightKg == 82.5)

        let homeGym = GymProfile.homeDumbbells
        let recovery = RecoveryEngine.calculate(sessions: [pastSession])
        let generated = AdaptiveWorkoutPlanner.generateWorkout(goal: .smartAuto, durationMinutes: 40, recovery: recovery, gym: homeGym, history: [pastSession], catalog: catalog)
        #expect(!generated.exercises.isEmpty)
        for ex in generated.exercises {
            let def = catalog.exercise(id: ex.exerciseID)!
            #expect(homeGym.availableEquipment.contains(def.equipment))
        }
    }

    @Test("LocalWorkoutStore persists custom exercises backward-compatibly")
    func testLocalWorkoutStoreCustomExercises() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("OMStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LocalWorkoutStore(directoryURL: tmpDir)
        let custom = ExerciseDefinition(
            id: "custom_prime_press",
            name: "Prime Chest Press",
            primaryMuscles: [.chest],
            equipment: .machine,
            movementPattern: .horizontalPush
        )
        var snap = await store.loadSnapshot()
        snap.customExercises.append(custom)
        try await store.saveSnapshot(snap)

        let reloaded = LocalWorkoutStore(directoryURL: tmpDir)
        let loadedSnap = await reloaded.loadSnapshot()
        #expect(loadedSnap.customExercises.first?.id == "custom_prime_press")
    }

    @Test("Motra CSV Importer parses real-world exports and roundtrips cleanly via Exporter")
    func testMotraCSVImportAndExportRoundtrip() {
        let sampleCSV = """
        Date,Workout Name,Exercise Name,Set Order,Weight (lbs),Reps,Set Type,Rest Seconds,Auto Detected,Notes
        2026-12-10 08:30:00,"Push Day, Heavy",Bench Press,1,135,10,Warmup,60,true,"Easy warmup"
        2026-12-10 08:33:00,"Push Day, Heavy",Bench Press,2,185,8,Working,120,true,
        2026-12-10 08:40:00,"Push Day, Heavy",DB Lateral Raise,1,20,15,Working,60,true,
        2026-12-12 09:00:00,Pull Day,My Custom Cable Pull,1,50,12,Working,75,false,"Felt great"
        """

        let catalog = ExerciseCatalog()
        let summary = MotraCSVImporter.importCSV(sampleCSV, catalog: catalog)
        #expect(summary.sessions.count == 2)
        #expect(summary.totalRowsParsed == 4)
        #expect(summary.matchedExerciseCount == 2)
        #expect(summary.customExerciseNames == ["My Custom Cable Pull"])

        let exported = OpenMotraExporter.exportCSV(sessions: summary.sessions, unit: .kg)
        let reimported = MotraCSVImporter.importCSV(exported, catalog: catalog)
        #expect(reimported.sessions.count == 2)
        #expect(reimported.totalRowsParsed == 4)
    }

    @Test("Sample multi-session Motra CSV fixture imports all 3 workouts and 13 sets cleanly")
    func testSampleMotraFixtureCSV() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OpenMotraKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // OpenMotraKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appendingPathComponent("Tests/Fixtures/sample_motra_export.csv")
        let csv = try String(contentsOf: fixtureURL, encoding: .utf8)
        let catalog = ExerciseCatalog()
        let summary = MotraCSVImporter.importCSV(csv, catalog: catalog)
        #expect(summary.sessions.count == 3)
        #expect(summary.totalRowsParsed == 13)
        #expect(summary.matchedExerciseCount == 10)
        #expect(summary.customExerciseNames == ["My Custom Cable Pull"])
    }

    @Test("Native XLSX reader parses OOXML workbook and Excel serial dates into Motra workouts")
    func testXLSXReaderAndImport() {
        let rows: [[String]] = [
            ["Date", "Workout Name", "Exercise Name", "Set Order", "Weight (lbs)", "Reps", "Set Type", "RPE"],
            ["46366.3541666", "XLSX Push Session", "Bench Press", "1", "185", "8", "Working", "8"],
            ["46366.358", "XLSX Push Session", "Machine Chest Press", "1", "150", "10", "Working", "9"],
        ]
        let xlsxData = XLSXReader.createMinimalXLSX(rows: rows)
        let catalog = ExerciseCatalog()
        let summary = MotraCSVImporter.importXLSX(xlsxData, catalog: catalog)
        #expect(summary.warnings.isEmpty)
        #expect(summary.sessions.count == 1)
        #expect(summary.totalRowsParsed == 2)
        #expect(summary.sessions.first?.sourceWearable == "Imported (Motra XLSX)")
        #expect(summary.sessions.first?.exercises.first?.sets.first?.rpe == 8)
    }

    @Test("JSON backup roundtrip and import deduplication prevent duplicate sessions")
    func testJSONImportAndDeduplication() throws {
        let now = Date()
        let s1 = WorkoutSession(
            title: "Upper Push",
            startedAt: now,
            endedAt: now.addingTimeInterval(3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 10)]
                )
            ],
            perceivedExertion: 8
        )
        let jsonData = try OpenMotraExporter.exportJSON(sessions: [s1])
        let imported = MotraCSVImporter.importJSON(jsonData)
        #expect(imported.sessions.count == 1)
        #expect(imported.sessions.first?.perceivedExertion == 8)

        let dedup = MotraCSVImporter.deduplicate(imported.sessions, against: [s1])
        #expect(dedup.unique.isEmpty)
        #expect(dedup.skippedCount == 1)
    }

    @Test("PREngine detects new Weight/1RM PRs and computes weekly streak accurately")
    func testPREngineAndWeeklyStreak() {
        let now = Date()
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let twoWeeksAgo = now.addingTimeInterval(-14 * 86400)

        let older = WorkoutSession(
            title: "Push A",
            startedAt: twoWeeksAgo,
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 8)]
                )
            ]
        )
        let prev = WorkoutSession(
            title: "Push B",
            startedAt: weekAgo,
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [WorkoutSetLog(setIndex: 1, weightKg: 82.5, reps: 8)]
                )
            ]
        )
        let latest = WorkoutSession(
            title: "Push C",
            startedAt: now,
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [WorkoutSetLog(setIndex: 1, weightKg: 90, reps: 8)]
                )
            ]
        )

        let badges = PREngine.checkSetPR(exerciseID: "barbell_bench_press", weightKg: 90, reps: 8, priorHistory: [older, prev])
        #expect(badges.isWeightPR)
        #expect(badges.is1RMPR)
        #expect(badges.hasAnyPR)

        let highlights = PREngine.sessionPRHighlights(session: latest, priorHistory: [older, prev])
        #expect(highlights.count == 1)
        #expect(highlights.first?.metricLabel == "Est. 1RM PR")

        let streak = PREngine.weeklyStreak(sessions: [older, prev, latest], now: now)
        #expect(streak >= 3)
    }

    @Test("AdaptiveWorkoutPlanner suggests fresh exercises, template readiness, and last-hit text")
    func testPlannerParityHelpers() {
        let now = Date()
        let catalog = ExerciseCatalog()
        let history = [
            WorkoutSession(
                title: "Push Foundations",
                startedAt: now.addingTimeInterval(-3 * 86400),
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "barbell_bench_press",
                        exerciseName: "Barbell Bench Press",
                        sets: [WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 10)]
                    )
                ]
            )
        ]
        let recovery = RecoveryEngine.calculate(sessions: history, catalog: catalog, now: now)
        let tpl = WorkoutTemplate(
            name: "Push Foundations",
            exercises: [TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press")]
        )
        let readiness = AdaptiveWorkoutPlanner.templateReadinessPercent(for: tpl, recovery: recovery, catalog: catalog)
        #expect(readiness >= 5 && readiness <= 100)
        #expect(AdaptiveWorkoutPlanner.lastHitRelativeText(for: tpl, history: history, now: now) == "Last hit 3 days ago")

        let suggestion = AdaptiveWorkoutPlanner.suggestNextExercise(
            excluding: ["barbell_bench_press"],
            recovery: recovery,
            gym: .commercialGym,
            history: history,
            catalog: catalog
        )
        #expect(suggestion != nil)
        #expect(suggestion?.exercise.id != "barbell_bench_press")
    }

    @Test("Store persists appearance/rest/bookmarks, profile tracks calibrations, and catalog gives instructions")
    func testStorePreferencesAndCatalogInstructions() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LocalWorkoutStore(directoryURL: tmpDir)
        var snap = await store.loadSnapshot()
        snap.appearanceMode = .light
        snap.defaultRestSeconds = 120
        snap.bookmarkedExerciseIDs = ["barbell_bench_press", "machine_chest_press"]
        try await store.saveSnapshot(snap)

        let reloaded = LocalWorkoutStore(directoryURL: tmpDir)
        let loaded = await reloaded.loadSnapshot()
        #expect(loaded.appearanceMode == .light)
        #expect(loaded.defaultRestSeconds == 120)
        #expect(loaded.bookmarkedExerciseIDs.contains("machine_chest_press"))

        let profileURL = tmpDir.appendingPathComponent("profile.json")
        let profile = PersonalKineticProfile(storageURL: profileURL)
        let sig = MotionSignature(values: Array(repeating: 0.4, count: 24))
        profile.recordConfirmation(exerciseID: "machine_chest_press", signature: sig)
        #expect(profile.calibrationCount(for: "machine_chest_press") == 1)
        profile.resetCalibration(for: "machine_chest_press")
        #expect(profile.calibrationCount(for: "machine_chest_press") == 0)

        let catalog = ExerciseCatalog()
        let bench = try #require(catalog.exercise(id: "barbell_bench_press"))
        #expect(catalog.instructions(for: bench).count == 3)
        #expect(catalog.recommendedTempo(for: bench) == "3:0:2:1")
    }

    @Test("Motra block XLSX format parses strength, cardio walks, HR Zones, Effort, and exportXLSX roundtrips")
    func testMotraBlockXLSXAndExportRoundtrip() {
        let blockRows: [[String]] = [
            ["Monday Evening Workout"],
            ["Workout Start", "2025-08-11 20:51:41"],
            ["Workout End", "2025-08-11 21:44:05"],
            ["Total Duration (seconds)", "3145"],
            ["Total Sets", "2"],
            ["Burned Calories", "519"],
            ["Total TVL (kgs)", "2100"],
            ["Effort", "9"],
            [""],
            ["Heart Rate Zones"],
            ["Zone 1", "Zone 2", "Zone 3", "Zone 4", "Zone 5"],
            ["0s", "7m 26s", "31m 49s", "6m 33s", "25s"],
            [""],
            ["All Sets"],
            ["Exercise", "Weight (kgs)", "Reps", "Time (seconds)", "Distance (m)", "Rest Time (seconds)", "Effort", "Primary Muscle Groups", "Note"],
            ["Machine Seated Chest Press", "60", "15", "40", "0", "110", "", "chest", "Solid"],
            ["Machine Tricep Press", "55", "12", "35", "0", "90", "", "triceps", ""],
            [""],
            ["Tuesday Walk"],
            ["Workout Start", "2025-08-12 18:00:00"],
            ["Workout End", "2025-08-12 18:30:00"],
            ["Total Duration (seconds)", "1800"],
            ["Total Sets", "0"],
            ["Burned Calories", "250"],
        ]
        let xlsx = XLSXReader.createMinimalXLSX(rows: blockRows)
        let catalog = ExerciseCatalog()
        let summary = MotraCSVImporter.importXLSX(xlsx, catalog: catalog)
        #expect(summary.sessions.count == 2)
        #expect(summary.totalRowsParsed == 2)
        let strength = summary.sessions.first(where: { $0.title == "Monday Evening Workout" })
        #expect(strength?.perceivedExertion == 9)
        #expect(strength?.heartRateZones?.zone3Seconds == 1909.0)
        #expect(strength?.exercises.first?.sets.first?.durationSeconds == 40)
        #expect(summary.sessions.first(where: { $0.title == "Tuesday Walk" })?.isCardioOnly == true)

        let exportedXLSX = OpenMotraExporter.exportXLSX(sessions: [strength!], unit: .kg)
        let reimported = MotraCSVImporter.importXLSX(exportedXLSX, catalog: catalog)
        #expect(reimported.totalRowsParsed == 2)
    }

    @Test("Large 178-workout multi-session XLSX export roundtrips cleanly with zero warnings")
    func testLargeMultiSessionXLSXRoundtrip() throws {
        let catalog = ExerciseCatalog()
        let anchor = Date(timeIntervalSince1970: 1_798_220_000)
        let exercisePool: [(id: String, name: String, weight: Double, reps: Int)] = [
            ("barbell_bench_press", "Barbell Bench Press", 85, 8),
            ("lat_pulldown", "Lat Pulldown", 70, 10),
            ("machine_chest_press", "Machine Chest Press", 65, 10),
            ("barbell_back_squat", "Barbell Back Squat", 110, 5),
            ("dumbbell_bicep_curl", "Dumbbell Bicep Curl", 16, 12),
        ]
        let sessions: [WorkoutSession] = (0..<178).map { i in
            let start = anchor.addingTimeInterval(-Double(i) * 3.0 * 86400)
            let exA = exercisePool[i % exercisePool.count]
            let exB = exercisePool[(i + 1) % exercisePool.count]
            return WorkoutSession(
                title: "Session \(i + 1)",
                startedAt: start,
                endedAt: start.addingTimeInterval(3300),
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: exA.id,
                        exerciseName: exA.name,
                        sets: (1...3).map { s in
                            WorkoutSetLog(setIndex: s, weightKg: exA.weight, reps: exA.reps, setType: .working, isCompleted: true)
                        }
                    ),
                    WorkoutExerciseLog(
                        exerciseID: exB.id,
                        exerciseName: exB.name,
                        sets: (1...2).map { s in
                            WorkoutSetLog(setIndex: s, weightKg: exB.weight, reps: exB.reps, setType: .working, isCompleted: true)
                        }
                    ),
                ],
                averageHeartRateBPM: 132,
                activeCalories: 420
            )
        }
        let xlsxData = OpenMotraExporter.exportXLSX(sessions: sessions, unit: .kg)
        let summary = MotraCSVImporter.importXLSX(xlsxData, catalog: catalog)
        #expect(summary.sessions.count == 178)
        #expect(summary.totalRowsParsed == 890)
        #expect(summary.customExerciseNames.isEmpty)
        #expect(summary.warnings.isEmpty)
    }

    @Test("Warm-up generator, exercise swap, HR duration parser, and profile/preferences store persistence")
    func testWarmupsSwapsAndProfilePreferences() async throws {
        #expect(HeartRateZones.parseDuration("31m 49s") == 1909)
        #expect(HeartRateZones.parseDuration("1h 2m 10s") == 3730)

        let catalog = ExerciseCatalog()
        let bench = try #require(catalog.exercise(id: "barbell_bench_press"))
        let warmups = AdaptiveWorkoutPlanner.warmupSets(for: 100, exercise: bench, gym: .commercialGym)
        #expect(warmups.count == 3)
        #expect(warmups.allSatisfy { $0.setType == .warmup && !$0.isCompleted })

        let swaps = AdaptiveWorkoutPlanner.swapAlternatives(for: bench, gym: .commercialGym, catalog: catalog)
        #expect(!swaps.isEmpty)
        #expect(swaps.allSatisfy { $0.id != bench.id })

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalWorkoutStore(directoryURL: tmpDir)
        var snap = await store.loadSnapshot()
        snap.userProfile.displayName = "Athlete"
        snap.userProfile.weeklyWorkoutTarget = 5
        snap.preferences.dumbbellDisplayMode = .combined
        snap.preferences.autoWarmupSets = true
        try await store.saveSnapshot(snap)

        let reloaded = LocalWorkoutStore(directoryURL: tmpDir)
        let loaded = await reloaded.loadSnapshot()
        #expect(loaded.userProfile.displayName == "Athlete")
        #expect(loaded.userProfile.weeklyWorkoutTarget == 5)
        #expect(loaded.preferences.dumbbellDisplayMode == .combined)
        #expect(loaded.preferences.autoWarmupSets == true)
    }

    @Test("WatchLiveWorkoutState encodes and decodes with workoutID, revision, and typed enums")
    func watchLiveWorkoutStateCodableRoundTrip() throws {
        let workoutID = UUID()
        let start = Date(timeIntervalSince1970: 1_798_220_000)
        let updated = start.addingTimeInterval(42)
        let log = WorkoutExerciseLog(
            exerciseID: "machine_chest_press",
            exerciseName: "Machine Chest Press",
            sets: [
                WorkoutSetLog(
                    setIndex: 1,
                    weightKg: 70,
                    reps: 10,
                    detectedAutomatically: true,
                    averageHeartRateBPM: 132,
                    completedAt: updated,
                    isCompleted: true
                )
            ]
        )
        let original = WatchLiveWorkoutState(
            workoutID: workoutID,
            revision: 1_798_220_042_000,
            lifecycleStatus: .active,
            workoutTitle: "Just Lift",
            startedAt: start,
            elapsedSeconds: 42,
            phaseKind: .active,
            activeReps: 6,
            signalEnergy: 0.74,
            heartRateBPM: 132,
            activeCalories: 18.5,
            activeExerciseID: "machine_chest_press",
            restTimerRemaining: 0,
            loggedExercises: [log],
            sender: .watch,
            updatedAt: updated
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WatchLiveWorkoutState.self, from: data)

        #expect(decoded == original)
        #expect(decoded.totalCompletedSets == 1)
    }

    @Test("WatchWireCodec round-trips templates, preferences, live state, and completed session")
    func testWatchWireCodecRoundTrip() throws {
        let tpl = WorkoutTemplate(
            name: "Push",
            focusSummary: "Chest",
            exercises: [TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press")]
        )
        var prefs = WorkoutPreferences.default
        prefs.compoundRestSeconds = 150
        prefs.dumbbellDisplayMode = .combined
        let prefsPayload = WatchSyncPreferencesPayload(weightUnit: .lbs, preferences: prefs, maxHeartRateBPM: 186)

        let tData = try #require(WatchWireCodec.encodeTemplatesData([tpl]))
        let pData = try #require(WatchWireCodec.encodePreferencesData(prefsPayload))
        let ctx = WatchWireCodec.encodeTemplatesContext(templatesData: tData, preferencesData: pData, weightUnit: .lbs)
        let decodedCtx = WatchWireCodec.decode(ctx)
        #expect(decodedCtx.templates?.first?.name == "Push")
        #expect(decodedCtx.preferencesPayload?.weightUnit == .lbs)
        #expect(decodedCtx.preferencesPayload?.preferences.compoundRestSeconds == 150)
        #expect(decodedCtx.preferencesPayload?.maxHeartRateBPM == 186)

        let rev1 = WatchWireCodec.nextRevision(after: 0)
        let rev2 = WatchWireCodec.nextRevision(after: rev1)
        #expect(rev2 > rev1)

        let live = WatchLiveWorkoutState(revision: rev2, lifecycleStatus: .active, phaseKind: .active, activeReps: 5, sender: .iphone)
        let liveData = try #require(WatchWireCodec.encodeLiveStateData(live))
        let liveRaw = WatchWireCodec.encodeLiveStatePayload(data: liveData, revision: rev2)
        let decodedLive = WatchWireCodec.decode(liveRaw)
        #expect(decodedLive.liveState?.revision == rev2)
        #expect(decodedLive.liveState?.sender == .iphone)
        #expect(decodedLive.liveState?.activeReps == 5)

        let completed = WorkoutSession(title: "Done", exercises: [])
        let completedRaw = try #require(WatchWireCodec.encodeCompletedSession(completed))
        #expect(WatchWireCodec.decode(completedRaw).completedSession?.title == "Done")
    }

    @Test("Planner preserves unweighted bodyweight, ranks loaded lifts over Push-Up, honors progressionStyle, and cycles suggestions")
    func testPlannerFixesAndProgressionStyles() throws {
        let catalog = ExerciseCatalog()
        let pushUp = try #require(catalog.exercise(id: "push_up"))
        let bench = try #require(catalog.exercise(id: "barbell_bench_press"))

 // Unweighted bodyweight with high reps must stay 0 kg
        let bwHistory = [
            WorkoutSession(
                title: "BW",
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "push_up",
                        exerciseName: "Push-Up",
                        sets: [WorkoutSetLog(setIndex: 1, weightKg: 0, reps: 25)]
                    )
                ]
            )
        ]
        let bwRec = AdaptiveWorkoutPlanner.suggestSmartWeight(for: pushUp, history: bwHistory, gym: .commercialGym, targetRepMin: 8, targetRepMax: 12)
        #expect(bwRec.recommendedWeightKg == 0)

 // Commercial gym push workout should pick loaded chest lifts over Push-Up
        let recovery = RecoveryEngine.calculate(sessions: [], catalog: catalog)
        let generated = AdaptiveWorkoutPlanner.generateWorkout(goal: .push, durationMinutes: 45, recovery: recovery, gym: .commercialGym, history: [], catalog: catalog)
        #expect(generated.exercises.first?.exerciseID != "push_up")
        #expect(!generated.focusSummary.contains("Tailored for"))

 // Progression styles & disabled smart weights
        let benchHist = [
            WorkoutSession(
                title: "Bench",
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "barbell_bench_press",
                        exerciseName: "Barbell Bench Press",
                        sets: [WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 11)]
                    )
                ]
            )
        ]
        let disabled = AdaptiveWorkoutPlanner.suggestSmartWeight(for: bench, history: benchHist, gym: .commercialGym, targetRepMin: 8, targetRepMax: 12, enabled: false)
        #expect(disabled.recommendedWeightKg == 80)
        let aggressive = AdaptiveWorkoutPlanner.suggestSmartWeight(for: bench, history: benchHist, gym: .commercialGym, targetRepMin: 8, targetRepMax: 12, progressionStyle: .aggressive)
        #expect(aggressive.recommendedWeightKg > 80)

 // Suggestion cycling via offset
        let sug0 = AdaptiveWorkoutPlanner.suggestNextExercise(excluding: [], recovery: recovery, gym: .commercialGym, catalog: catalog, offset: 0)
        let sug1 = AdaptiveWorkoutPlanner.suggestNextExercise(excluding: [], recovery: recovery, gym: .commercialGym, catalog: catalog, offset: 1)
        #expect(sug0?.exercise.id != sug1?.exercise.id)
    }

    @Test("PlateCalculator honors custom plates and converts custom bar weights in lbs")
    func testPlateCalculatorCustomPlatesAndLbsBar() {
        let customKg = PlateCalculator.calculate(targetWeightKg: 60, barWeightKg: 20, unit: .kg, availablePlates: [10, 5, 2.5])
        #expect(customKg.platesPerSide == [10, 10])
        let customBarLbs = PlateCalculator.calculate(targetWeightKg: WeightUnit.lbs.toKilograms(100), barWeightKg: 15, unit: .lbs)
        #expect(customBarLbs.barWeightKg == 15)
        #expect(abs(customBarLbs.achievedWeightKg - WeightUnit.lbs.toKilograms(100)) < 1.5)
    }

    @Test("effectiveVolumeKg doubles dumbbell per-hand mode and stays 1x in combined mode")
    func testDumbbellEffectiveVolume() {
        let log = WorkoutExerciseLog(
            exerciseID: "dumbbell_bicep_curl",
            exerciseName: "Dumbbell Bicep Curl",
            sets: [WorkoutSetLog(setIndex: 1, weightKg: 12, reps: 10)]
        )
        #expect(log.effectiveVolumeKg(dumbbellMode: .perHand) == 240)
        #expect(log.effectiveVolumeKg(dumbbellMode: .combined) == 120)
    }

    @Test("Lossless XLSX export preserves HR zones, calories, effort, duration, and cardio-only sessions")
    func testLosslessXLSXExportRoundTrip() {
        let start = Date(timeIntervalSince1970: 1_754_940_000)
        let strength = WorkoutSession(
            title: "Upper Push",
            startedAt: start,
            endedAt: start.addingTimeInterval(3200),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "machine_chest_press",
                    exerciseName: "Machine Chest Press",
                    sets: [WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 12, restSeconds: 90, rpe: 8, durationSeconds: 35, distanceMeters: 0)]
                )
            ],
            activeCalories: 410,
            perceivedExertion: 8,
            heartRateZones: HeartRateZones(zone1Seconds: 60, zone2Seconds: 400, zone3Seconds: 1200, zone4Seconds: 300, zone5Seconds: 40)
        )
        let cardio = WorkoutSession(
            title: "Evening Walk",
            startedAt: start.addingTimeInterval(86400),
            endedAt: start.addingTimeInterval(86400 + 1800),
            exercises: [],
            activeCalories: 210
        )

        let data = OpenMotraExporter.exportXLSX(sessions: [strength, cardio], unit: .kg)
        let reimported = MotraCSVImporter.importXLSX(data, defaultUnit: .kg, catalog: ExerciseCatalog())
        #expect(reimported.sessions.count == 2)
        let reStrength = reimported.sessions.first(where: { $0.title == "Upper Push" })
        #expect(reStrength?.perceivedExertion == 8)
        #expect(reStrength?.activeCalories == 410)
        #expect(reStrength?.heartRateZones?.zone3Seconds == 1200)
        #expect(reimported.sessions.contains(where: { $0.title == "Evening Walk" && $0.isCardioOnly }))
    }

    @Test("Final convergence: codec Int/NSNumber coercion, compound helper, experience sets, 1-year text, calories & XLSX metadata")
    func testFinalConvergenceHelpers() throws {
 // WatchWireCodec coercion & default
        #expect(WatchWireCodec.rawLastAppliedIPhoneRevision([:]) == -1)
        #expect(WatchWireCodec.rawLastAppliedIPhoneRevision(["last_iphone_rev": NSNumber(value: 42)]) == 42)
        #expect(WatchWireCodec.rawLastAppliedIPhoneRevision(["last_iphone_rev": 99]) == 99)
        let reply = WatchWireCodec.makeReply(pingTimestamp: 1.5, liveStateData: nil, liveStateRevision: 10)
        #expect(reply["live_workout_state_json"] == nil)
        #expect(reply["pong_ts"] as? Double == 1.5)

 // Sync request flag
        let noTpl = WatchWireCodec.encodeSyncRequest(pingTimestamp: 1.0, lastAppliedIPhoneRevision: 5, requestsTemplates: false)
        #expect(WatchWireCodec.rawRequestsTemplates(noTpl) == false)

 // Compound helper & experience level scaling
        let catalog = ExerciseCatalog()
        let bench = try #require(catalog.exercise(id: "barbell_bench_press"))
        let curl = try #require(catalog.exercise(id: "dumbbell_bicep_curl"))
        #expect(bench.isCompound)
        #expect(!curl.isCompound)
        let recovery = RecoveryEngine.calculate(sessions: [], catalog: catalog)
        let beg = AdaptiveWorkoutPlanner.generateWorkout(goal: .push, recovery: recovery, catalog: catalog, experienceLevel: .beginner)
        let adv = AdaptiveWorkoutPlanner.generateWorkout(goal: .push, recovery: recovery, catalog: catalog, experienceLevel: .advanced)
        #expect((beg.exercises.first?.targetSets ?? 0) < (adv.exercises.first?.targetSets ?? 0))

 // 369-day relative text rollover
        let now = Date()
        let past = now.addingTimeInterval(-369 * 86400)
        let tpl = WorkoutTemplate(name: "Push Foundations", exercises: [TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press")])
        let oldSession = WorkoutSession(title: "Push Foundations", startedAt: past, exercises: [])
        #expect(AdaptiveWorkoutPlanner.lastHitRelativeText(for: tpl, history: [oldSession], now: now) == "Last hit 1 year ago")

 // Mifflin-St Jeor workout calorie estimate changes with profile
        let light = UserProfile(bodyWeightKg: 60, heightCm: 165, birthYear: 1980)
        let heavy = UserProfile(bodyWeightKg: 100, heightCm: 190, birthYear: 2000)
        #expect(WorkoutSession.estimateWorkoutCalories(durationSeconds: 3600, profile: heavy, now: now) >
                WorkoutSession.estimateWorkoutCalories(durationSeconds: 3600, profile: light, now: now))

 // XLSX lossless metadata round-trip (Note, Avg HR, Set Type, Auto Detected)
        let session = WorkoutSession(
            title: "Meta Check",
            startedAt: now.addingTimeInterval(-3600),
            endedAt: now,
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 8, setType: .warmup, detectedAutomatically: false),
                        WorkoutSetLog(setIndex: 2, weightKg: 80, reps: 8, setType: .working, detectedAutomatically: true),
                    ]
                )
            ],
            averageHeartRateBPM: 138,
            activeCalories: 320,
            notes: "Felt strong"
        )
        let xlsx = OpenMotraExporter.exportXLSX(sessions: [session], unit: .kg)
        let re = MotraCSVImporter.importXLSX(xlsx, defaultUnit: .kg, catalog: catalog)
        let reS = try #require(re.sessions.first)
        #expect(reS.notes == "Felt strong")
        #expect(reS.averageHeartRateBPM == 138)
        #expect(reS.exercises.first?.sets.first?.setType == .warmup)
        #expect(reS.exercises.first?.sets.first?.detectedAutomatically == false)
 // Verify OOXML .rels files are present inside ZIP
        #expect(xlsx.range(of: Data("_rels/.rels".utf8)) != nil)
        #expect(xlsx.range(of: Data("xl/_rels/workbook.xml.rels".utf8)) != nil)

 // Canonical dumbbell load formatting helpers
        #expect(WeightUnit.kg.formattedLoad(20, isPerHandDumbbell: true) == "20 kg ×2")
        #expect(WeightUnit.kg.formattedLoad(0, isPerHandDumbbell: true) == "0 kg")
        #expect(WeightUnit.lbs.unitSuffix(isPerHandDumbbell: true) == "LBS ×2")
        let dbCurl = try #require(catalog.exercise(id: "dumbbell_bicep_curl"))
        #expect(dbCurl.isPerHandDumbbell(mode: .perHand))
        #expect(!dbCurl.isPerHandDumbbell(mode: .combined))
        #expect(!bench.isPerHandDumbbell(mode: .perHand))

 // Independent "Auto Detected" XLSX column parsing without "Set Type"
        let autoOnlyRows: [[String]] = [
            ["Auto Check"],
            ["Workout Start", "2026-12-20 10:00:00"],
            ["Exercise", "Weight (kg)", "Reps", "Time", "Distance", "Rest", "Effort", "Muscles", "Notes", "Auto Detected"],
            ["Barbell Bench Press", "60", "8", "0", "0", "90", "", "", "", "false"],
        ]
        let autoOnlyXLSX = XLSXReader.createMinimalXLSX(rows: autoOnlyRows)
        let autoOnlyParsed = MotraCSVImporter.importXLSX(autoOnlyXLSX, defaultUnit: .kg, catalog: catalog)
        #expect(autoOnlyParsed.sessions.first?.exercises.first?.sets.first?.detectedAutomatically == false)
    }

    @Test("64-D neural embedding few-shot calibration, backward-compatible decode, and Motion Only mode")
    func testNeuralEmbeddingFewShotAndDetectionMode() throws {
 // 1. Legacy WorkoutPreferences JSON without detectionEngineMode defaults to .neuralAndMotion
        let legacyPrefData = Data(#"{"autoDetectEnabled":true}"#.utf8)
        let decodedPref = try JSONDecoder().decode(WorkoutPreferences.self, from: legacyPrefData)
        #expect(decodedPref.detectionEngineMode == .neuralAndMotion)

 // 2. Legacy KineticPrototype JSON without neuralEmbedding decodes cleanly
        let dummySig = MotionSignature(values: Array(repeating: 0.2, count: MotionSignature.dimension))
        let legacyProto = KineticPrototype(exerciseID: "legacy_lift", signature: dummySig)
        let protoJSON = try JSONEncoder().encode(legacyProto)
        let reProto = try JSONDecoder().decode(KineticPrototype.self, from: protoJSON)
        #expect(reProto.neuralEmbedding == nil)
        #expect(reProto.exerciseID == "legacy_lift")

 // 3. 64-D neural embedding few-shot calibration distinguishes two exercises with identical physics signatures
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("EmbTest-\(UUID().uuidString)")
        let profileURL = tmpDir.appendingPathComponent("profile.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let embA = (0..<64).map { $0 < 32 ? Float(1.0) : Float(0.0) }
        let embB = (0..<64).map { $0 >= 32 ? Float(1.0) : Float(0.0) }

        let profile = PersonalKineticProfile(storageURL: profileURL)
        profile.recordConfirmation(exerciseID: "custom_prime_row", signature: dummySig, neuralEmbedding: embA)
        profile.recordConfirmation(exerciseID: "custom_nautilus_pull", signature: dummySig, neuralEmbedding: embB)

        let reloaded = PersonalKineticProfile(storageURL: profileURL)
        let predA = reloaded.classify(signature: dummySig, neuralEmbedding: embA, topK: 2)
        let predB = reloaded.classify(signature: dummySig, neuralEmbedding: embB, topK: 2)
        #expect(predA.first?.exerciseID == "custom_prime_row")
        #expect(predB.first?.exerciseID == "custom_nautilus_pull")

 // 4. Motion Only mode bypasses CoreML and reports .dspOnly rep source
        let engine = KineticEngine(enableCoreML: true)
        engine.useNeuralModels = false
        let frames = SyntheticWorkoutGenerator.generateSet(
            .init(exerciseID: "barbell_bench_press", repCount: 6, repDurationSeconds: 1.9, leadInRestSeconds: 2.0, leadOutRestSeconds: 3.5)
        )
        var det: CompletedSetDetection?
        for f in frames {
            if let done = engine.process(frame: f).completedSet {
                det = done
            }
        }
        let found = try #require(det)
        #expect(found.repCountSource == .dspOnly)
        #expect(found.neuralRepCount == nil)
        #expect(found.neuralEmbedding == nil)
    }
}
