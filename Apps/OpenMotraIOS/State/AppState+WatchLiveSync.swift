import Foundation
import UIKit
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

/// WatchConnectivity live workout mirroring & reconciliation for `OpenMotraAppState`.
extension OpenMotraAppState {

    public func attachToLiveWatchWorkout() {
        guard let watchState = watchSync.watchLiveState, watchState.isActive else { return }
        resetLocalWorkoutSessionState()
        let started = watchState.startedAt ?? Date()
        activeWorkout = WorkoutSession(
            id: watchState.workoutID,
            title: watchState.workoutTitle,
            startedAt: started,
            gymProfileID: activeGym.id,
            exercises: watchState.loggedExercises,
            averageHeartRateBPM: watchState.heartRateBPM,
            activeCalories: watchState.activeCalories > 0 ? watchState.activeCalories : nil,
            sourceWearable: "Apple Watch"
        )
        activeWorkoutElapsedSeconds = watchState.elapsedSeconds
        pausedAccumulatedSeconds = max(0, watchState.updatedAt.timeIntervalSince(started) - watchState.elapsedSeconds)
        isActiveWorkoutPaused = watchState.isPaused
        pauseStartedAt = watchState.isPaused ? watchState.updatedAt : nil
        activeAutoDetectionMode = watchState.autoDetectionMode
        activeWorkoutDeletedSetIDs = watchState.deletedSetIDs
        activeWorkoutDeletedExerciseLogIDs = watchState.deletedExerciseLogIDs
        expandedExerciseID = watchState.activeExerciseID ?? watchState.loggedExercises.last?.exerciseID
        lastAppliedWatchRevision = watchState.revision
        UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake
        startWorkoutClock()
        isWorkoutSheetPresented = true
        refreshKineticContext()
        syncHeadphoneMotionState()
    }

    private func syncPauseStateFromRemote(isPaused remotePaused: Bool) {
        guard remotePaused != isActiveWorkoutPaused else { return }
        if remotePaused {
            isActiveWorkoutPaused = true
            pauseStartedAt = Date()
        } else {
            if let pStart = pauseStartedAt {
                pausedAccumulatedSeconds += max(0, Date().timeIntervalSince(pStart))
            }
            pauseStartedAt = nil
            isActiveWorkoutPaused = false
        }
    }

