import AppIntents
import Foundation
import UIKit
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

extension OpenMotraAppState {

 /// Centralized active-workout mutator guaranteeing every edit mirrors to Apple Watch.
    public func mutateActiveWorkout(pushToWatch: Bool = true, _ body: (inout WorkoutSession) -> Void) {
        guard var workout = activeWorkout else { return }
        body(&workout)
        activeWorkout = workout
        if pushToWatch {
            pushLiveStateToWatch()
        }
    }

 /// Safe workout start entry point that protects minimized workouts from silent replacement.
    public func requestStartWorkout(from template: WorkoutTemplate?) {
        if activeWorkout != nil {
            pendingReplacementTemplate = template
            hasPendingReplacement = true
            showReplaceActiveWorkoutAlert = true
            return
        }
        startWorkout(from: template)
    }

    public func confirmReplaceActiveWorkout() {
        let next = pendingReplacementTemplate
        pendingReplacementTemplate = nil
        hasPendingReplacement = false
        showReplaceActiveWorkoutAlert = false
        _ = teardownActiveWorkout(prepareForSave: false)
        startWorkout(from: next)
    }

    public func cancelReplaceActiveWorkout() {
        pendingReplacementTemplate = nil
        hasPendingReplacement = false
        showReplaceActiveWorkoutAlert = false
    }

    public func startWorkout(from template: WorkoutTemplate?) {
        resetLocalWorkoutSessionState()
        kineticEngine.reset()
        activeTemplate = template
        kineticEngine.templateCandidateExerciseIDs = template?.exercises.map(\.exerciseID)

        let exerciseLogs: [WorkoutExerciseLog] = template?.makeInitialExerciseLogs(
            weightForExercise: { item in
                let def = catalog.exercise(id: item.exerciseID)
                return item.suggestedWeightKg ?? def.map {
                    AdaptiveWorkoutPlanner.suggestSmartWeight(
                        for: $0,
                        history: sessions,
                        gym: activeGym,
                        targetRepMin: item.targetRepMin,
                        targetRepMax: item.targetRepMax,
                        progressionStyle: preferences.progressionStyle,
                        enabled: preferences.smartWeightsEnabled
                    ).recommendedWeightKg
                } ?? 0
            },
            restSecondsForExercise: { item in
                TimeInterval(preferredRestSeconds(for: item.exerciseID))
            },
            warmupSetsForExercise: { item, weight in
                guard preferences.autoWarmupSets, weight > 0, let def = catalog.exercise(id: item.exerciseID) else {
                    return []
                }
                return AdaptiveWorkoutPlanner.warmupSets(for: weight, exercise: def, gym: activeGym)
            }
        ) ?? []

        let source = bleScanner.connectedDevice?.name ?? "iPhone"
        let startedSession = WorkoutSession(
            title: template?.name ?? "Just Lift",
            startedAt: Date(),
            gymProfileID: activeGym.id,
            exercises: exerciseLogs,
            sourceWearable: source
        )
        activeWorkout = startedSession
        activeAutoDetectionMode = preferences.autoDetectEnabled ? (template != nil ? .template : .freeform) : .manual
        expandedExerciseID = exerciseLogs.first?.exerciseID
        UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake
        startWorkoutClock()
        isWorkoutSheetPresented = true
        refreshKineticContext()
        attachBLEStreamIfNeeded()
        syncHeadphoneMotionState()

        watchSync.publishLiveWorkoutState(
            buildCurrentIPhoneLiveState(for: startedSession),
            isLifecycleTransition: true
        )

 // Wake/launch the Apple Watch app directly into the workout session even when Watch app is closed.
        Task { [weak self] in
            await self?.healthKit.launchWatchWorkout()
        }

 // Donate StartWorkoutIntent so iOS Action Button / Shortcuts learn workout cadence.
        let donatedStyle: OpenMotraWorkoutStyle = (template == nil) ? .emptyWorkout : .readySplit
        Task {
            try? await IntentDonationManager.shared.donate(intent: OpenMotraStartWorkoutIntent(style: donatedStyle))
        }
    }

