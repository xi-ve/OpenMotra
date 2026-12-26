import Foundation
import Testing
@testable import OpenKineticCore
@testable import OpenMotraDomain

@Suite("Phone-Watch Unified Sync & Reconciler")
struct WatchSyncReconcilerTests {

    @Test("Delayed discard/finish for old workout W1 never kills newly started workout W2")
    func delayedTerminationNeverKillsNewWorkout() {
        let w1 = UUID()
        let w2 = UUID()
        let now = Date()

        let local = LocalWorkoutSyncContext(
            isWorkoutActive: true,
            workoutID: w2,
            startedAt: now.addingTimeInterval(-10),
            totalCompletedSets: 0,
            isUnreconciledRemotePlaceholder: false,
            terminatedWorkoutDates: [w1: now.addingTimeInterval(-12)]
        )

        let lateDiscardW1 = WatchLiveWorkoutState(
            workoutID: w1,
            revision: 100,
            lifecycleStatus: .discarded,
            sender: .iphone,
            updatedAt: now.addingTimeInterval(-11)
        )
        let lateFinishW1 = WatchLiveWorkoutState(
            workoutID: w1,
            revision: 101,
            lifecycleStatus: .finished,
            perceivedExertion: 8,
            sender: .iphone,
            updatedAt: now.addingTimeInterval(-11)
        )

        #expect(WorkoutSyncReconciler.reconcile(local: local, incoming: lateDiscardW1, allowAutoStartFromRemote: true, now: now) == .ignore)
        #expect(WorkoutSyncReconciler.reconcile(local: local, incoming: lateFinishW1, allowAutoStartFromRemote: true, now: now) == .ignore)
    }

    @Test("Terminated-workout tombstone blocks stale active heartbeat/reply resurrection")
    func tombstonePreventsZombieResurrection() {
        let w1 = UUID()
        let now = Date()

        let localIdleAfterEnd = LocalWorkoutSyncContext(
            isWorkoutActive: false,
            workoutID: nil,
            startedAt: nil,
            totalCompletedSets: 0,
            isUnreconciledRemotePlaceholder: false,
            terminatedWorkoutDates: [w1: now.addingTimeInterval(-5)]
        )
        let staleActiveReply = WatchLiveWorkoutState(
            workoutID: w1,
            revision: 200,
            lifecycleStatus: .active,
            workoutTitle: "Upper Body",
            startedAt: now.addingTimeInterval(-1800),
            sender: .iphone,
            updatedAt: now.addingTimeInterval(-2)
        )

        #expect(WorkoutSyncReconciler.reconcile(local: localIdleAfterEnd, incoming: staleActiveReply, allowAutoStartFromRemote: true, now: now) == .ignore)
    }

    @Test("Unreconciled remote HKWorkoutConfiguration placeholder adopts iPhone workoutID")
    func remotePlaceholderAdoptsAuthoritativeID() {
        let placeholderID = UUID()
        let phoneWorkoutID = UUID()
        let now = Date()

        let localPlaceholder = LocalWorkoutSyncContext(
            isWorkoutActive: true,
            workoutID: placeholderID,
            startedAt: now.addingTimeInterval(-3),
            totalCompletedSets: 0,
            isUnreconciledRemotePlaceholder: true
        )
        let incomingPhoneStart = WatchLiveWorkoutState(
            workoutID: phoneWorkoutID,
            revision: 300,
            lifecycleStatus: .active,
            autoDetectionMode: .template,
            workoutTitle: "Push Day",
            startedAt: now.addingTimeInterval(-4),
            activeExerciseID: "machine_chest_press",
            lockedExerciseID: nil,
            targetSetsByID: ["machine_chest_press": 4],
            sender: .iphone,
            updatedAt: now
        )

        let action = WorkoutSyncReconciler.reconcile(
            local: localPlaceholder,
            incoming: incomingPhoneStart,
            allowAutoStartFromRemote: true,
            now: now
        )
        #expect(action == .adoptRemoteWorkoutID(incomingPhoneStart))
    }

