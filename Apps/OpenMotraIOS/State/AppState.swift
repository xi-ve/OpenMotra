import Foundation
import SwiftUI
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

/// Central local-first application state for OpenMotra iOS.
@MainActor
@Observable
public final class OpenMotraAppState {
    public static let shared = OpenMotraAppState()

 // Persistent local snapshot
    public var sessions: [WorkoutSession] = []
    public var gyms: [GymProfile] = [.commercialGym, .homeDumbbells, .travelBodyweight]
    public var activeGymID: UUID = GymProfile.commercialGym.id
    public var templates: [WorkoutTemplate] = []
    public var customExercises: [ExerciseDefinition] = []
    public var recoveryOverrides: [MuscleGroup: MuscleRecoveryOverride] = [:]
    public var preferredUnit: WeightUnit = .kg
    public var appearanceMode: AppAppearanceMode = .light
    public var bookmarkedExerciseIDs: Set<String> = []
    public var userProfile: UserProfile = .default
    public var preferences: WorkoutPreferences = .default

 // Planner controls
    public var selectedGoal: TrainingSplitGoal = .smartAuto
    public var targetDurationMinutes: Int = 45
    public var adaptiveSeedOffset: Int = 0

 // Active workout state
    public var activeWorkout: WorkoutSession?
    public var activeTemplate: WorkoutTemplate?
    public var activeWorkoutElapsedSeconds: TimeInterval = 0
    public var isActiveWorkoutPaused: Bool = false
    public var activeAutoDetectionMode: AutoDetectionMode = .freeform
    public var expandedExerciseID: String?
    public var isWorkoutSheetPresented: Bool = false
    public var showPerceivedExertionSheet: Bool = false
    public var pendingFinishWorkout: WorkoutSession?
    public var lastCompletedWorkoutSummary: WorkoutSession?
    public var lastCompletedWorkoutPRs: [SessionPRHighlight] = []
    public var showWorkoutSummarySheet: Bool = false
    public var selectedHistorySession: WorkoutSession?
    public var lastImportFeedback: String?
    public var showSettingsSheet: Bool = false
    public var pendingReplacementTemplate: WorkoutTemplate?
    public var showReplaceActiveWorkoutAlert: Bool = false
    public var hasPendingReplacement: Bool = false
    public var showHealthSetupSheet: Bool = false
    public var lastHealthSyncFeedback: String?
    public var labeledIMUTraceCount: Int = 0
    public var calibrationRevision: Int = 0
    public var dataRevision: Int = 0
    @ObservationIgnored public var hasLoadedFromDisk: Bool = false
    @ObservationIgnored private var cachedRecoveryRevision: Int = -1
    @ObservationIgnored private var cachedRecoveryMap: [MuscleGroup: MuscleRecoveryStatus] = [:]
    @ObservationIgnored private var cachedPRRevision: Int = -1
    @ObservationIgnored private var cachedAllPRs: [ExercisePRSummary] = []

 // Live wearable state
    @ObservationIgnored public var livePhase: KineticEnginePhase = .idle
    @ObservationIgnored public var liveSignalEnergy: Double = 0
    public var liveHeartRateBPM: Double?
    public var pendingDetection: CompletedSetDetection?
    public var restTimerRemaining: Int = 0
    public var restTimerTotalSeconds: Int = 0
    public var isSimulatingSet: Bool = false
    public var selectedPlacement: SensorPlacement = .leftWrist

 // Services
    public let catalog = ExerciseCatalog.shared
    public let kineticProfile: PersonalKineticProfile
    public let kineticEngine: KineticEngine
    public let bleScanner = BLEWearableScanner()
    public let headphoneMotion = HeadphoneMotionAdapter()
    public let pocketMotion = PocketMotionAdapter()
    public let labeledIMUStore = LabeledIMUTraceStore()
    public let watchSync = WatchSyncCoordinator()
    public let healthKit = HealthKitManager()

