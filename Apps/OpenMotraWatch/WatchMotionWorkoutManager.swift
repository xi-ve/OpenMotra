import AppIntents
import Foundation
import SwiftUI
import HealthKit
import WatchKit
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

public struct WatchWorkoutSummarySnapshot: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let durationSeconds: TimeInterval
    public let totalVolumeKg: Double
    public let completedSets: Int
    public let activeCalories: Double
    public let averageHeartRateBPM: Double?
    public let averageRestSeconds: TimeInterval
    public let perceivedExertion: Int?
}

/// Standalone & iPhone-synchronized Apple Watch workout coordinator.
/// Delegates HealthKit, 50 Hz CoreMotion, rest timer, and sync reconciliation to focused
/// controllers while keeping workout UI state and V4.0 38-class auto-detection cleanly synchronized.
@MainActor
@Observable
public final class WatchMotionWorkoutManager {
    public static let shared = WatchMotionWorkoutManager()

    public var workoutID: UUID = UUID()
    public var isWorkoutActive: Bool = false
    public var isPaused: Bool = false
    public var workoutTitle: String = "Just Lift"
    public var startedAt: Date?
    public var elapsedSeconds: TimeInterval = 0
    public var liveHeartRateBPM: Double = 0
    public var activeCalories: Double = 0
    public var livePhase: KineticEnginePhase = .idle
    @ObservationIgnored public var liveSignalEnergy: Double = 0

    public var weightUnit: WeightUnit = .kg
    public var preferences: WorkoutPreferences = .default
    public var autoDetectionMode: AutoDetectionMode = .freeform
    public var maxHeartRateBPM: Int = 190
    public var selectedWeightKg: Double = 60.0
 /// UI-highlighted exercise (e.g. expanded on iPhone): does NOT lock CoreML auto-detection.
    public var highlightedExerciseID: String?
 /// Explicit manual exercise lock set by the user: locks CoreML only when non-nil.
    public var lockedExerciseID: String?
    public var pendingDetection: CompletedSetDetection?
    public var loggedExercises: [WorkoutExerciseLog] = []
    public var templateTargetSetsByID: [String: Int] = [:]
    public var syncedTemplates: [WorkoutTemplate] = []
    public var weeklyStats: WatchWeeklyStatsSnapshot = WatchWeeklyStatsSnapshot()
    public var lastRestTargetSeconds: Int = 120

 // Effort sheet & post-workout summary
    public var showAddEffortSheet: Bool = false
    public var pendingEffortRPE: Int = 8
    public var lastWorkoutSummary: WatchWorkoutSummarySnapshot?

    public let catalog = ExerciseCatalog.shared
    public let kineticProfile: PersonalKineticProfile
    public let kineticEngine: KineticEngine

    let restTimer = WatchRestTimerController()
    let syncClient = WatchPhoneSyncClient()
    @ObservationIgnored let healthController = WatchHealthWorkoutController()
    @ObservationIgnored let imuPipeline = WatchIMUSensorPipeline()

    #if DEBUG
    @ObservationIgnored public private(set) var hardwareIMUFrameCount: Int = 0
    public var isSimulatingSet: Bool = false
    #endif

    @ObservationIgnored var elapsedTimerTask: Task<Void, Never>?
    @ObservationIgnored var simTask: Task<Void, Never>?
    @ObservationIgnored var localSessionToken: UUID = UUID()
    @ObservationIgnored var isUnreconciledRemotePlaceholder: Bool = false
    @ObservationIgnored var lastLivePushAt: Date = .distantPast
    @ObservationIgnored var lastPushedRepCount: Int = -1
    @ObservationIgnored var lastLiveRevision: Int64 = 0
    @ObservationIgnored var pausedAccumulatedSeconds: TimeInterval = 0
    @ObservationIgnored var pauseStartedAt: Date?
    @ObservationIgnored var deletedSetIDs: Set<UUID> = []
    @ObservationIgnored var deletedExerciseLogIDs: Set<UUID> = []
    @ObservationIgnored var heartRateZones = HeartRateZones()
    @ObservationIgnored var templateExerciseIDs: [String] = []

    public init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.kineticProfile = PersonalKineticProfile(storageURL: docs.appendingPathComponent("watch_kinetic_profile.json"))
        self.kineticEngine = KineticEngine(profile: kineticProfile)
        let catalogRef = self.catalog
        self.kineticEngine.zeroShotAugmenter = { predictions, signature, modality in
            ZeroShotExerciseMatcher.augmentPredictions(
                predictions,
                signature: signature,
                modality: modality,
                gym: nil,
                catalog: catalogRef
            )
        }

