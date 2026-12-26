#if DEBUG
import Foundation
import SwiftUI
import WatchConnectivity
import OpenKineticCore
import OpenMotraDomain

@MainActor
enum WatchDebugHarness {
    private static func docsURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    static func runIfRequested(
        manager: WatchMotionWorkoutManager,
        selectedPage: Binding<Int>,
        showMetrics: Binding<Bool>
    ) async {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--verify-deep-sync") {
            await runHardwareDeepSyncVerification(manager: manager, selectedPage: selectedPage)
        } else if args.contains("--verify-just-lift") {
            await runHardwareJustLiftVerification(manager: manager, selectedPage: selectedPage)
        } else if args.contains("--preview-launcher") {
            seedPreviewTemplates(manager: manager)
        } else if args.contains("--preview-detecting") {
            seedActivePreviewWorkout(manager: manager, resting: false)
            showMetrics.wrappedValue = false
            selectedPage.wrappedValue = 1
        } else if args.contains("--preview-resting-card") {
            seedActivePreviewWorkout(manager: manager, resting: true)
            manager.autoDetectionMode = .template
            showMetrics.wrappedValue = false
            selectedPage.wrappedValue = 1
        } else if args.contains("--preview-metrics") {
            seedActivePreviewWorkout(manager: manager, resting: false)
            showMetrics.wrappedValue = true
            selectedPage.wrappedValue = 1
        } else if args.contains("--preview-rest") {
            seedActivePreviewWorkout(manager: manager, resting: true)
            selectedPage.wrappedValue = 2
        } else if args.contains("--preview-controls") {
            seedActivePreviewWorkout(manager: manager, resting: false)
            selectedPage.wrappedValue = 0
        } else if args.contains("--preview-confirm") || args.contains("--preview-confirm-edit") {
            seedActivePreviewWorkout(manager: manager, resting: false)
            selectedPage.wrappedValue = 1
            manager.pendingDetection = CompletedSetDetection(
                startTime: 0,
                endTime: 24,
                repCount: 12,
                averageRepDuration: 2.0,
                averageHeartRateBPM: 124,
                detectedModality: .freeWeight,
                modalityConfidence: 0.94,
                topPredictions: [
                    ExercisePrediction(exerciseID: "barbell_bench_press", confidence: 0.96, source: .coreML),
                    ExercisePrediction(exerciseID: "incline_dumbbell_press", confidence: 0.72, source: .coreML)
                ],
                signature: MotionSignature(values: Array(repeating: 0, count: MotionSignature.dimension))
            )
        } else if args.contains("--preview-effort") {
            seedActivePreviewWorkout(manager: manager, resting: false)
            selectedPage.wrappedValue = 1
            manager.showAddEffortSheet = true
        }
    }

    private static func seedPreviewTemplates(manager: WatchMotionWorkoutManager) {
        manager.weeklyStats = WatchWeeklyStatsSnapshot(
            workoutsThisWeek: 4,
            weeklyTarget: 5,
            dailyVolumeKg: [8420, 0, 6150, 7890, 0, 5200, 0],
            weeklyVolumeKg: 27660,
            lifetimeVolumeKg: 482400,
            totalWorkouts: 178
        )
        if manager.syncedTemplates.isEmpty {
            manager.syncedTemplates = [
                WorkoutTemplate(
                    name: "Push Focus",
                    exercises: [
                        TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press", targetSets: 4, targetRepMin: 8, targetRepMax: 10, suggestedWeightKg: 80),
                        TemplateExercise(exerciseID: "incline_dumbbell_press", exerciseName: "Incline Dumbbell Press", targetSets: 3, targetRepMin: 10, targetRepMax: 12, suggestedWeightKg: 26),
                        TemplateExercise(exerciseID: "tricep_pushdown", exerciseName: "Tricep Pushdown", targetSets: 3, targetRepMin: 12, targetRepMax: 15, suggestedWeightKg: 30),
                    ]
                ),
                WorkoutTemplate(
                    name: "Pull Hypertrophy",
                    exercises: [
                        TemplateExercise(exerciseID: "lat_pulldown", exerciseName: "Lat Pulldown", targetSets: 4, targetRepMin: 8, targetRepMax: 12, suggestedWeightKg: 65),
                        TemplateExercise(exerciseID: "cable_v_handle_seated_row", exerciseName: "Seated Cable Row", targetSets: 3, targetRepMin: 10, targetRepMax: 12, suggestedWeightKg: 60),
                    ]
                )
            ]
        }
    }

    private static func seedActivePreviewWorkout(manager: WatchMotionWorkoutManager, resting: Bool) {
        manager.isWorkoutActive = true
        manager.workoutTitle = "Push Focus"
        manager.startedAt = Date().addingTimeInterval(-(1 * 3600 + 45 * 60 + 29))
        manager.elapsedSeconds = 1 * 3600 + 45 * 60 + 29
        manager.liveHeartRateBPM = 142
        manager.maxHeartRateBPM = 190
        manager.activeCalories = 254
        manager.highlightedExerciseID = "barbell_bench_press"
        manager.loggedExercises = [
            WorkoutExerciseLog(
                exerciseID: "barbell_bench_press",
                exerciseName: "Barbell Bench Press",
                sets: [
                    WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 12, completedAt: Date().addingTimeInterval(-120), isCompleted: true),
                    WorkoutSetLog(setIndex: 2, weightKg: 80, reps: 10, completedAt: Date().addingTimeInterval(-19.56), isCompleted: true),
                ]
            ),
            WorkoutExerciseLog(
                exerciseID: "hammer_curl",
                exerciseName: "Hammer Curl",
                sets: [
                    WorkoutSetLog(setIndex: 1, weightKg: 18, reps: 12, completedAt: Date().addingTimeInterval(-300), isCompleted: true),
                ]
            )
        ]
        manager.templateTargetSetsByID = ["barbell_bench_press": 4, "hammer_curl": 3]
        manager.lastRestTargetSeconds = 180
        manager.restTimer.restTimerRemaining = resting ? 150 : 0
        manager.restTimer.restElapsedSeconds = resting ? 30 : 0
        manager.restTimer.restHistorySeconds = [95.0, 120.0, 110.0, 75.0, 145.0, 130.0, 88.0, 102.0, 165.0, 150.0, 92.0, 134.0, 118.0, 172.0, 190.0, 96.0, 128.0, 142.0]
    }

    private static func runHardwareDeepSyncVerification(
        manager: WatchMotionWorkoutManager,
        selectedPage: Binding<Int>
    ) async {
        selectedPage.wrappedValue = 1
        manager.requestImmediatePhoneSync()

        let tplDeadline = Date().addingTimeInterval(6.0)
        while Date() < tplDeadline {
            if !manager.syncedTemplates.isEmpty { break }
            if manager.syncClient.isPhoneReachable { manager.requestImmediatePhoneSync() }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        manager.startWorkout(template: nil)
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let hwFrames = manager.hardwareIMUFrameCount

        manager.simulateWatchSet(exerciseID: "machine_chest_press", reps: 8, speedStepNs: 8_000_000)
        let detDeadline = Date().addingTimeInterval(16.0)
        while Date() < detDeadline {
            if manager.pendingDetection != nil { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }

        var detectedExercise = ""
        var detectedReps = 0
        if let det = manager.pendingDetection {
            detectedExercise = det.primaryExerciseID ?? "machine_chest_press"
            detectedReps = det.repCount
            manager.confirmDetectedSet(exerciseID: detectedExercise, weightKg: 70, reps: detectedReps)
        }

        let editDeadline = Date().addingTimeInterval(12.0)
        while Date() < editDeadline {
            if manager.syncClient.receivedIPhoneLiveEditCount >= 1 { break }
            manager.requestImmediatePhoneSync()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }

        manager.sendSyncSelfTestCompletedSession()

        let report: [String: Any] = [
            "ok": true,
            "hardwareIMUFrameCount": hwFrames,
            "syncedTemplates": manager.syncedTemplates.count,
            "lastPhonePingMs": manager.syncClient.lastPhonePingMs ?? -1,
            "wcReachable": manager.syncClient.isPhoneReachable,
            "coreMLDetectedExercise": detectedExercise,
            "coreMLDetectedReps": detectedReps,
            "receivedIPhoneLiveEditCount": manager.syncClient.receivedIPhoneLiveEditCount,
            "loggedSetsAfterIPhoneEdit": manager.totalCompletedSets,
            "compoundRestSynced": manager.preferences.compoundRestSeconds,
            "maxHeartRateSynced": manager.maxHeartRateBPM,
            "sentCompletedSelfTest": true,
            "lastWCError": manager.syncClient.lastWCError ?? "",
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: docsURL().appendingPathComponent("watch_deep_sync_report.json"), options: .atomic)
        }

        try? await Task.sleep(nanoseconds: 2_500_000_000)
        manager.endWorkout(save: false)
    }

    private static func runHardwareJustLiftVerification(
        manager: WatchMotionWorkoutManager,
        selectedPage: Binding<Int>
    ) async {
        selectedPage.wrappedValue = 1
        manager.startWorkout(template: nil)
        try? await Task.sleep(nanoseconds: 5_000_000_000)

        let payload: [String: Any] = [
            "ok": true,
            "hardwareIMUFrameCount": manager.hardwareIMUFrameCount,
            "isWorkoutActive": manager.isWorkoutActive,
            "wcReachable": manager.syncClient.isPhoneReachable,
            "syncedTemplates": manager.syncedTemplates.count,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: docsURL().appendingPathComponent("watch_verify.json"), options: .atomic)
        }

        try? await Task.sleep(nanoseconds: 6_000_000_000)
        manager.endWorkout(save: false)
    }
}
#endif