    let store = LocalWorkoutStore()
    var restTimerTask: Task<Void, Never>?
    var workoutClockTask: Task<Void, Never>?
    var bleStreamTask: Task<Void, Never>?
    var simTask: Task<Void, Never>?
    var lastAppliedWatchRevision: Int64 = -1
    @ObservationIgnored var pausedAccumulatedSeconds: TimeInterval = 0
    @ObservationIgnored var pauseStartedAt: Date?
    @ObservationIgnored var activeWorkoutDeletedSetIDs: Set<UUID> = []
    @ObservationIgnored var activeWorkoutDeletedExerciseLogIDs: Set<UUID> = []
    @ObservationIgnored var activeWorkoutHRSamples: [HealthHeartRateSample] = []
    @ObservationIgnored var pendingFinishHRSamples: [HealthHeartRateSample] = []
    @ObservationIgnored var lastRecordedHRSampleAt: Date = .distantPast
    @ObservationIgnored var lastHealthSyncAt: Date = .distantPast
    @ObservationIgnored var activeHealthSyncTask: Task<Int, Never>?
    @ObservationIgnored var pendingHealthSyncForce: Bool = false
    @ObservationIgnored var pendingHealthSyncIgnoreThrottle: Bool = false
    @ObservationIgnored private var initialLoadTask: Task<Void, Never>?

    public init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let profileURL = docs.appendingPathComponent("personal_kinetic_profile.json")
        self.kineticProfile = PersonalKineticProfile(storageURL: profileURL)
        self.kineticEngine = KineticEngine(profile: kineticProfile)

        watchSync.onReceiveCompletedSession = { [weak self] watchSession in
            guard let self else { return }
            Task { @MainActor in
                if self.activeWorkout?.id == watchSession.id {
                    self.resetLocalWorkoutSessionState()
                }
                await self.saveCompletedSession(watchSession)
            }
        }
        watchSync.onReceiveLabeledIMUCSV = { [weak self] exID, csv in
            guard let self else { return }
            Task { @MainActor in
                self.saveLabeledIMUTrace(exerciseID: exID, csv: csv)
            }
        }
        watchSync.onReceiveLiveState = { [weak self] liveState, watchIsBehindIPhone in
            guard let self else { return }
            self.applyWatchLiveState(liveState, watchIsBehindIPhone: watchIsBehindIPhone)
        }