    @Test("Matching workoutID reconciles pause, resume, finishSave with RPE, and discard")
    func matchingWorkoutIDLifecycleTransitions() {
        let w1 = UUID()
        let now = Date()
        let local = LocalWorkoutSyncContext(
            isWorkoutActive: true,
            workoutID: w1,
            startedAt: now.addingTimeInterval(-300),
            totalCompletedSets: 3,
            isUnreconciledRemotePlaceholder: false
        )

        let paused = WatchLiveWorkoutState(workoutID: w1, revision: 10, lifecycleStatus: .paused, sender: .watch, updatedAt: now)
        let finished = WatchLiveWorkoutState(workoutID: w1, revision: 11, lifecycleStatus: .finished, perceivedExertion: 9, sender: .iphone, updatedAt: now)
        let discarded = WatchLiveWorkoutState(workoutID: w1, revision: 12, lifecycleStatus: .discarded, sender: .iphone, updatedAt: now)

        #expect(WorkoutSyncReconciler.reconcile(local: local, incoming: paused, allowAutoStartFromRemote: false, now: now) == .updateActive(paused))
        #expect(WorkoutSyncReconciler.reconcile(local: local, incoming: finished, allowAutoStartFromRemote: true, now: now) == .terminate(workoutID: w1, save: true, perceivedExertion: 9))
        #expect(WorkoutSyncReconciler.reconcile(local: local, incoming: discarded, allowAutoStartFromRemote: true, now: now) == .terminate(workoutID: w1, save: false, perceivedExertion: nil))
    }

    @Test("Stale ongoing remote snapshot older than 10 minutes does not auto-start idle Watch")
    func staleOngoingSnapshotIgnoredWhenIdle() {
        let now = Date()
        let localIdle = LocalWorkoutSyncContext(isWorkoutActive: false, workoutID: nil)
        let stale = WatchLiveWorkoutState(
            workoutID: UUID(),
            revision: 1,
            lifecycleStatus: .active,
            sender: .iphone,
            updatedAt: now.addingTimeInterval(-15 * 60)
        )
        #expect(WorkoutSyncReconciler.reconcile(local: localIdle, incoming: stale, allowAutoStartFromRemote: true, now: now) == .ignore)
    }

    @Test("mergedExercises respects deletedSetIDs and deletedExerciseLogIDs and allows re-adding a deleted exercise")
    func mergedExercisesRespectsDeletionTombstonesAndReAdd() {
        let keptSet = WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 10, isCompleted: true)
        let deletedSet = WorkoutSetLog(setIndex: 2, weightKg: 60, reps: 8, isCompleted: true)
        let bench = WorkoutExerciseLog(exerciseID: "barbell_bench_press", exerciseName: "Bench Press", sets: [keptSet, deletedSet], notes: "Pause at chest")
        let removedEx = WorkoutExerciseLog(exerciseID: "lat_pulldown", exerciseName: "Lat Pulldown", sets: [WorkoutSetLog(setIndex: 1, weightKg: 50, reps: 12, isCompleted: false)])

 // Peer heartbeat still contains both deletedSet and removedEx
        let merged = WatchLiveWorkoutState.mergedExercises(
            local: [bench],
            remote: [bench, removedEx],
            deletedSetIDs: [deletedSet.id],
            deletedExerciseLogIDs: [removedEx.id],
            preferRemoteValues: true
        )
        #expect(merged.count == 1)
        #expect(merged[0].exerciseID == "barbell_bench_press")
        #expect(merged[0].notes == "Pause at chest")
        #expect(merged[0].sets.map(\.id) == [keptSet.id])
        #expect(merged[0].sets.map(\.setIndex) == [1])

 // Re-adding a fresh instance of lat_pulldown later in the same workout is NOT poisoned by removedEx.id tombstone!
        let reAddedPulldown = WorkoutExerciseLog(
            id: UUID(),
            exerciseID: "lat_pulldown",
            exerciseName: "Lat Pulldown",
            sets: [WorkoutSetLog(setIndex: 1, weightKg: 55, reps: 10, isCompleted: true)]
        )
        let afterReAdd = WatchLiveWorkoutState.mergedExercises(
            local: [bench, reAddedPulldown],
            remote: [bench, removedEx],
            deletedSetIDs: [deletedSet.id],
            deletedExerciseLogIDs: [removedEx.id],
            preferRemoteValues: true
        )
        #expect(afterReAdd.count == 2)
        #expect(afterReAdd.contains(where: { $0.id == reAddedPulldown.id && $0.sets.first?.weightKg == 55 }))
        #expect(!afterReAdd.contains(where: { $0.id == removedEx.id }))