    func applyWatchLiveState(_ state: WatchLiveWorkoutState, watchIsBehindIPhone: Bool = false) {
 // Terminal Watch snapshots always bypass the scalar revision gate so out-of-order
 // replacement flows can never leave iPhone stuck in a discarded workout.
        if !state.lifecycleStatus.isTerminated && state.revision > 0 && state.revision <= lastAppliedWatchRevision {
            return
        }

        if let hr = state.heartRateBPM {
            liveHeartRateBPM = hr
            recordActiveHRSample(hr)
        }
        liveSignalEnergy = state.signalEnergy

        let localContext = LocalWorkoutSyncContext(
            isWorkoutActive: activeWorkout != nil,
            workoutID: activeWorkout?.id,
            startedAt: activeWorkout?.startedAt,
            totalCompletedSets: activeWorkout?.totalSets ?? 0,
            isUnreconciledRemotePlaceholder: false,
            terminatedWorkoutDates: watchSync.terminatedWorkoutDates
        )
        let action = WorkoutSyncReconciler.reconcile(
            local: localContext,
            incoming: state,
            allowAutoStartFromRemote: false,
            allowAdoptWhenIdleSets: true
        )

        switch action {
        case .ignore:
            if state.lifecycleStatus.isTerminated {
                livePhase = .idle
            }
            return

        case .terminate:
            if state.revision > lastAppliedWatchRevision { lastAppliedWatchRevision = state.revision }
            resetLocalWorkoutSessionState()
            return

        case .startRemote:
            return

        case .adoptRemoteWorkoutID(let incoming), .updateActive(let incoming):
            if !watchIsBehindIPhone && incoming.revision > lastAppliedWatchRevision {
                lastAppliedWatchRevision = incoming.revision
            }
            let adopting = {
                if case .adoptRemoteWorkoutID = action { return true }
                return false
            }()

            switch incoming.phaseKind {
            case .active:
                livePhase = .activeSet(liveRepCount: incoming.activeReps, elapsedSeconds: incoming.elapsedSeconds, liveCadenceHz: incoming.signalEnergy)
            case .resting:
                livePhase = .resting(restSeconds: TimeInterval(incoming.restTimerRemaining))
            case .idle:
                livePhase = .idle
            }

            if !watchIsBehindIPhone {
                syncPauseStateFromRemote(isPaused: incoming.isPaused)
                activeAutoDetectionMode = incoming.autoDetectionMode
                if incoming.restTimerRemaining == 0 && restTimerRemaining > 0 {
                    stopRestTimer(pushToWatch: false)
                } else if incoming.restTimerRemaining > 0 && abs(incoming.restTimerRemaining - restTimerRemaining) >= 3 {
                    startRestTimer(seconds: incoming.restTimerRemaining, pushToWatch: false)
                }
            }

            activeWorkoutDeletedSetIDs.formUnion(incoming.deletedSetIDs)
            activeWorkoutDeletedExerciseLogIDs.formUnion(incoming.deletedExerciseLogIDs)
            let deletedSets = activeWorkoutDeletedSetIDs
            let deletedExerciseLogs = activeWorkoutDeletedExerciseLogIDs

            mutateActiveWorkout(pushToWatch: false) { workout in
                let merged = WatchLiveWorkoutState.mergedExercises(
                    local: workout.exercises,
                    remote: incoming.loggedExercises,
                    deletedSetIDs: deletedSets,
                    deletedExerciseLogIDs: deletedExerciseLogs,
                    preferRemoteValues: !watchIsBehindIPhone
                )
                if adopting {
                    workout = WorkoutSession(
                        id: incoming.workoutID,
                        title: workout.title,
                        startedAt: incoming.startedAt ?? workout.startedAt,
                        gymProfileID: workout.gymProfileID,
                        exercises: merged,
                        averageHeartRateBPM: incoming.heartRateBPM ?? workout.averageHeartRateBPM,
                        activeCalories: incoming.activeCalories > 0 ? incoming.activeCalories : workout.activeCalories,
                        sourceWearable: "Apple Watch"
                    )
                } else {
                    workout.exercises = merged
                    if let hr = incoming.heartRateBPM { workout.averageHeartRateBPM = hr }
                    if incoming.activeCalories > 0 { workout.activeCalories = incoming.activeCalories }
                    if workout.sourceWearable == "iPhone" { workout.sourceWearable = "Apple Watch" }
                }
            }

            if expandedExerciseID == nil, let exID = incoming.activeExerciseID {
                expandedExerciseID = exID
            }
        }
    }

    func buildCurrentIPhoneLiveState(for workout: WorkoutSession) -> WatchLiveWorkoutState {
        let exID = expandedExerciseID ?? workout.exercises.last?.exerciseID
        let (phaseKind, activeReps) = LiveWorkoutPhaseKind.from(livePhase)
        return WatchLiveWorkoutState(
            workoutID: workout.id,
            lifecycleStatus: isActiveWorkoutPaused ? .paused : .active,
            autoDetectionMode: activeAutoDetectionMode,
            workoutTitle: workout.title,
            startedAt: workout.startedAt,
            elapsedSeconds: activeWorkoutElapsedSeconds,
            phaseKind: phaseKind,
            activeReps: activeReps,
            signalEnergy: liveSignalEnergy,
            heartRateBPM: liveHeartRateBPM ?? bleScanner.liveHeartRateBPM,
            activeCalories: workout.activeCalories ?? 0,
            activeExerciseID: exID,
            lockedExerciseID: nil,
            targetSetsByID: activeTemplate?.targetSetsByExerciseID ?? [:],
            deletedSetIDs: activeWorkoutDeletedSetIDs,
            deletedExerciseLogIDs: activeWorkoutDeletedExerciseLogIDs,
            restTimerRemaining: restTimerRemaining,
            loggedExercises: workout.exercises,
            sender: .iphone,
            updatedAt: Date()
        )
    }

    public func pushLiveStateToWatch(updateContext: Bool = true) {
        guard let workout = activeWorkout else { return }
        watchSync.publishLiveWorkoutState(
            buildCurrentIPhoneLiveState(for: workout),
            isLifecycleTransition: false,
            updateContext: updateContext
        )
    }
}