    public func pauseActiveWorkout() {
        guard let workout = activeWorkout, !isActiveWorkoutPaused else { return }
        isActiveWorkoutPaused = true
        pauseStartedAt = Date()
        watchSync.publishLiveWorkoutState(
            buildCurrentIPhoneLiveState(for: workout),
            isLifecycleTransition: true
        )
    }

    public func resumePausedWorkout() {
        guard let workout = activeWorkout, isActiveWorkoutPaused else { return }
        if let pStart = pauseStartedAt {
            pausedAccumulatedSeconds += max(0, Date().timeIntervalSince(pStart))
        }
        pauseStartedAt = nil
        isActiveWorkoutPaused = false
        watchSync.publishLiveWorkoutState(
            buildCurrentIPhoneLiveState(for: workout),
            isLifecycleTransition: true
        )
    }

    public func minimizeActiveWorkout() {
        isWorkoutSheetPresented = false
    }

    public func resumeActiveWorkout() {
        guard activeWorkout != nil else { return }
        isWorkoutSheetPresented = true
    }

    func resetLocalWorkoutSessionState() {
        stopRestTimer(pushToWatch: false)
        workoutClockTask?.cancel()
        workoutClockTask = nil
        simTask?.cancel()
        simTask = nil
        isSimulatingSet = false
        bleStreamTask?.cancel()
        bleStreamTask = nil
        stopHeadphoneMotion()
        UIApplication.shared.isIdleTimerDisabled = false

        activeWorkout = nil
        activeTemplate = nil
        activeWorkoutElapsedSeconds = 0
        isActiveWorkoutPaused = false
        pausedAccumulatedSeconds = 0
        pauseStartedAt = nil
        activeAutoDetectionMode = preferences.autoDetectEnabled ? .freeform : .manual
        activeWorkoutDeletedSetIDs.removeAll()
        activeWorkoutDeletedExerciseLogIDs.removeAll()
        pendingDetection = nil
        livePhase = .idle
        activeWorkoutHRSamples.removeAll()
        lastRecordedHRSampleAt = .distantPast
        isWorkoutSheetPresented = false
    }

 // MARK: - Active Workout Mutators (all routed through mutateActiveWorkout)

    public func insertWarmupSets(for exerciseID: String) {
        guard let def = catalog.exercise(id: exerciseID) else { return }
        mutateActiveWorkout { workout in
            guard let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
            let baseWeight = workout.exercises[exIdx].sets.first(where: { $0.setType != .warmup })?.weightKg ?? 40.0
            let warmups = AdaptiveWorkoutPlanner.warmupSets(for: baseWeight, exercise: def, gym: activeGym)
            guard !warmups.isEmpty else { return }
            workout.exercises[exIdx].sets.insert(contentsOf: warmups, at: 0)
            for i in workout.exercises[exIdx].sets.indices {
                workout.exercises[exIdx].sets[i].setIndex = i + 1
            }
        }
    }

    public func swapExercise(oldID: String, with replacement: ExerciseDefinition) {
        guard oldID != replacement.id else { return }
        if activeWorkout?.exercises.contains(where: { $0.exerciseID == replacement.id }) == true {
            return
        }
        let rec = AdaptiveWorkoutPlanner.suggestSmartWeight(
            for: replacement,
            history: sessions,
            gym: activeGym,
            progressionStyle: preferences.progressionStyle,
            enabled: preferences.smartWeightsEnabled
        )
        mutateActiveWorkout { workout in
            guard let idx = workout.exercises.firstIndex(where: { $0.exerciseID == oldID }) else { return }
            let existing = workout.exercises[idx]
            activeWorkoutDeletedExerciseLogIDs.insert(existing.id)
            var updatedSets = existing.sets
            for sIdx in updatedSets.indices where !updatedSets[sIdx].isCompleted {
                updatedSets[sIdx].weightKg = rec.recommendedWeightKg
            }
            workout.exercises[idx] = WorkoutExerciseLog(
                id: UUID(),
                exerciseID: replacement.id,
                exerciseName: replacement.name,
                sets: updatedSets,
                notes: existing.notes,
                supersetGroupID: existing.supersetGroupID
            )
        }
        if expandedExerciseID == oldID {
            expandedExerciseID = replacement.id
        }
        refreshKineticContext()
    }