        initialLoadTask = Task {
            await loadFromDisk()
        }
    }

    public func waitUntilLoaded() async {
        await initialLoadTask?.value
    }

    public var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    public func syncWindowUserInterfaceStyle() {
        let style: UIUserInterfaceStyle
        switch appearanceMode {
        case .light: style = .light
        case .dark: style = .dark
        case .system: style = .unspecified
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    public func resetCalibration(for exerciseID: String) {
        kineticProfile.resetCalibration(for: exerciseID)
        calibrationRevision &+= 1
    }

    public func resetAllCalibrations() {
        kineticProfile.resetPersonalAdaptations()
        calibrationRevision &+= 1
    }

    public func exerciseOrFallback(id: String, name: String) -> ExerciseDefinition {
        if let existing = catalog.exercise(id: id) {
            return existing
        }
        return ExerciseDefinition(
            id: id,
            name: name.isEmpty ? id : name,
            primaryMuscles: [.chest],
            equipment: .machine,
            movementPattern: .horizontalPush,
            supportsAutoDetect: false
        )
    }

    public var activeGym: GymProfile {
        gyms.first(where: { $0.id == activeGymID }) ?? gyms.first ?? .commercialGym
    }

    public var recoveryMap: [MuscleGroup: MuscleRecoveryStatus] {
        if cachedRecoveryRevision == dataRevision && !cachedRecoveryMap.isEmpty {
            return cachedRecoveryMap
        }
        let computed = RecoveryEngine.calculate(
            sessions: sessions,
            catalog: catalog,
            overrides: recoveryOverrides
        )
        cachedRecoveryMap = computed
        cachedRecoveryRevision = dataRevision
        return computed
    }

    public var allExercisePRs: [ExercisePRSummary] {
        if cachedPRRevision == dataRevision {
            return cachedAllPRs
        }
        let computed = PREngine.allExercisePRs(sessions: sessions)
        cachedAllPRs = computed
        cachedPRRevision = dataRevision
        return computed
    }

    public var overallReadinessPercent: Int {
        systemicReadiness().combinedReadinessPercent
    }

    public var suggestedWorkout: WorkoutTemplate {
        AdaptiveWorkoutPlanner.generateWorkout(
            goal: selectedGoal,
            durationMinutes: targetDurationMinutes,
            recovery: recoveryMap,
            gym: activeGym,
            history: sessions,
            catalog: catalog,
            preferences: preferences,
            trainingGoal: userProfile.trainingGoal,
            experienceLevel: userProfile.experienceLevel,
            seedOffset: adaptiveSeedOffset
        )
    }

    public func regenerateAdaptiveSeed() {
        adaptiveSeedOffset += 1
    }

    public func preferredRestSeconds(for exerciseID: String) -> Int {
        catalog.exercise(id: exerciseID)?.defaultRestSeconds(preferences: preferences) ?? preferences.isolationRestSeconds
    }

    public func toggleBookmark(exerciseID: String) async {
        if bookmarkedExerciseIDs.contains(exerciseID) {
            bookmarkedExerciseIDs.remove(exerciseID)
        } else {
            bookmarkedExerciseIDs.insert(exerciseID)
        }
        await persist()
    }

    public func loadFromDisk() async {
        let snap = await store.loadSnapshot()
        sessions = snap.sessions
        gyms = snap.gyms
        activeGymID = snap.activeGymID
        templates = snap.templates
        customExercises = snap.customExercises
        recoveryOverrides = snap.overrides
        preferredUnit = snap.preferredUnit
        appearanceMode = snap.appearanceMode
        bookmarkedExerciseIDs = snap.bookmarkedExerciseIDs
        userProfile = snap.userProfile
        preferences = snap.preferences
        MotraTheme.selectedAccent = preferences.accentColor
        refreshKineticContext()

        for ex in customExercises {
            catalog.registerCustomExercise(ex)
        }

        if templates.isEmpty {
            templates = SampleWorkoutFixtures.defaultTemplates()
            await persist()
        }
        await autoImportInboxFiles()
        refreshLabeledIMUTraceCount()
        dataRevision &+= 1
        hasLoadedFromDisk = true
        syncWindowUserInterfaceStyle()
        pushSyncContextToWatch()
        await healthKit.refreshAuthorizationStatus()
        if healthKit.isAuthorized {
            startHealthKitObserver()
            await syncAppleHealth(force: false)
        }
        if (!healthKit.isAuthorized || healthKit.needsAuthorizationRequest) && !preferences.hasCompletedHealthSetup && healthKit.isSupported {
            #if DEBUG
            if !IOSDebugHarness.suppressesAutoHealthSetup {
                showHealthSetupSheet = true
            }
            #else
            showHealthSetupSheet = true
            #endif
        }
    }

    public func persist(pushToWatch: Bool = true) async {
        dataRevision &+= 1
        MotraTheme.selectedAccent = preferences.accentColor
        syncWindowUserInterfaceStyle()
        UIApplication.shared.isIdleTimerDisabled = activeWorkout != nil && preferences.keepScreenAwake
        syncAuxiliaryMotionSensors()
        refreshKineticContext()
        let snap = LocalWorkoutStore.Snapshot(
            sessions: sessions,
            gyms: gyms,
            activeGymID: activeGymID,
            templates: templates,
            overrides: recoveryOverrides,
            preferredUnit: preferredUnit,
            customExercises: customExercises,
            appearanceMode: appearanceMode,
            defaultRestSeconds: preferences.isolationRestSeconds,
            bookmarkedExerciseIDs: bookmarkedExerciseIDs,
            userProfile: userProfile,
            preferences: preferences
        )
        try? await store.saveSnapshot(snap)
        if pushToWatch {
            pushSyncContextToWatch()
        }
    }

    public func pushSyncContextToWatch() {
        let compactPrior = ExerciseContextPriorBuilder.buildCompactForWatch(
            gym: activeGym,
            history: sessions,
            catalog: catalog
        )
        let watchWeekly = WatchWeeklyStatsSnapshot.build(
            sessions: sessions,
            weeklyTarget: userProfile.weeklyWorkoutTarget,
            dumbbellMode: preferences.dumbbellDisplayMode,
            catalog: catalog
        )
        watchSync.pushTemplatesAndPreferences(
            templates: templates,
            unit: preferredUnit,
            preferences: preferences,
            maxHeartRateBPM: userProfile.maxHeartRateBPM,
            contextPrior: compactPrior,
            weeklyStats: watchWeekly
        )
    }

    public func personalizeTemplateWeights() async {
        for idx in templates.indices {
            for exIdx in templates[idx].exercises.indices {
                let item = templates[idx].exercises[exIdx]
                guard let def = catalog.exercise(id: item.exerciseID) else { continue }
                let rec = AdaptiveWorkoutPlanner.suggestSmartWeight(
                    for: def,
                    history: sessions,
                    gym: activeGym,
                    targetRepMin: item.targetRepMin,
                    targetRepMax: item.targetRepMax,
                    progressionStyle: preferences.progressionStyle,
                    enabled: true
                )
                templates[idx].exercises[exIdx].suggestedWeightKg = rec.recommendedWeightKg
            }
        }
        await persist()
    }

    public func autoImportInboxFiles() async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
        let importedDir = docs.appendingPathComponent("Imported", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return }
        let candidates = files.filter { ["xlsx", "csv", "json"].contains($0.pathExtension.lowercased()) }
        guard !candidates.isEmpty else { return }
        try? FileManager.default.createDirectory(at: importedDir, withIntermediateDirectories: true)

        var parsed: [WorkoutSession] = []
        var importedProgramTemplates = 0
        for fileURL in candidates {
            var handledAsProgram = false
            if fileURL.pathExtension.lowercased() == "json", let data = try? Data(contentsOf: fileURL) {
                switch await importProgramPack(data: data) {
                case .imported(let added, _):
                    importedProgramTemplates += added
                    handledAsProgram = true
                case .invalid:
                    handledAsProgram = true
                case .notAProgramPack:
                    break
                }
            }
            if !handledAsProgram, let summary = parseImportFile(at: fileURL) {
                parsed.append(contentsOf: summary.sessions)
            }
            let dest = importedDir.appendingPathComponent(fileURL.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: fileURL, to: dest)
        }
        let totalAdded = await ingestImportedSessions(parsed)
        if totalAdded > 0 {
            lastImportFeedback = totalAdded == 1 ? "Imported 1 workout" : "Imported \(totalAdded) workouts"
        } else if importedProgramTemplates > 0 {
            lastImportFeedback = importedProgramTemplates == 1 ? "Imported 1 program template" : "Imported \(importedProgramTemplates) program templates"
        }
    }

    public func logBodyWeight(_ weightKg: Double) async {
        let previous = userProfile.bodyWeightKg
        let weightChanged = abs(weightKg - previous) >= 0.05
        userProfile.bodyWeightKg = weightKg
        if userProfile.bodyWeightHistory.isEmpty || weightChanged {
            userProfile.bodyWeightHistory.append(BodyWeightEntry(date: Date(), weightKg: weightKg))
        }
        await persist()
        if weightChanged && preferences.syncBodyMetricsWithHealth {
            await healthKit.saveBodyWeight(kg: weightKg)
        }
    }

    public func clearAllLocalData() async {
        for session in sessions {
            recordDismissedHealthKitUUID(session.healthKitUUID)
        }
        sessions.removeAll()
        recoveryOverrides.removeAll()
        bookmarkedExerciseIDs.removeAll()
        lastImportFeedback = nil
        await persist()
    }

    public static var workoutPhotosDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("WorkoutPhotos", isDirectory: true)
    }

    public func saveWorkoutPhoto(data: Data, for sessionID: UUID? = nil) async -> String? {
        let dir = Self.workoutPhotosDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).jpg"
        let url = dir.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            if let sID = sessionID, let idx = sessions.firstIndex(where: { $0.id == sID }) {
                sessions[idx].photoFilenames.append(name)
                await persist()
            }
            return name
        } catch {
            return nil
        }
    }

 // MARK: - CRUD

    public func setAccentColor(_ accent: AppAccentColor) async {
        preferences.accentColor = accent
        MotraTheme.selectedAccent = accent
        await persist()
    }

    public func previousSetSummary(exerciseID: String, setIndex: Int) -> String {
        for session in sessions where !session.isCardioOnly {
            if let log = session.exercises.first(where: { $0.exerciseID == exerciseID }) {
                let done = log.sets.filter(\.isCompleted)
                let pool = done.isEmpty ? log.sets : done
                guard !pool.isEmpty else { continue }
                let idx = min(max(0, setIndex - 1), pool.count - 1)
                let s = pool[idx]
                let wt = preferredUnit.formattedGroupedValue(s.weightKg)
                return "\(wt)×\(s.reps)"
            }
        }
        return "-"
    }

    public func bestReadinessTemplate(using recoveryMap: [MuscleGroup: MuscleRecoveryStatus]? = nil) -> WorkoutTemplate? {
        guard !templates.isEmpty else { return nil }
        let map = recoveryMap ?? self.recoveryMap
        return templates.max { a, b in
            AdaptiveWorkoutPlanner.templateReadinessPercent(for: a, recovery: map, catalog: catalog)
                < AdaptiveWorkoutPlanner.templateReadinessPercent(for: b, recovery: map, catalog: catalog)
        }
    }

    public func saveTemplate(_ template: WorkoutTemplate) async {
        if let idx = templates.firstIndex(where: { $0.id == template.id }) {
            templates[idx] = template
        } else {
            templates.insert(template, at: 0)
        }
        await persist()
    }

    public func deleteTemplate(id: UUID) async {
        templates.removeAll { $0.id == id }
        await persist()
    }

    public func saveSuggestedAsTemplate() async {
        await saveTemplate(suggestedWorkout)
    }

    public func createCustomExercise(_ exercise: ExerciseDefinition) async {
        catalog.registerCustomExercise(exercise)
        customExercises.removeAll { $0.id == exercise.id }
        customExercises.append(exercise)
        await persist()
    }

    public func deleteCustomExercise(id: String) async {
        customExercises.removeAll { $0.id == id }
        catalog.removeCustomExercise(id: id)
        await persist()
    }

    public func deleteSession(id: UUID) async {
        if let removed = sessions.first(where: { $0.id == id }) {
            recordDismissedHealthKitUUID(removed.healthKitUUID)
        }
        sessions.removeAll { $0.id == id }
        await persist()
    }

    public func setRecoveryOverride(muscle: MuscleGroup, readinessPercent: Double?) async {
        if let val = readinessPercent {
            recoveryOverrides[muscle] = MuscleRecoveryOverride(muscle: muscle, readinessPercent: val, durationHours: 24)
        } else {
            recoveryOverrides.removeValue(forKey: muscle)
        }
        await persist()
    }

    public func selectGym(_ gym: GymProfile) async {
        activeGymID = gym.id
        await persist()
    }

    public func saveGym(_ gym: GymProfile) async {
        if let idx = gyms.firstIndex(where: { $0.id == gym.id }) {
            gyms[idx] = gym
        } else {
            gyms.append(gym)
        }
        activeGymID = gym.id
        await persist()
    }

    public func deleteGym(id: UUID) async {
        guard gyms.count > 1 else { return }
        gyms.removeAll { $0.id == id }
        if activeGymID == id, let first = gyms.first {
            activeGymID = first.id
        }
        await persist()
    }

    public func importMotraCSV(_ csvText: String) async -> Int {
        let summary = MotraCSVImporter.importCSV(csvText, defaultUnit: preferredUnit, catalog: catalog)
        let added = await ingestImportedSessions(summary.sessions)
        lastImportFeedback = added == 1 ? "Imported 1 workout" : "Imported \(added) workouts"
        return added
    }

    public func importFile(url: URL) async -> String {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "json", let data = try? Data(contentsOf: url) {
            switch await importProgramPack(data: data) {
            case .imported(let added, let skipped):
                let msg: String
                if added > 0 {
                    msg = added == 1 ? "Imported 1 program template" : "Imported \(added) program templates"
                } else if skipped > 0 {
                    msg = "Program templates already in library"
                } else {
                    msg = "No templates found in program pack"
                }
                lastImportFeedback = msg
                return msg
            case .invalid(let reason):
                lastImportFeedback = reason
                return reason
            case .notAProgramPack:
                break
            }
        }
        guard let summary = parseImportFile(at: url) else {
            let msg = "Could not read file"
            lastImportFeedback = msg
            return msg
        }
        let added = await ingestImportedSessions(summary.sessions)
        let msg = added == 1 ? "Imported 1 workout" : "Imported \(added) workouts"
        lastImportFeedback = msg
        return msg
    }

    private func parseImportFile(at url: URL) -> MotraImportSummary? {
        let ext = url.pathExtension.lowercased()
        if ext == "xlsx", let data = try? Data(contentsOf: url) {
            return MotraCSVImporter.importXLSX(data, defaultUnit: preferredUnit, catalog: catalog)
        } else if ext == "json", let data = try? Data(contentsOf: url) {
            return MotraCSVImporter.importJSON(data)
        } else if let text = try? String(contentsOf: url, encoding: .utf8) {
            return MotraCSVImporter.importCSV(text, defaultUnit: preferredUnit, catalog: catalog)
        }
        return nil
    }

    private func ingestImportedSessions(_ imported: [WorkoutSession]) async -> Int {
        let dedup = MotraCSVImporter.deduplicate(imported, against: sessions)
        if !dedup.unique.isEmpty {
            sessions.insert(contentsOf: dedup.unique, at: 0)
            sessions.sort { $0.startedAt > $1.startedAt }
            await persist()
        }
        return dedup.unique.count
    }

    #if DEBUG
    public func loadSampleHistory() async {
        let seeded = SampleWorkoutFixtures.sampleHistory(gymID: activeGym.id)
        sessions = (seeded + sessions).sorted { $0.startedAt > $1.startedAt }
        await persist()
    }
    #endif
}