        syncedTemplates = syncClient.cachedTemplates
        applyPreferencesPayload(syncClient.cachedPreferences)

        syncClient.onTemplatesUpdated = { [weak self] templates in
            self?.syncedTemplates = templates
        }
        syncClient.onPreferencesUpdated = { [weak self] payload in
            self?.applyPreferencesPayload(payload)
        }
        syncClient.onIPhoneLiveStateReceived = { [weak self] state in
            self?.applyPhoneLiveState(state) ?? false
        }
        syncClient.onPhoneRequestedLiveSnapshot = { [weak self] in
            guard let self, self.isWorkoutActive else { return }
            self.pushLiveStateToPhone(force: true)
        }

        healthController.onPauseStateChanged = { [weak self] paused, date in
            guard let self, self.isWorkoutActive else { return }
            if paused && !self.isPaused {
                self.isPaused = true
                self.pauseStartedAt = date
                self.pushLiveStateToPhone(force: true, isLifecycleTransition: true)
            } else if !paused && self.isPaused {
                if let pStart = self.pauseStartedAt {
                    self.pausedAccumulatedSeconds += max(0, date.timeIntervalSince(pStart))
                }
                self.pauseStartedAt = nil
                self.isPaused = false
                self.pushLiveStateToPhone(force: true, isLifecycleTransition: true)
            }
        }
        healthController.onMetricsUpdated = { [weak self] latestHR, totalKcal in
            guard let self else { return }
            if let hr = latestHR { self.liveHeartRateBPM = hr }
            if let kcal = totalKcal { self.activeCalories = kcal }
        }
    }

 // MARK: - Computed Properties & Encapsulation

    public var isPhoneReachable: Bool { syncClient.isPhoneReachable }
    public var restTimerRemaining: Int { restTimer.restTimerRemaining }
    public var restElapsedSeconds: TimeInterval { restTimer.restElapsedSeconds }
    public var restHistorySeconds: [TimeInterval] { restTimer.restHistorySeconds }
    public var averageRestSeconds: TimeInterval { restTimer.averageRestSeconds }

    public var totalSessionVolumeKg: Double {
        loggedExercises.reduce(0.0) { acc, ex in
            acc + ex.completedEffectiveVolumeKg(dumbbellMode: preferences.dumbbellDisplayMode, catalog: catalog)
        }
    }

    public var lastLoggedSetSummary: (exerciseID: String, exerciseName: String, set: WorkoutSetLog)? {
        var best: (String, String, WorkoutSetLog)?
        for ex in loggedExercises {
            for s in ex.sets where s.isCompleted {
                if best == nil || s.completedAt > best!.2.completedAt {
                    best = (ex.exerciseID, ex.exerciseName, s)
                }
            }
        }
        return best
    }

    public func requestHealthAuthorizationIfNeeded() async {
        await healthController.requestHealthAuthorizationIfNeeded()
    }

    public func elapsedSeconds(at now: Date = Date()) -> TimeInterval {
        guard isWorkoutActive, let start = startedAt else { return elapsedSeconds }
        let effectiveNow = pauseStartedAt ?? now
        return max(0, effectiveNow.timeIntervalSince(start) - pausedAccumulatedSeconds)
    }

    public func lapElapsedSeconds(since timestamp: Date, at now: Date = Date()) -> TimeInterval {
        let effectiveNow = pauseStartedAt ?? now
        return max(0, effectiveNow.timeIntervalSince(timestamp))
    }

    public var currentHRZone: Int {
        HeartRateZones.zoneIndex(bpm: liveHeartRateBPM, maxHeartRateBPM: maxHeartRateBPM)
    }

    public var activeZoneFraction: CGFloat {
        let hr = liveHeartRateBPM
        let maxHR = Double(max(140, maxHeartRateBPM))
        guard hr > 0 else { return 0.5 }
        let ratio = hr / maxHR
        let zoneBounds: [(Double, Double)] = [(0.45, 0.60), (0.60, 0.70), (0.70, 0.80), (0.80, 0.90), (0.90, 1.00)]
        let bounds = zoneBounds[max(0, min(4, currentHRZone - 1))]
        return CGFloat(max(0.08, min(0.92, (ratio - bounds.0) / max(0.01, bounds.1 - bounds.0))))
    }

    public var totalCompletedSets: Int {
        loggedExercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
    }

    public var totalVolumeKg: Double {
        loggedExercises.reduce(0) { $0 + $1.totalVolumeKg }
    }

    public var activeExerciseID: String? {
        lockedExerciseID
            ?? pendingDetection?.primaryExerciseID
            ?? highlightedExerciseID
            ?? loggedExercises.first(where: { $0.sets.contains(where: { !$0.isCompleted }) })?.exerciseID
            ?? loggedExercises.last?.exerciseID
    }

    public var activeExerciseDisplayName: String? {
        guard let id = activeExerciseID else { return nil }
        return catalog.exercise(id: id)?.name ?? loggedExercises.first(where: { $0.exerciseID == id })?.exerciseName
    }

    public var isAutoDetectActive: Bool {
        autoDetectionMode != .manual && !isPaused
    }

    public func completedSetsCount(for exerciseID: String?) -> Int {
        guard let id = exerciseID, let log = loggedExercises.first(where: { $0.exerciseID == id }) else { return 0 }
        return log.sets.filter(\.isCompleted).count
    }

    public func targetSetsCount(for exerciseID: String?) -> Int {
        guard let id = exerciseID else { return 4 }
        if let target = templateTargetSetsByID[id] { return max(1, target) }
        if let log = loggedExercises.first(where: { $0.exerciseID == id }), !log.sets.isEmpty {
            return max(3, log.sets.count)
        }
        return 4
    }

    public func defaultRestSeconds(for exerciseID: String) -> Int {
        catalog.exercise(id: exerciseID)?.defaultRestSeconds(preferences: preferences) ?? preferences.isolationRestSeconds
    }

    public func updateRestHapticsEnabled(_ enabled: Bool) {
        preferences.restSoundAndHaptics = enabled
        persistCurrentPreferences()
    }

    public func setAutoDetectionMode(_ mode: AutoDetectionMode, pushToPhone: Bool = true) {
        autoDetectionMode = mode
        preferences.autoDetectEnabled = (mode != .manual)
        switch mode {
        case .freeform:
            lockedExerciseID = nil
            kineticEngine.lockedExerciseID = nil
            kineticEngine.templateCandidateExerciseIDs = nil
        case .template:
            lockedExerciseID = nil
            kineticEngine.lockedExerciseID = nil
            kineticEngine.templateCandidateExerciseIDs = templateExerciseIDs.isEmpty ? nil : templateExerciseIDs
        case .manual:
            kineticEngine.reset()
        }
        persistCurrentPreferences()
        if pushToPhone && isWorkoutActive {
            pushLiveStateToPhone(force: true)
        }
        if pushToPhone {
            WKInterfaceDevice.current().play(.click)
        }
    }

    public func suggestedWeightKg(for exerciseID: String) -> Double {
        let def = catalog.exercise(id: exerciseID)
        let isBodyweight = def?.isBodyweight == true || def?.equipment == .bodyweight
        if let log = loggedExercises.first(where: { $0.exerciseID == exerciseID }) {
            if let nextOpen = log.sets.first(where: { !$0.isCompleted }), (nextOpen.weightKg > 0 || isBodyweight) {
                return nextOpen.weightKg
            }
            if let lastWeight = log.sets.last?.weightKg, (lastWeight > 0 || isBodyweight) {
                return lastWeight
            }
        }
        return isBodyweight ? 0 : selectedWeightKg
    }

    public func suggestedReps(for exerciseID: String) -> Int {
        if let log = loggedExercises.first(where: { $0.exerciseID == exerciseID }) {
            if let nextOpen = log.sets.first(where: { !$0.isCompleted }) {
                return max(1, nextOpen.reps)
            }
            if let last = log.sets.last {
                return max(1, last.reps)
            }
        }
        return 10
    }

    public func requestImmediatePhoneSync(forceTemplates: Bool = false) {
        syncClient.requestSync(needsTemplates: forceTemplates || syncedTemplates.isEmpty)
    }

 // MARK: - Workout Start & Remote Launch

    enum LaunchSource {
        case local(WorkoutTemplate?)
        case remoteSnapshot(WatchLiveWorkoutState)
        case remoteHealthKitLaunch(HKWorkoutConfiguration)
    }

    public func handleRemoteWorkoutLaunch(configuration: HKWorkoutConfiguration) {
        syncClient.requestSync(needsTemplates: syncedTemplates.isEmpty)
        if !isWorkoutActive {
            startWorkout(source: .remoteHealthKitLaunch(configuration))
        }
    }

    public func startWorkout(template: WorkoutTemplate?) {
        startWorkout(source: .local(template))
    }

    func startWorkout(source: LaunchSource) {
        let initialID: UUID
        let title: String
        let initialLogs: [WorkoutExerciseLog]
        let targets: [String: Int]
        let start: Date
        let initialAutoDetect: AutoDetectionMode?
        let initialHighlightedID: String?
        let initialLockedID: String?
        let initialPaused: Bool
        let isPlaceholder: Bool
        let hkConfig: HKWorkoutConfiguration?
        let initiatedByPhone: Bool
        let initialWeight: Double?
        let initialElapsed: TimeInterval

        switch source {
        case .local(let template):
            let logs = template?.makeInitialExerciseLogs(
                restSecondsForExercise: { TimeInterval(defaultRestSeconds(for: $0.exerciseID)) }
            ) ?? []
            initialID = UUID()
            title = template?.name ?? "Just Lift"
            initialLogs = logs
            targets = template?.targetSetsByExerciseID ?? [:]
            start = Date()
            initialAutoDetect = nil
            initialHighlightedID = logs.first?.exerciseID
            initialLockedID = nil
            initialPaused = false
            isPlaceholder = false
            hkConfig = nil
            initiatedByPhone = false
            initialWeight = template?.exercises.first?.suggestedWeightKg
            initialElapsed = 0

        case .remoteSnapshot(let incoming):
            initialID = incoming.workoutID
            title = incoming.workoutTitle
            initialLogs = incoming.loggedExercises
            targets = incoming.targetSetsByID
            start = incoming.startedAt ?? Date()
            initialAutoDetect = incoming.autoDetectionMode
            initialHighlightedID = incoming.activeExerciseID ?? incoming.loggedExercises.first?.exerciseID
            initialLockedID = incoming.lockedExerciseID
            initialPaused = incoming.isPaused
            isPlaceholder = false
            hkConfig = nil
            initiatedByPhone = true
            initialWeight = nil
            initialElapsed = incoming.elapsedSeconds

        case .remoteHealthKitLaunch(let config):
            initialID = UUID()
            title = "Just Lift"
            initialLogs = []
            targets = [:]
            start = Date()
            initialAutoDetect = nil
            initialHighlightedID = nil
            initialLockedID = nil
            initialPaused = false
            isPlaceholder = true
            hkConfig = config
            initiatedByPhone = true
            initialWeight = nil
            initialElapsed = 0
        }

        restTimer.reset()
        kineticEngine.reset()
        lastWorkoutSummary = nil
        localSessionToken = UUID()
        isUnreconciledRemotePlaceholder = isPlaceholder
        workoutID = initialID
        loggedExercises = initialLogs
        deletedSetIDs.removeAll()
        deletedExerciseLogIDs.removeAll()
        templateTargetSetsByID = targets
        templateExerciseIDs = loggedExercises.map(\.exerciseID)
        autoDetectionMode = initialAutoDetect
            ?? (preferences.autoDetectEnabled ? (templateExerciseIDs.isEmpty ? .freeform : .template) : .manual)
        kineticEngine.templateCandidateExerciseIDs = (autoDetectionMode == .template && !templateExerciseIDs.isEmpty) ? templateExerciseIDs : nil
        highlightedExerciseID = initialHighlightedID
        lockedExerciseID = initialLockedID
        kineticEngine.lockedExerciseID = initialLockedID
        workoutTitle = title
        selectedWeightKg = initialWeight ?? loggedExercises.first?.sets.first?.weightKg ?? 60.0
        startedAt = start
        pausedAccumulatedSeconds = initialElapsed > 0 ? max(0, Date().timeIntervalSince(start) - initialElapsed) : 0
        pauseStartedAt = initialPaused ? Date() : nil
        isPaused = initialPaused
        elapsedSeconds = initialElapsed > 0 ? initialElapsed : max(0, Date().timeIntervalSince(start))
        activeCalories = 0
        heartRateZones = HeartRateZones()
        lastPushedRepCount = -1
        pendingDetection = nil
        showAddEffortSheet = false
        #if DEBUG
        hardwareIMUFrameCount = 0
        isSimulatingSet = false
        #endif
        isWorkoutActive = true
        refreshWatchContextPrior()

        healthController.startSession(token: localSessionToken, configuration: hkConfig, startPaused: initialPaused)
        imuPipeline.start50Hz { [weak self] frame in
            Task { @MainActor in
                self?.handleIncomingFrame(frame, fromHardware: true)
            }
        }
        startElapsedTimer()
        if !initiatedByPhone {
            pushLiveStateToPhone(force: true, isLifecycleTransition: true)
        }
        let donatedStyle: OpenMotraWatchWorkoutStyle = templateExerciseIDs.isEmpty ? .emptyWorkout : .readySplit
        Task {
            try? await IntentDonationManager.shared.donate(intent: OpenMotraWatchStartWorkoutIntent(style: donatedStyle))
        }
        WKInterfaceDevice.current().play(.start)
    }

 // MARK: - Pause / Resume

    public func togglePause() {
        if isPaused { resumeWorkout(pushToPhone: true) } else { pauseWorkout(pushToPhone: true) }
    }

    public func pauseWorkout(pushToPhone: Bool = true) {
        guard isWorkoutActive, !isPaused else { return }
        isPaused = true
        pauseStartedAt = Date()
        healthController.pause()
        kineticEngine.reset()
        livePhase = .idle
        if pushToPhone {
            pushLiveStateToPhone(force: true, isLifecycleTransition: true)
        }
        WKInterfaceDevice.current().play(.stop)
    }

    public func resumeWorkout(pushToPhone: Bool = true) {
        guard isWorkoutActive, isPaused else { return }
        if let pStart = pauseStartedAt {
            pausedAccumulatedSeconds += max(0, Date().timeIntervalSince(pStart))
        }
        pauseStartedAt = nil
        isPaused = false
        healthController.resume()
        if pushToPhone {
            pushLiveStateToPhone(force: true, isLifecycleTransition: true)
        }
        WKInterfaceDevice.current().play(.start)
    }

 // MARK: - Exercises, Sets & Rest Timer

    public func addOrLockExercise(_ def: ExerciseDefinition) {
        if !loggedExercises.contains(where: { $0.exerciseID == def.id }) {
            loggedExercises.append(WorkoutExerciseLog(id: UUID(), exerciseID: def.id, exerciseName: def.name, sets: []))
        }
        highlightedExerciseID = def.id
        if autoDetectionMode == .manual {
            lockedExerciseID = def.id
            kineticEngine.lockedExerciseID = def.id
        } else if autoDetectionMode == .template, !templateExerciseIDs.contains(def.id) {
            templateExerciseIDs.append(def.id)
            kineticEngine.templateCandidateExerciseIDs = templateExerciseIDs
        }
        refreshWatchContextPrior()
        pushLiveStateToPhone(force: true)
        WKInterfaceDevice.current().play(.click)
    }

    public func confirmDetectedSet(exerciseID: String, weightKg: Double, reps: Int, setType: SetType = .working) {
        guard let det = pendingDetection else { return }
        if restTimer.isResting { restTimer.stop(recordHistory: true) }
        kineticProfile.recordFeedback(for: det, confirmedExerciseID: exerciseID)
        if preferences.captureLabeledIMU, let rawCSV = det.rawIMUCSV {
            syncClient.transferLabeledIMU(exerciseID: exerciseID, csv: rawCSV)
        }
        let name = catalog.exercise(id: exerciseID)?.name ?? exerciseID
        appendSet(
            exerciseID: exerciseID,
            exerciseName: name,
            weightKg: weightKg,
            reps: reps,
            setType: setType,
            autoDetected: true,
            velocityMetrics: det.velocityMetrics
        )
        selectedWeightKg = weightKg
        applyPostSetSupersetFlip(after: exerciseID)
        refreshWatchContextPrior()
        pendingDetection = nil
        if preferences.autoStartRestTimer {
            startRestTimer(seconds: defaultRestSeconds(for: exerciseID), pushToPhone: false)
        }
        pushLiveStateToPhone(force: true)
        WKInterfaceDevice.current().play(.success)
    }

    public func logQuickManualSet(exerciseID: String, weightKg: Double, reps: Int, setType: SetType = .working) {
        if restTimer.isResting { restTimer.stop(recordHistory: true) }
        let name = catalog.exercise(id: exerciseID)?.name ?? loggedExercises.first(where: { $0.exerciseID == exerciseID })?.exerciseName ?? exerciseID
        appendSet(exerciseID: exerciseID, exerciseName: name, weightKg: weightKg, reps: reps, setType: setType, autoDetected: false)
        selectedWeightKg = weightKg
        applyPostSetSupersetFlip(after: exerciseID)
        refreshWatchContextPrior()
        if preferences.autoStartRestTimer {
            startRestTimer(seconds: defaultRestSeconds(for: exerciseID), pushToPhone: false)
        }
        pushLiveStateToPhone(force: true)
        WKInterfaceDevice.current().play(.click)
    }

    private func applyPostSetSupersetFlip(after exerciseID: String) {
        let nextID = loggedExercises.nextSupersetPartnerExerciseID(after: exerciseID) ?? exerciseID
        highlightedExerciseID = nextID
        if autoDetectionMode == .manual {
            lockedExerciseID = nextID
            kineticEngine.lockedExerciseID = nextID
        }
    }

    func refreshWatchContextPrior() {
        var prior = syncClient.cachedPreferences.contextPrior ?? ExerciseContextPrior()
        if !loggedExercises.isEmpty {
            let activeSession = WorkoutSession(title: workoutTitle, exercises: loggedExercises)
            let sessionPrior = ExerciseContextPriorBuilder.build(
                gym: nil,
                history: [],
                activeWorkout: activeSession,
                catalog: catalog
            )
            prior.sessionAffinityByID = sessionPrior.sessionAffinityByID
        }
        kineticEngine.contextPrior = prior.isEmpty ? nil : prior
    }

    public func updateLoggedSet(exerciseID: String, setID: UUID, weightKg: Double, reps: Int, setType: SetType? = nil) {
        guard let exIdx = loggedExercises.firstIndex(where: { $0.exerciseID == exerciseID }),
              let sIdx = loggedExercises[exIdx].sets.firstIndex(where: { $0.id == setID }) else { return }
        loggedExercises[exIdx].sets[sIdx].weightKg = max(0, weightKg)
        loggedExercises[exIdx].sets[sIdx].reps = max(1, reps)
        if let st = setType { loggedExercises[exIdx].sets[sIdx].setType = st }
        pushLiveStateToPhone(force: true)
    }

    public func deleteLoggedSet(exerciseID: String, setID: UUID) {
        deletedSetIDs.insert(setID)
        guard let exIdx = loggedExercises.firstIndex(where: { $0.exerciseID == exerciseID }) else { return }
        loggedExercises[exIdx].sets.removeAll { $0.id == setID }
        for i in loggedExercises[exIdx].sets.indices {
            loggedExercises[exIdx].sets[i].setIndex = i + 1
        }
        pushLiveStateToPhone(force: true)
    }

    public func startRestTimer(seconds: Int, pushToPhone: Bool = true) {
        lastRestTargetSeconds = max(15, seconds)
        restTimer.start(
            seconds: seconds,
            isWorkoutActive: { [weak self] in self?.isWorkoutActive ?? false },
            hapticsEnabled: { [weak self] in self?.preferences.restSoundAndHaptics ?? true },
            onExpired: { [weak self] in self?.pushLiveStateToPhone(force: true) }
        )
        if pushToPhone { pushLiveStateToPhone(force: true) }
    }

    public func adjustRestTimer(by delta: Int) {
        restTimer.adjust(
            by: delta,
            isWorkoutActive: { [weak self] in self?.isWorkoutActive ?? false },
            hapticsEnabled: { [weak self] in self?.preferences.restSoundAndHaptics ?? true },
            onExpired: { [weak self] in self?.pushLiveStateToPhone(force: true) }
        )
        if restTimer.restTimerRemaining > lastRestTargetSeconds {
            lastRestTargetSeconds = restTimer.restTimerRemaining
        }
        pushLiveStateToPhone(force: true)
    }

    public func stopRestTimer(recordHistory: Bool = true, pushToPhone: Bool = true) {
        restTimer.stop(recordHistory: recordHistory)
        if pushToPhone && isWorkoutActive { pushLiveStateToPhone(force: true) }
    }

 // MARK: - Finish / Discard (Single HealthKit Writer Rule)

    public func requestFinishWorkout() {
        if totalCompletedSets == 0 {
            endWorkout(save: false)
            return
        }
        if preferences.promptPerceivedExertion {
            showAddEffortSheet = true
        } else {
            endWorkout(save: true, perceivedExertion: nil)
        }
    }

    public func finishWorkoutWithEffort(rpe: Int?) {
        if let rpe { pendingEffortRPE = rpe }
        showAddEffortSheet = false
        endWorkout(save: true, perceivedExertion: rpe)
    }

    public func endWorkout(save: Bool, perceivedExertion: Int? = nil, initiatedByPhone: Bool = false) {
        guard isWorkoutActive || healthController.hasActiveSessionOrBuilder else { return }
        simTask?.cancel()
        restTimer.stop(recordHistory: false)
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
        imuPipeline.stop()
        #if DEBUG
        isSimulatingSet = false
        #endif

        let finishedID = workoutID
        let finishedTitle = workoutTitle
        let finishedStart = startedAt ?? Date()
        let finishedEnd = Date()
        let finishedDuration = max(1, elapsedSeconds(at: finishedEnd))
        let fallbackHR = liveHeartRateBPM > 0 ? liveHeartRateBPM : nil
        let finishedAvgHR = healthController.averageHeartRateBPM ?? fallbackHR
        let finishedCalories = activeCalories > 0 ? activeCalories : nil
        let finishedZones = heartRateZones.hasData ? heartRateZones : nil
        let avgRest = averageRestSeconds
        let completedExercises: [WorkoutExerciseLog] = save ? loggedExercises.compactMap { ex in
            let doneSets = ex.sets.filter(\.isCompleted)
            guard !doneSets.isEmpty else { return nil }
            return WorkoutExerciseLog(id: ex.id, exerciseID: ex.exerciseID, exerciseName: ex.exerciseName, sets: doneSets, notes: ex.notes, supersetGroupID: ex.supersetGroupID)
        } : []

 // Single HealthKit writer: when iPhone initiates finish, iPhone writes the authoritative
 // HKWorkout (with RPE, notes & merged sets) while Watch cleanly discards its HK builder.
        let shouldWriteHK = save && !initiatedByPhone && !completedExercises.isEmpty && preferences.writeHealthWorkouts

        if save && !initiatedByPhone && !completedExercises.isEmpty {
            let completed = WorkoutSession(
                id: finishedID,
                title: finishedTitle,
                startedAt: finishedStart,
                endedAt: finishedEnd,
                exercises: completedExercises,
                averageHeartRateBPM: finishedAvgHR,
                activeCalories: finishedCalories,
                sourceWearable: "Apple Watch",
                perceivedExertion: perceivedExertion,
                heartRateZones: finishedZones,
                workoutCategory: .strength
            )
            syncClient.transferCompletedSession(completed)
            let effectiveVolKg = completed.completedEffectiveVolumeKg(
                dumbbellMode: preferences.dumbbellDisplayMode,
                catalog: catalog
            )
            let summarySnapshot = WatchWorkoutSummarySnapshot(
                id: finishedID,
                title: finishedTitle,
                durationSeconds: finishedDuration,
                totalVolumeKg: effectiveVolKg,
                completedSets: completed.totalSets,
                activeCalories: finishedCalories ?? 0,
                averageHeartRateBPM: finishedAvgHR,
                averageRestSeconds: avgRest,
                perceivedExertion: perceivedExertion
            )
            if showAddEffortSheet {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    self.lastWorkoutSummary = summarySnapshot
                }
            } else {
                lastWorkoutSummary = summarySnapshot
            }
        }

        healthController.finishOrDiscard(
            workoutID: finishedID,
            startedAt: finishedStart,
            endedAt: finishedEnd,
            shouldWriteHK: shouldWriteHK,
            perceivedExertion: perceivedExertion
        )

        isWorkoutActive = false
        isPaused = false
        isUnreconciledRemotePlaceholder = false
        pauseStartedAt = nil
        pendingDetection = nil
        showAddEffortSheet = false
        livePhase = .idle
        syncClient.markWorkoutTerminated(finishedID)
        kineticEngine.contextPrior = syncClient.cachedPreferences.contextPrior

        if !initiatedByPhone {
            let terminalStatus: WorkoutSyncLifecycleStatus = (save && !completedExercises.isEmpty) ? .finished : .discarded
            pushLiveStateToPhone(
                force: true,
                isLifecycleTransition: true,
                overrideStatus: terminalStatus,
                overridePerceivedExertion: perceivedExertion
            )
        }
        WKInterfaceDevice.current().play(.stop)
    }

 // MARK: - Internal Helpers & Live Telemetry

    func appendSet(
        exerciseID: String,
        exerciseName: String,
        weightKg: Double,
        reps: Int,
        setType: SetType,
        autoDetected: Bool,
        velocityMetrics: SetVelocityMetrics? = nil
    ) {
        let restToAttach = restTimer.consumeLastCompletedRestDuration()
        let hr = liveHeartRateBPM > 0 ? liveHeartRateBPM : nil
        let now = Date()
        func makeSet(index: Int) -> WorkoutSetLog {
            WorkoutSetLog(
                setIndex: index,
                weightKg: weightKg,
                reps: reps,
                setType: setType,
                restSeconds: restToAttach,
                detectedAutomatically: autoDetected,
                averageHeartRateBPM: hr,
                completedAt: now,
                isCompleted: true,
                velocityMetrics: velocityMetrics
            )
        }
        if let idx = loggedExercises.firstIndex(where: { $0.exerciseID == exerciseID }) {
            if let openIdx = loggedExercises[idx].sets.firstIndex(where: { !$0.isCompleted }) {
                loggedExercises[idx].sets[openIdx].weightKg = weightKg
                loggedExercises[idx].sets[openIdx].reps = reps
                loggedExercises[idx].sets[openIdx].setType = setType
                loggedExercises[idx].sets[openIdx].restSeconds = restToAttach ?? loggedExercises[idx].sets[openIdx].restSeconds
                loggedExercises[idx].sets[openIdx].detectedAutomatically = autoDetected
                loggedExercises[idx].sets[openIdx].averageHeartRateBPM = hr
                loggedExercises[idx].sets[openIdx].completedAt = now
                loggedExercises[idx].sets[openIdx].isCompleted = true
                loggedExercises[idx].sets[openIdx].velocityMetrics = velocityMetrics
            } else {
                loggedExercises[idx].sets.append(makeSet(index: loggedExercises[idx].sets.count + 1))
            }
        } else {
            loggedExercises.append(WorkoutExerciseLog(exerciseID: exerciseID, exerciseName: exerciseName, sets: [makeSet(index: 1)]))
        }
    }

    private func updateLivePhase(_ next: KineticEnginePhase) {
        switch (livePhase, next) {
        case (.idle, .idle): return
        case (.activeSet(let oldReps, _, _), .activeSet(let newReps, _, _)) where oldReps == newReps: return
        case (.resting(let oldRest), .resting(let newRest)) where Int(oldRest) == Int(newRest): return
        default: livePhase = next
        }
    }

    func handleIncomingFrame(_ frame: NormalizedIMUFrame, fromHardware: Bool) {
        guard isWorkoutActive, !isPaused else { return }
        #if DEBUG
        if fromHardware {
            hardwareIMUFrameCount += 1
            if isSimulatingSet { return }
        }
        #endif
        guard isAutoDetectActive else { return }

        let output = kineticEngine.process(frame: frame)
        updateLivePhase(output.phase)
        liveSignalEnergy = output.signalEnergy

        var repChanged = false
        if case .activeSet(let reps, _, _) = output.phase {
            if reps != lastPushedRepCount {
                lastPushedRepCount = reps
                repChanged = true
            }
        } else if lastPushedRepCount != -1 {
            lastPushedRepCount = -1
        }

        if let hr = frame.heartRateBPM { liveHeartRateBPM = hr }
        if output.repEvent != nil { WKInterfaceDevice.current().play(.click) }
        if let detected = output.completedSet {
            pendingDetection = detected
            pushLiveStateToPhone(force: true)
            WKInterfaceDevice.current().play(.notification)
        } else if repChanged {
            pushLiveStateToPhone(force: true)
        } else if Date().timeIntervalSince(lastLivePushAt) >= 1.5 {
            pushLiveStateToPhone(force: false)
        }
    }

    private func startElapsedTimer() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = Task { [weak self] in
            while let self, self.isWorkoutActive {
                if !self.isPaused {
                    self.elapsedSeconds = self.elapsedSeconds(at: Date())
                    if self.liveHeartRateBPM > 0 {
                        self.heartRateZones.add(seconds: 1, bpm: self.liveHeartRateBPM, maxHeartRateBPM: self.maxHeartRateBPM)
                    }
                }
                if Date().timeIntervalSince(self.lastLivePushAt) >= 2.0 {
                    self.pushLiveStateToPhone(force: false)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func persistCurrentPreferences() {
        syncClient.persistLocalPreferences(
            WatchSyncPreferencesPayload(
                weightUnit: weightUnit,
                preferences: preferences,
                maxHeartRateBPM: maxHeartRateBPM,
                contextPrior: syncClient.cachedPreferences.contextPrior,
                weeklyStats: weeklyStats
            )
        )
    }

    func applyPreferencesPayload(_ payload: WatchSyncPreferencesPayload) {
        weightUnit = payload.weightUnit
        preferences = payload.preferences
        maxHeartRateBPM = payload.maxHeartRateBPM
        if let stats = payload.weeklyStats {
            weeklyStats = stats
        }
        if !preferences.autoDetectEnabled {
            autoDetectionMode = .manual
        } else if autoDetectionMode == .manual {
            autoDetectionMode = templateExerciseIDs.isEmpty ? .freeform : .template
        }
        kineticEngine.useNeuralModels = (preferences.detectionEngineMode == .neuralAndMotion)
        kineticEngine.captureRawIMUCSV = preferences.captureLabeledIMU
        refreshWatchContextPrior()
    }
}