    public func updateExerciseNotes(exerciseID: String, notes: String) {
        mutateActiveWorkout { workout in
            guard let idx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
            workout.exercises[idx].notes = notes.isEmpty ? nil : notes
        }
    }

    public func addExerciseToActiveWorkout(_ def: ExerciseDefinition) {
        let rec = AdaptiveWorkoutPlanner.suggestSmartWeight(
            for: def,
            history: sessions,
            gym: activeGym,
            progressionStyle: preferences.progressionStyle,
            enabled: preferences.smartWeightsEnabled
        )
        let rest = TimeInterval(preferredRestSeconds(for: def.id))
        mutateActiveWorkout { workout in
            if !workout.exercises.contains(where: { $0.exerciseID == def.id }) {
                let firstSet = WorkoutSetLog(
                    setIndex: 1,
                    weightKg: rec.recommendedWeightKg,
                    reps: rec.targetRepMax,
                    restSeconds: rest,
                    isCompleted: false
                )
                workout.exercises.append(WorkoutExerciseLog(exerciseID: def.id, exerciseName: def.name, sets: [firstSet]))
            }
        }
        expandedExerciseID = def.id
        refreshKineticContext()
    }

    public func addEmptySet(to exerciseID: String) {
        let defaultRest = TimeInterval(preferredRestSeconds(for: exerciseID))
        mutateActiveWorkout { workout in
            guard let idx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
            let last = workout.exercises[idx].sets.last
            workout.exercises[idx].sets.append(
                WorkoutSetLog(
                    setIndex: workout.exercises[idx].sets.count + 1,
                    weightKg: last?.weightKg ?? 20,
                    reps: last?.reps ?? 10,
                    setType: .working,
                    restSeconds: last?.restSeconds ?? defaultRest,
                    detectedAutomatically: false,
                    isCompleted: false
                )
            )
        }
    }

