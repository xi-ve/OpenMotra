import Foundation
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

extension WatchMotionWorkoutManager {

 // MARK: - Shared Pure Sync Reconciliation

    func applyPhoneLiveState(_ state: WatchLiveWorkoutState) -> Bool {
        let localContext = LocalWorkoutSyncContext(
            isWorkoutActive: isWorkoutActive,
            workoutID: isWorkoutActive ? workoutID : nil,
            startedAt: startedAt,
            totalCompletedSets: totalCompletedSets,
            isUnreconciledRemotePlaceholder: isUnreconciledRemotePlaceholder,
            terminatedWorkoutDates: syncClient.terminatedWorkoutDates
        )
        let action = WorkoutSyncReconciler.reconcile(
            local: localContext,
            incoming: state,
            allowAutoStartFromRemote: true
        )

        switch action {
        case .ignore:
 // Do NOT burn lastAppliedIPhoneRevision when ignoring a different ongoing workout
 // (e.g., replacement W2 arriving via applicationContext before W1 .discarded arrives).
            if isWorkoutActive && state.lifecycleStatus.isOngoing && state.workoutID != workoutID {
                return false
            }
            return true

        case .terminate(_, let save, let rpe):
            endWorkout(save: save, perceivedExertion: rpe, initiatedByPhone: true)
 // Re-check applicationContext immediately in case a replacement workout W2 is waiting.
            Task { @MainActor [weak self] in
                self?.syncClient.recheckReceivedApplicationContext()
            }
            return true

        case .startRemote(let incoming):
            startWorkout(source: .remoteSnapshot(incoming))
            return true

        case .adoptRemoteWorkoutID(let incoming):
            workoutID = incoming.workoutID
            isUnreconciledRemotePlaceholder = false
            applyOngoingPhoneState(incoming)
            pushLiveStateToPhone(force: true)
            return true

        case .updateActive(let incoming):
            applyOngoingPhoneState(incoming)
            return true
        }
    }

    private func applyOngoingPhoneState(_ state: WatchLiveWorkoutState) {
        workoutTitle = state.workoutTitle
        if !state.targetSetsByID.isEmpty {
            templateTargetSetsByID = state.targetSetsByID
        }
        deletedSetIDs.formUnion(state.deletedSetIDs)
        deletedExerciseLogIDs.formUnion(state.deletedExerciseLogIDs)
        loggedExercises = WatchLiveWorkoutState.mergedExercises(
            local: loggedExercises,
            remote: state.loggedExercises,
            deletedSetIDs: deletedSetIDs,
            deletedExerciseLogIDs: deletedExerciseLogIDs,
            preferRemoteValues: true
        )
        templateExerciseIDs = loggedExercises.map(\.exerciseID)

 // UI highlight ONLY: never lock CoreML from iPhone's expanded exercise card!
        if let exID = state.activeExerciseID {
            highlightedExerciseID = exID
        }
        if state.autoDetectionMode != autoDetectionMode {
            setAutoDetectionMode(state.autoDetectionMode, pushToPhone: false)
        } else if autoDetectionMode == .template {
            kineticEngine.templateCandidateExerciseIDs = templateExerciseIDs.isEmpty ? nil : templateExerciseIDs
        }
        if let explicitLock = state.lockedExerciseID {
            lockedExerciseID = explicitLock
            kineticEngine.lockedExerciseID = explicitLock
        }

        if state.isPaused != isPaused {
            if state.isPaused { pauseWorkout(pushToPhone: false) } else { resumeWorkout(pushToPhone: false) }
        }
        if state.restTimerRemaining > 0 && abs(state.restTimerRemaining - restTimer.restTimerRemaining) >= 3 {
            startRestTimer(seconds: state.restTimerRemaining, pushToPhone: false)
        } else if state.restTimerRemaining == 0 && restTimer.restTimerRemaining > 0 {
            stopRestTimer(recordHistory: false, pushToPhone: false)
        }
        refreshWatchContextPrior()
    }

    func pushLiveStateToPhone(
        force: Bool,
        isLifecycleTransition: Bool = false,
        overrideStatus: WorkoutSyncLifecycleStatus? = nil,
        overridePerceivedExertion: Int? = nil
    ) {
        if !force && !isLifecycleTransition && Date().timeIntervalSince(lastLivePushAt) < 1.0 { return }
        lastLivePushAt = Date()
        lastLiveRevision = WatchWireCodec.nextRevision(after: lastLiveRevision)

        let (phaseKind, activeReps) = LiveWorkoutPhaseKind.from(livePhase)
        let status: WorkoutSyncLifecycleStatus = overrideStatus ?? (isWorkoutActive ? (isPaused ? .paused : .active) : .discarded)

        let snapshot = WatchLiveWorkoutState(
            workoutID: workoutID,
            revision: lastLiveRevision,
            lifecycleStatus: status,
            autoDetectionMode: autoDetectionMode,
            workoutTitle: workoutTitle,
            startedAt: startedAt,
            elapsedSeconds: elapsedSeconds(at: Date()),
            phaseKind: phaseKind,
            activeReps: activeReps,
            signalEnergy: liveSignalEnergy,
            heartRateBPM: liveHeartRateBPM > 0 ? liveHeartRateBPM : nil,
            activeCalories: activeCalories,
            activeExerciseID: activeExerciseID,
            lockedExerciseID: lockedExerciseID,
            targetSetsByID: templateTargetSetsByID,
            perceivedExertion: overridePerceivedExertion,
            deletedSetIDs: deletedSetIDs,
            deletedExerciseLogIDs: deletedExerciseLogIDs,
            restTimerRemaining: restTimer.restTimerRemaining,
            loggedExercises: loggedExercises,
            sender: .watch,
            updatedAt: Date()
        )
        syncClient.publishLiveState(
            snapshot,
            isLifecycleTransition: isLifecycleTransition,
            forceContext: force,
            needsTemplates: syncedTemplates.isEmpty
        )
    }

 // MARK: - Debug Simulation Helpers

    #if DEBUG
    public func simulateWatchSet(exerciseID: String = "machine_chest_press", reps: Int = 8, speedStepNs: UInt64 = 10_000_000) {
        simTask?.cancel()
        kineticEngine.reset()
        kineticEngine.lockedExerciseID = nil
        kineticEngine.templateCandidateExerciseIDs = nil
        isSimulatingSet = true

        let frames = SyntheticWorkoutGenerator.generateSet(
            .init(
                exerciseID: exerciseID,
                repCount: reps,
                repDurationSeconds: 1.8,
                leadInRestSeconds: 0.5,
                leadOutRestSeconds: 3.6,
                placement: imuPipeline.placement
            )
        )

        simTask = Task { [weak self] in
            guard let self else { return }
            for frame in frames {
                if Task.isCancelled { break }
                self.handleIncomingFrame(frame, fromHardware: false)
                try? await Task.sleep(nanoseconds: speedStepNs)
            }
            self.isSimulatingSet = false
        }
    }

    public func sendSyncSelfTestCompletedSession() {
        let now = Date()
        let exercises = loggedExercises.filter { !$0.sets.isEmpty }
        let completed = WorkoutSession(
            title: "__openmotra_sync_selftest__",
            startedAt: startedAt ?? now,
            endedAt: now,
            exercises: exercises,
            averageHeartRateBPM: liveHeartRateBPM > 0 ? liveHeartRateBPM : nil,
            activeCalories: activeCalories > 0 ? activeCalories : nil,
            sourceWearable: "Apple Watch"
        )
        syncClient.transferCompletedSession(completed)
    }
    #endif
}