 // Tombstones also apply when remote is empty (removing local last exercise)
        let cleared = WatchLiveWorkoutState.mergedExercises(
            local: [removedEx],
            remote: [],
            deletedSetIDs: [],
            deletedExerciseLogIDs: [removedEx.id]
        )
        #expect(cleared.isEmpty)
    }

    @Test("Behind-iPhone merge (preferRemoteValues: false) preserves iPhone edits while adopting new Watch sets")
    func behindIPhoneMergePreservesLocalEdits() {
        let sharedSetID = UUID()
        let iphoneEdited = WorkoutSetLog(id: sharedSetID, setIndex: 1, weightKg: 82.5, reps: 8, isCompleted: true)
        let watchStale = WorkoutSetLog(id: sharedSetID, setIndex: 1, weightKg: 80.0, reps: 8, isCompleted: true)
        let watchNewSet = WorkoutSetLog(setIndex: 2, weightKg: 80.0, reps: 9, detectedAutomatically: true, isCompleted: true)

        let local = [WorkoutExerciseLog(exerciseID: "barbell_bench_press", exerciseName: "Bench Press", sets: [iphoneEdited])]
        let remote = [WorkoutExerciseLog(exerciseID: "barbell_bench_press", exerciseName: "Bench Press", sets: [watchStale, watchNewSet])]

        let merged = WatchLiveWorkoutState.mergedExercises(local: local, remote: remote, preferRemoteValues: false)
        #expect(merged[0].sets.count == 2)
        #expect(merged[0].sets[0].weightKg == 82.5)
        #expect(merged[0].sets[1].id == watchNewSet.id)
    }

    @Test("Out-of-order replacement flow: W2 active before W1 discarded transitions cleanly without wedging")
    func outOfOrderReplacementFlowTransitionsCleanly() {
        let w1 = UUID()
        let w2 = UUID()
        let now = Date()

        let w2Active = WatchLiveWorkoutState(workoutID: w2, revision: 201, lifecycleStatus: .active, workoutTitle: "Legs", sender: .iphone, updatedAt: now)
        let w1Discarded = WatchLiveWorkoutState(workoutID: w1, revision: 200, lifecycleStatus: .discarded, sender: .iphone, updatedAt: now)

 // Step 1: Watch is still running W1 when W2 arrives first via applicationContext -> .ignore (revision not burned)
        let localW1 = LocalWorkoutSyncContext(isWorkoutActive: true, workoutID: w1, startedAt: now.addingTimeInterval(-300), totalCompletedSets: 2)
        #expect(WorkoutSyncReconciler.reconcile(local: localW1, incoming: w2Active, allowAutoStartFromRemote: true, now: now) == .ignore)

 // Step 2: W1 .discarded (lower rev 200) bypasses scalar revision gate -> .terminate(W1)
        #expect(WorkoutSyncReconciler.reconcile(local: localW1, incoming: w1Discarded, allowAutoStartFromRemote: true, now: now) == .terminate(workoutID: w1, save: false, perceivedExertion: nil))

 // Step 3: Watch is now idle with W1 tombstoned; rechecking applicationContext starts W2 cleanly!
        let localIdle = LocalWorkoutSyncContext(isWorkoutActive: false, workoutID: nil, terminatedWorkoutDates: [w1: now])
        #expect(WorkoutSyncReconciler.reconcile(local: localIdle, incoming: w2Active, allowAutoStartFromRemote: true, now: now) == .startRemote(w2Active))
    }

    @Test("mergedExercises replaces open planned slot with completed set and preserves warmup/notes/superset")
    func mergedExercisesOpenSlotReplacementAndMetadata() {
        let superset = UUID()
        let warmup = WorkoutSetLog(setIndex: 1, weightKg: 20, reps: 12, setType: .warmup, isCompleted: true)
        let planned1 = WorkoutSetLog(setIndex: 2, weightKg: 60, reps: 10, setType: .working, isCompleted: false)
        let planned2 = WorkoutSetLog(setIndex: 3, weightKg: 60, reps: 10, setType: .working, isCompleted: false)
        let localEx = WorkoutExerciseLog(
            exerciseID: "machine_chest_press",
            exerciseName: "Machine Chest Press",
            sets: [warmup, planned1, planned2],
            notes: "Seat height 4",
            supersetGroupID: superset
        )

        let watchDetected = WorkoutSetLog(setIndex: 1, weightKg: 65, reps: 9, setType: .working, detectedAutomatically: true, isCompleted: true)
        let remoteEx = WorkoutExerciseLog(
            exerciseID: "machine_chest_press",
            exerciseName: "Machine Chest Press",
            sets: [watchDetected]
        )

        let merged = WatchLiveWorkoutState.mergedExercises(local: [localEx], remote: [remoteEx], preferRemoteValues: true)
        #expect(merged.count == 1)
        #expect(merged[0].notes == "Seat height 4")
        #expect(merged[0].supersetGroupID == superset)
        #expect(merged[0].sets.count == 3)
        #expect(merged[0].sets[0].setType == .warmup)
        #expect(merged[0].sets[1].id == watchDetected.id)
        #expect(merged[0].sets[1].weightKg == 65)
        #expect(merged[0].sets[1].isCompleted == true)
        #expect(merged[0].sets[2].id == planned2.id)
        #expect(merged[0].sets[2].isCompleted == false)
        #expect(merged[0].sets.map(\.setIndex) == [1, 2, 3])
    }

    @Test("WatchLiveWorkoutState codec round-trips unified fields and decodes legacy isActive JSON")
    func wireCodecRoundTripAndLegacyDecoding() throws {
        let delSet = UUID()
        let delExLog = UUID()
        let state = WatchLiveWorkoutState(
            workoutID: UUID(),
            revision: 42_000,
            lifecycleStatus: .paused,
            autoDetectionMode: .template,
            workoutTitle: "Pull Day",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            elapsedSeconds: 420,
            phaseKind: .resting,
            activeReps: 0,
            heartRateBPM: 132,
            activeCalories: 95,
            activeExerciseID: "preacher_curl",
            lockedExerciseID: nil,
            targetSetsByID: ["preacher_curl": 3],
            perceivedExertion: nil,
            deletedSetIDs: [delSet],
            deletedExerciseLogIDs: [delExLog],
            restTimerRemaining: 45,
            sender: .iphone,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_420)
        )

        let data = try #require(WatchWireCodec.encodeLiveStateData(state))
        let payload = WatchWireCodec.encodeLiveStatePayload(data: data, revision: state.revision, lastAppliedIPhoneRevision: 41_999)
        let decodedEnv = WatchWireCodec.decode(payload)
        let decoded = try #require(decodedEnv.liveState)

        #expect(decoded.workoutID == state.workoutID)
        #expect(decoded.lifecycleStatus == .paused)
        #expect(decoded.isActive == true)
        #expect(decoded.isPaused == true)
        #expect(decoded.activeExerciseID == "preacher_curl")
        #expect(decoded.lockedExerciseID == nil)
        #expect(decoded.targetSetsByID["preacher_curl"] == 3)
        #expect(decoded.deletedSetIDs == [delSet])
        #expect(decoded.deletedExerciseLogIDs == [delExLog])
        #expect(decodedEnv.lastAppliedIPhoneRevision == 41_999)

 // Legacy payload without lifecycleStatus decodes cleanly
        let legacyJSON = #"{"isActive":true,"isPaused":true,"workoutTitle":"Legacy"}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(WatchLiveWorkoutState.self, from: legacyJSON)
        #expect(legacyDecoded.lifecycleStatus == .paused)
        #expect(legacyDecoded.isActive == true)
        #expect(legacyDecoded.isPaused == true)
    }

    @Test("Shared domain helpers: template expansion, clock formatting, phase mapping, and Watch popular IDs")
    func sharedDomainHelpersAndCatalogIDs() {
        let tpl = WorkoutTemplate(
            name: "Arms",
            exercises: [
                TemplateExercise(exerciseID: "preacher_curl", exerciseName: "Preacher Curl", targetSets: 3, targetRepMin: 8, targetRepMax: 12, suggestedWeightKg: 30, restSeconds: 75)
            ]
        )
        let logs = tpl.makeInitialExerciseLogs()
        #expect(logs.count == 1)
        #expect(logs[0].sets.count == 3)
        #expect(logs[0].sets.map(\.setIndex) == [1, 2, 3])
        #expect(logs[0].sets.allSatisfy { !$0.isCompleted && $0.weightKg == 30 && $0.reps == 12 })

        #expect(HeartRateZones.formatClock(65) == "01:05")
        #expect(HeartRateZones.formatClock(65, alwaysShowHours: true) == "00:01:05")
        #expect(HeartRateZones.formatClock(3665) == "1:01:05")

        let activeMapped = LiveWorkoutPhaseKind.from(.activeSet(liveRepCount: 7, elapsedSeconds: 12, liveCadenceHz: 0.6))
        #expect(activeMapped.kind == .active && activeMapped.activeReps == 7)

 // Every Watch quick-add popular ID must exist verbatim in exercises.json
        let watchPopularIDs = [
            "machine_tricep_press", "preacher_curl", "cable_v_handle_seated_row",
            "machine_chest_press", "lat_pulldown", "dumbbell_bicep_curl",
            "barbell_bench_press", "barbell_back_squat"
        ]
        for id in watchPopularIDs {
            #expect(ExerciseCatalog.shared.exercise(id: id) != nil, "Missing Watch popular ID in catalog: \(id)")
        }
    }
}