    public func toggleSetCompleted(exerciseID: String, setID: UUID) {
        var didComplete = false
        var restToStart: Int?
        var nextPartnerID: String?
        let fallbackRest = preferredRestSeconds(for: exerciseID)
        mutateActiveWorkout(pushToWatch: false) { workout in
            guard let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }),
                  let sIdx = workout.exercises[exIdx].sets.firstIndex(where: { $0.id == setID }) else { return }
            let nextState = !workout.exercises[exIdx].sets[sIdx].isCompleted
            workout.exercises[exIdx].sets[sIdx].isCompleted = nextState
            workout.exercises[exIdx].sets[sIdx].completedAt = Date()
            didComplete = nextState
            if nextState {
                if preferences.autoStartRestTimer {
                    restToStart = max(15, Int(workout.exercises[exIdx].sets[sIdx].restSeconds ?? TimeInterval(fallbackRest)))
                }
                nextPartnerID = workout.exercises.nextSupersetPartnerExerciseID(after: exerciseID)
            }
        }
        if let restToStart {
            startRestTimer(seconds: restToStart, pushToWatch: false)
        }
        if didComplete, let partnerID = nextPartnerID {
            expandedExerciseID = partnerID
        }
        pushLiveStateToWatch()
    }

    public func updateSet(
        exerciseID: String,
        setID: UUID,
        weightKg: Double? = nil,
        reps: Int? = nil,
        setType: SetType? = nil,
        restSeconds: TimeInterval? = nil,
        rpe: Double? = nil,
        clearRPE: Bool = false
    ) {
        mutateActiveWorkout { workout in
            guard let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }),
                  let sIdx = workout.exercises[exIdx].sets.firstIndex(where: { $0.id == setID }) else { return }
            if let w = weightKg { workout.exercises[exIdx].sets[sIdx].weightKg = max(0, w) }
            if let r = reps { workout.exercises[exIdx].sets[sIdx].reps = max(1, r) }
            if let t = setType { workout.exercises[exIdx].sets[sIdx].setType = t }
            if let rs = restSeconds { workout.exercises[exIdx].sets[sIdx].restSeconds = max(0, rs) }
            if clearRPE {
                workout.exercises[exIdx].sets[sIdx].rpe = nil
            } else if let e = rpe {
                workout.exercises[exIdx].sets[sIdx].rpe = e
            }
        }
    }

    public func deleteSet(exerciseID: String, setID: UUID) {
        activeWorkoutDeletedSetIDs.insert(setID)
        mutateActiveWorkout { workout in
            guard let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
            workout.exercises[exIdx].sets.removeAll { $0.id == setID }
            for i in workout.exercises[exIdx].sets.indices {
                workout.exercises[exIdx].sets[i].setIndex = i + 1
            }
        }
    }

    public func removeExerciseFromActiveWorkout(exerciseID: String) {
        var nextExpanded: String?
        mutateActiveWorkout { workout in
            for ex in workout.exercises where ex.exerciseID == exerciseID {
                activeWorkoutDeletedExerciseLogIDs.insert(ex.id)
            }
            workout.exercises.removeAll { $0.exerciseID == exerciseID }
            if expandedExerciseID == exerciseID {
                nextExpanded = workout.exercises.first?.exerciseID
            } else {
                nextExpanded = expandedExerciseID
            }
        }
        expandedExerciseID = nextExpanded
        refreshKineticContext()
    }

    public func toggleSupersetWithNext(exerciseID: String) {
        mutateActiveWorkout { workout in
            guard let idx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }),
                  idx + 1 < workout.exercises.count else { return }
            if let existing = workout.exercises[idx].supersetGroupID,
               workout.exercises[idx + 1].supersetGroupID == existing {
                workout.exercises[idx].supersetGroupID = nil
                workout.exercises[idx + 1].supersetGroupID = nil
            } else {
                let groupID = workout.exercises[idx].supersetGroupID ?? UUID()
                workout.exercises[idx].supersetGroupID = groupID
                workout.exercises[idx + 1].supersetGroupID = groupID
            }
        }
    }

    public func applySmartWeight(exerciseID: String, weightKg: Double) {
        mutateActiveWorkout { workout in
            guard let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
            for sIdx in workout.exercises[exIdx].sets.indices where !workout.exercises[exIdx].sets[sIdx].isCompleted {
                workout.exercises[exIdx].sets[sIdx].weightKg = weightKg
            }
        }
    }

    public func logManualSet(
        exerciseID: String,
        exerciseName: String,
        weightKg: Double,
        reps: Int,
        setType: SetType = .working,
        autoDetected: Bool = false,
        restDuration: TimeInterval? = nil,
        velocityMetrics: SetVelocityMetrics? = nil
    ) {
        let rest = restDuration ?? TimeInterval(preferredRestSeconds(for: exerciseID))
        mutateActiveWorkout { workout in
            if let idx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) {
                workout.exercises[idx].sets.append(
                    WorkoutSetLog(
                        setIndex: workout.exercises[idx].sets.count + 1,
                        weightKg: weightKg,
                        reps: reps,
                        setType: setType,
                        restSeconds: rest,
                        detectedAutomatically: autoDetected,
                        averageHeartRateBPM: liveHeartRateBPM ?? bleScanner.liveHeartRateBPM,
                        velocityMetrics: velocityMetrics
                    )
                )
            } else {
                workout.exercises.append(
                    WorkoutExerciseLog(
                        exerciseID: exerciseID,
                        exerciseName: exerciseName,
                        sets: [
                            WorkoutSetLog(
                                setIndex: 1,
                                weightKg: weightKg,
                                reps: reps,
                                setType: setType,
                                restSeconds: rest,
                                detectedAutomatically: autoDetected,
                                averageHeartRateBPM: liveHeartRateBPM ?? bleScanner.liveHeartRateBPM,
                                velocityMetrics: velocityMetrics
                            )
                        ]
                    )
                )
            }
        }
        if preferences.autoStartRestTimer {
            startRestTimer(seconds: max(15, Int(rest)))
        }
    }

    public func confirmDetectedSet(exerciseID: String, weightKg: Double, reps: Int) {
        guard let detection = pendingDetection else { return }
        let name = catalog.exercise(id: exerciseID)?.name ?? exerciseID
        kineticProfile.recordFeedback(for: detection, confirmedExerciseID: exerciseID)
        if preferences.captureLabeledIMU, let rawCSV = detection.rawIMUCSV {
            saveLabeledIMUTrace(exerciseID: exerciseID, csv: rawCSV)
        }

        var didFillExisting = false
        var restSecs = preferredRestSeconds(for: exerciseID)
        mutateActiveWorkout(pushToWatch: false) { workout in
            if let exIdx = workout.exercises.firstIndex(where: { $0.exerciseID == exerciseID }),
               let sIdx = workout.exercises[exIdx].sets.firstIndex(where: { !$0.isCompleted }) {
                workout.exercises[exIdx].sets[sIdx].weightKg = weightKg
                workout.exercises[exIdx].sets[sIdx].reps = reps
                workout.exercises[exIdx].sets[sIdx].detectedAutomatically = true
                workout.exercises[exIdx].sets[sIdx].isCompleted = true
                workout.exercises[exIdx].sets[sIdx].completedAt = Date()
                workout.exercises[exIdx].sets[sIdx].averageHeartRateBPM = liveHeartRateBPM ?? bleScanner.liveHeartRateBPM
                workout.exercises[exIdx].sets[sIdx].velocityMetrics = detection.velocityMetrics
                restSecs = max(15, Int(workout.exercises[exIdx].sets[sIdx].restSeconds ?? TimeInterval(restSecs)))
                didFillExisting = true
            }
        }

        if didFillExisting {
            if preferences.autoStartRestTimer {
                startRestTimer(seconds: restSecs, pushToWatch: false)
            }
        } else {
            logManualSet(
                exerciseID: exerciseID,
                exerciseName: name,
                weightKg: weightKg,
                reps: reps,
                setType: .working,
                autoDetected: true,
                restDuration: TimeInterval(restSecs),
                velocityMetrics: detection.velocityMetrics
            )
        }
        expandedExerciseID = activeWorkout?.exercises.nextSupersetPartnerExerciseID(after: exerciseID) ?? exerciseID
        refreshKineticContext()
        pushLiveStateToWatch()
        pendingDetection = nil
    }

    public func dismissDetectedSet() {
        pendingDetection = nil
    }

 // MARK: - Save & Repeat

    private func template(from session: WorkoutSession) -> WorkoutTemplate {
        var seenIDs = Set<String>()
        var items: [TemplateExercise] = []
        for ex in session.exercises {
            guard seenIDs.insert(ex.exerciseID).inserted else { continue }
            let working = ex.sets.filter { $0.setType != .warmup }
            let reps = max(1, working.last?.reps ?? 10)
            items.append(
                TemplateExercise(
                    exerciseID: ex.exerciseID,
                    exerciseName: ex.exerciseName,
                    targetSets: max(1, working.count),
                    targetRepMin: max(1, reps - 2),
                    targetRepMax: reps,
                    suggestedWeightKg: working.map(\.weightKg).max(),
                    restSeconds: TimeInterval(preferredRestSeconds(for: ex.exerciseID))
                )
            )
        }
        return WorkoutTemplate(
            name: session.title,
            focusSummary: "\(items.count == 1 ? "1 exercise" : "\(items.count) exercises")",
            exercises: items,
            estimatedMinutes: max(20, Int((session.durationSeconds / 60.0).rounded()))
        )
    }

    public func saveSessionAsTemplate(_ session: WorkoutSession) async {
        await saveTemplate(template(from: session))
    }

    public func repeatWorkout(_ session: WorkoutSession) {
        requestStartWorkout(from: template(from: session))
    }

 // MARK: - Finish / Discard

    private func teardownActiveWorkout(prepareForSave: Bool) -> (endedID: UUID?, prepared: WorkoutSession?, hrSamples: [HealthHeartRateSample]) {
        let endedID = activeWorkout?.id
        let capturedSamples = activeWorkoutHRSamples
        var prepared: WorkoutSession?
        if prepareForSave, var workout = activeWorkout {
            workout.endedAt = Date()
            for idx in workout.exercises.indices {
                workout.exercises[idx].sets.removeAll { !$0.isCompleted }
            }
            workout.exercises.removeAll { $0.sets.isEmpty }
            if !workout.exercises.isEmpty {
                if (workout.activeCalories ?? 0) <= 0 {
                    workout.activeCalories = WorkoutSession.estimateWorkoutCalories(durationSeconds: workout.durationSeconds, profile: userProfile)
                }
                if workout.averageHeartRateBPM == nil {
                    workout.averageHeartRateBPM = HealthSyncMapper.averageBPM(from: capturedSamples)
                }
                if workout.heartRateZones == nil {
                    workout.heartRateZones = HealthSyncMapper.computeHeartRateZones(
                        samples: capturedSamples,
                        maxHeartRateBPM: userProfile.maxHeartRateBPM
                    )
                }
                if workout.workoutCategory == nil {
                    workout.workoutCategory = .strength
                }
                prepared = workout
            }
        }

        let targetWatchID = endedID ?? watchSync.watchLiveState?.workoutID ?? UUID()
        let terminalStatus: WorkoutSyncLifecycleStatus = (prepareForSave && prepared != nil) ? .finished : .discarded
        resetLocalWorkoutSessionState()
        watchSync.clearWatchLiveState()
        watchSync.publishLiveWorkoutState(
            WatchLiveWorkoutState(
                workoutID: targetWatchID,
                lifecycleStatus: terminalStatus,
                sender: .iphone,
                updatedAt: Date()
            ),
            isLifecycleTransition: true
        )
        return (endedID, prepared, capturedSamples)
    }

    public func requestFinishActiveWorkout() async {
        let (_, prepared, hrSamples) = teardownActiveWorkout(prepareForSave: true)
        guard let workout = prepared else { return }
        pendingFinishWorkout = workout
        pendingFinishHRSamples = hrSamples

        if preferences.promptPerceivedExertion {
            try? await Task.sleep(nanoseconds: 400_000_000)
            showPerceivedExertionSheet = true
        } else {
            await completeFinishWithExertion(rpe: nil, notes: nil)
        }
    }

    private func finalizeAndPresentSummary(
        for workout: WorkoutSession,
        heartRateSamples: [HealthHeartRateSample]
    ) async {
        let prs = PREngine.sessionPRHighlights(session: workout, priorHistory: sessions)
        await saveCompletedSession(workout, heartRateSamples: heartRateSamples, finishedOnPhone: true)
        lastCompletedWorkoutSummary = workout
        lastCompletedWorkoutPRs = prs
        try? await Task.sleep(nanoseconds: 350_000_000)
        showWorkoutSummarySheet = true
    }

    public func completeFinishWithExertion(rpe: Int?, notes: String?) async {
 // Atomically claim pendingFinishWorkout BEFORE the first await so onDismiss cannot re-enter & overwrite RPE.
        guard var workout = pendingFinishWorkout else {
            showPerceivedExertionSheet = false
            return
        }
        pendingFinishWorkout = nil
        let hrSamples = pendingFinishHRSamples
        pendingFinishHRSamples.removeAll()
        showPerceivedExertionSheet = false

        workout.perceivedExertion = rpe
        if let n = notes, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            workout.notes = n
        }
        await finalizeAndPresentSummary(for: workout, heartRateSamples: hrSamples)
    }

    public func finishActiveWorkout(save: Bool) async {
        let (_, prepared, hrSamples) = teardownActiveWorkout(prepareForSave: save)
        guard let workout = prepared else { return }
        await finalizeAndPresentSummary(for: workout, heartRateSamples: hrSamples)
    }

    public func saveCompletedSession(
        _ session: WorkoutSession,
        heartRateSamples: [HealthHeartRateSample] = [],
        finishedOnPhone: Bool = false
    ) async {
 // Persist locally FIRST so a HealthKit delay or suspension can never lose a completed workout.
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        sessions.sort { $0.startedAt > $1.startedAt }
        await persist()

        if preferences.writeHealthWorkouts,
           let hkUUID = await healthKit.saveWorkout(
               session,
               heartRateSamples: heartRateSamples,
               finishedOnPhone: finishedOnPhone
           ),
           let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx].healthKitUUID = hkUUID
            await persist(pushToWatch: false)
        }
    }

    func recordActiveHRSample(_ bpm: Double) {
        guard activeWorkout != nil, HealthHeartRateSample.isValidBPM(bpm), activeWorkoutHRSamples.count < 2_000 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastRecordedHRSampleAt) >= 5.0 else { return }
        lastRecordedHRSampleAt = now
        activeWorkoutHRSamples.append(HealthHeartRateSample(timestamp: now, bpm: bpm))
    }

 // MARK: - Clock, Rest Timer & BLE Stream

    func startWorkoutClock() {
        workoutClockTask?.cancel()
        workoutClockTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                if !self.isActiveWorkoutPaused, let start = self.activeWorkout?.startedAt {
                    self.activeWorkoutElapsedSeconds = max(0, Date().timeIntervalSince(start) - self.pausedAccumulatedSeconds)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    public func startRestTimer(seconds: Int, pushToWatch: Bool = true) {
        stopRestTimer(pushToWatch: false)
        let clamped = max(0, seconds)
        restTimerRemaining = clamped
        restTimerTotalSeconds = max(clamped, 1)
        if pushToWatch {
            pushLiveStateToWatch()
        }
        restTimerTask = Task { [weak self] in
            while let self, self.restTimerRemaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                self.restTimerRemaining = max(0, self.restTimerRemaining - 1)
                if self.restTimerRemaining == 0 && self.preferences.restSoundAndHaptics {
                    RestAudioFeedback.playRestComplete()
                }
            }
        }
    }

    public func adjustRestTimer(by delta: Int) {
        restTimerRemaining = max(0, restTimerRemaining + delta)
        if restTimerRemaining > restTimerTotalSeconds {
            restTimerTotalSeconds = restTimerRemaining
        }
        pushLiveStateToWatch()
    }

    public func stopRestTimer(pushToWatch: Bool = true) {
        let wasRunning = restTimerRemaining > 0 || restTimerTask != nil
        restTimerTask?.cancel()
        restTimerTask = nil
        restTimerRemaining = 0
        restTimerTotalSeconds = 0
        if pushToWatch && wasRunning && activeWorkout != nil {
            pushLiveStateToWatch()
        }
    }

    private func attachBLEStreamIfNeeded() {
        bleStreamTask?.cancel()
        let stream = bleScanner.makeFrameStream()
        bleStreamTask = Task { [weak self] in
            for await frame in stream {
                guard let self else { break }
                if let hr = frame.heartRateBPM {
                    self.liveHeartRateBPM = hr
                    self.recordActiveHRSample(hr)
                }
                guard self.preferences.autoDetectEnabled else { continue }
                let output = self.kineticEngine.process(frame: frame)
                self.livePhase = output.phase
                self.liveSignalEnergy = output.signalEnergy
                if let detected = output.completedSet {
                    self.pendingDetection = detected
                }
            }
        }
    }
}
