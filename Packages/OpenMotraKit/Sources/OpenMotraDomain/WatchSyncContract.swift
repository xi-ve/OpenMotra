import Foundation
import OpenKineticCore
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

public enum LiveWorkoutPhaseKind: String, Codable, Sendable, Equatable {
    case idle
    case active
    case resting

    public static func from(_ phase: KineticEnginePhase) -> (kind: LiveWorkoutPhaseKind, activeReps: Int) {
        switch phase {
        case .idle:
            return (.idle, 0)
        case .activeSet(let reps, _, _):
            return (.active, reps)
        case .resting:
            return (.resting, 0)
        }
    }
}

public enum AutoDetectionMode: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case freeform
    case template
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .freeform: return "Freeform"
        case .template: return "Template"
        case .manual: return "Manual (Off)"
        }
    }

    public var subtitle: String {
        switch self {
        case .freeform: return "Detect all exercises"
        case .template: return "Workout exercises only"
        case .manual: return "Log sets manually"
        }
    }
}

/// Explicit monotonic lifecycle state carried inside every `WatchLiveWorkoutState` snapshot.
/// Collapses legacy separate start/pause/resume/finish/discard commands and live heartbeats
/// into one versioned source of truth.
public enum WorkoutSyncLifecycleStatus: String, Codable, Sendable, Equatable {
    case active
    case paused
    case finished
    case discarded

    public var isOngoing: Bool {
        self == .active || self == .paused
    }

    public var isTerminated: Bool {
        self == .finished || self == .discarded
    }
}

public enum WatchSyncOrigin: String, Codable, Sendable, Equatable {
    case watch
    case iphone
}

/// Single versioned wire snapshot mirrored between Apple Watch and iPhone over WatchConnectivity.
/// Carries lifecycle status, live metrics, exercise/set state, explicit deletion tombstones,
/// UI-focused `activeExerciseID`, and explicit manual `lockedExerciseID` (distinct from UI focus).
public struct WatchLiveWorkoutState: Codable, Sendable, Equatable {
    public var workoutID: UUID
    public var revision: Int64
    public var lifecycleStatus: WorkoutSyncLifecycleStatus
    public var autoDetectionMode: AutoDetectionMode
    public var workoutTitle: String
    public var startedAt: Date?
    public var elapsedSeconds: TimeInterval
    public var phaseKind: LiveWorkoutPhaseKind
    public var activeReps: Int
    public var signalEnergy: Double
    public var heartRateBPM: Double?
    public var activeCalories: Double
 /// Currently highlighted/expanded exercise in UI (does NOT lock CoreML auto-detection).
    public var activeExerciseID: String?
 /// Explicit manual exercise lock set by the user (locks CoreML when non-nil).
    public var lockedExerciseID: String?
    public var targetSetsByID: [String: Int]
    public var perceivedExertion: Int?
    public var deletedSetIDs: Set<UUID>
    public var deletedExerciseLogIDs: Set<UUID>
    public var restTimerRemaining: Int
    public var loggedExercises: [WorkoutExerciseLog]
    public var sender: WatchSyncOrigin
    public var updatedAt: Date

    public var isActive: Bool {
        lifecycleStatus.isOngoing
    }

    public var isPaused: Bool {
        lifecycleStatus == .paused
    }

    public init(
        workoutID: UUID = UUID(),
        revision: Int64 = 0,
        lifecycleStatus: WorkoutSyncLifecycleStatus = .active,
        autoDetectionMode: AutoDetectionMode = .freeform,
        workoutTitle: String = "Just Lift",
        startedAt: Date? = nil,
        elapsedSeconds: TimeInterval = 0,
        phaseKind: LiveWorkoutPhaseKind = .idle,
        activeReps: Int = 0,
        signalEnergy: Double = 0,
        heartRateBPM: Double? = nil,
        activeCalories: Double = 0,
        activeExerciseID: String? = nil,
        lockedExerciseID: String? = nil,
        targetSetsByID: [String: Int] = [:],
        perceivedExertion: Int? = nil,
        deletedSetIDs: Set<UUID> = [],
        deletedExerciseLogIDs: Set<UUID> = [],
        restTimerRemaining: Int = 0,
        loggedExercises: [WorkoutExerciseLog] = [],
        sender: WatchSyncOrigin = .watch,
        updatedAt: Date = Date()
    ) {
        self.workoutID = workoutID
        self.revision = revision
        self.lifecycleStatus = lifecycleStatus
        self.autoDetectionMode = autoDetectionMode
        self.workoutTitle = workoutTitle
        self.startedAt = startedAt
        self.elapsedSeconds = elapsedSeconds
        self.phaseKind = phaseKind
        self.activeReps = activeReps
        self.signalEnergy = signalEnergy
        self.heartRateBPM = heartRateBPM
        self.activeCalories = activeCalories
        self.activeExerciseID = activeExerciseID
        self.lockedExerciseID = lockedExerciseID
        self.targetSetsByID = targetSetsByID
        self.perceivedExertion = perceivedExertion
        self.deletedSetIDs = deletedSetIDs
        self.deletedExerciseLogIDs = deletedExerciseLogIDs
        self.restTimerRemaining = restTimerRemaining
        self.loggedExercises = loggedExercises
        self.sender = sender
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case workoutID, revision, lifecycleStatus, isActive, isPaused
        case autoDetectionMode, workoutTitle, startedAt, elapsedSeconds
        case phaseKind, activeReps, signalEnergy, heartRateBPM, activeCalories
        case activeExerciseID, lockedExerciseID, targetSetsByID, perceivedExertion
        case deletedSetIDs, deletedExerciseLogIDs, restTimerRemaining, loggedExercises
        case sender, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workoutID = try c.decodeIfPresent(UUID.self, forKey: .workoutID) ?? UUID()
        self.revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        if let explicit = try c.decodeIfPresent(WorkoutSyncLifecycleStatus.self, forKey: .lifecycleStatus) {
            self.lifecycleStatus = explicit
        } else {
            let legacyActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
            let legacyPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
            self.lifecycleStatus = legacyActive ? (legacyPaused ? .paused : .active) : .discarded
        }
        self.autoDetectionMode = try c.decodeIfPresent(AutoDetectionMode.self, forKey: .autoDetectionMode) ?? .freeform
        self.workoutTitle = try c.decodeIfPresent(String.self, forKey: .workoutTitle) ?? "Just Lift"
        self.startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        self.elapsedSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .elapsedSeconds) ?? 0
        self.phaseKind = try c.decodeIfPresent(LiveWorkoutPhaseKind.self, forKey: .phaseKind) ?? .idle
        self.activeReps = try c.decodeIfPresent(Int.self, forKey: .activeReps) ?? 0
        self.signalEnergy = try c.decodeIfPresent(Double.self, forKey: .signalEnergy) ?? 0
        self.heartRateBPM = try c.decodeIfPresent(Double.self, forKey: .heartRateBPM)
        self.activeCalories = try c.decodeIfPresent(Double.self, forKey: .activeCalories) ?? 0
        self.activeExerciseID = try c.decodeIfPresent(String.self, forKey: .activeExerciseID)
        self.lockedExerciseID = try c.decodeIfPresent(String.self, forKey: .lockedExerciseID)
        self.targetSetsByID = try c.decodeIfPresent([String: Int].self, forKey: .targetSetsByID) ?? [:]
        self.perceivedExertion = try c.decodeIfPresent(Int.self, forKey: .perceivedExertion)
        self.deletedSetIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .deletedSetIDs) ?? []
        self.deletedExerciseLogIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .deletedExerciseLogIDs) ?? []
        self.restTimerRemaining = try c.decodeIfPresent(Int.self, forKey: .restTimerRemaining) ?? 0
        self.loggedExercises = try c.decodeIfPresent([WorkoutExerciseLog].self, forKey: .loggedExercises) ?? []
        self.sender = try c.decodeIfPresent(WatchSyncOrigin.self, forKey: .sender) ?? .watch
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workoutID, forKey: .workoutID)
        try c.encode(revision, forKey: .revision)
        try c.encode(lifecycleStatus, forKey: .lifecycleStatus)
        try c.encode(isActive, forKey: .isActive)
        try c.encode(isPaused, forKey: .isPaused)
        try c.encode(autoDetectionMode, forKey: .autoDetectionMode)
        try c.encode(workoutTitle, forKey: .workoutTitle)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encode(elapsedSeconds, forKey: .elapsedSeconds)
        try c.encode(phaseKind, forKey: .phaseKind)
        try c.encode(activeReps, forKey: .activeReps)
        try c.encode(signalEnergy, forKey: .signalEnergy)
        try c.encodeIfPresent(heartRateBPM, forKey: .heartRateBPM)
        try c.encode(activeCalories, forKey: .activeCalories)
        try c.encodeIfPresent(activeExerciseID, forKey: .activeExerciseID)
        try c.encodeIfPresent(lockedExerciseID, forKey: .lockedExerciseID)
        if !targetSetsByID.isEmpty { try c.encode(targetSetsByID, forKey: .targetSetsByID) }
        try c.encodeIfPresent(perceivedExertion, forKey: .perceivedExertion)
        if !deletedSetIDs.isEmpty { try c.encode(deletedSetIDs, forKey: .deletedSetIDs) }
        if !deletedExerciseLogIDs.isEmpty { try c.encode(deletedExerciseLogIDs, forKey: .deletedExerciseLogIDs) }
        try c.encode(restTimerRemaining, forKey: .restTimerRemaining)
        try c.encode(loggedExercises, forKey: .loggedExercises)
        try c.encode(sender, forKey: .sender)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public var totalCompletedSets: Int {
        loggedExercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
    }

 /// Merges exercises across iPhone and Apple Watch while respecting instance-UUID deletion tombstones
 /// (`deletedSetIDs` & `deletedExerciseLogIDs`), so deleting/swapping an exercise instance never
 /// blocks re-adding a fresh instance of that exercise later in the same workout.
    public static func mergedExercises(
        local: [WorkoutExerciseLog],
        remote: [WorkoutExerciseLog],
        deletedSetIDs: Set<UUID> = [],
        deletedExerciseLogIDs: Set<UUID> = [],
        preferRemoteValues: Bool = true
    ) -> [WorkoutExerciseLog] {
        func filterDeleted(_ list: [WorkoutExerciseLog]) -> [WorkoutExerciseLog] {
            list.compactMap { ex in
                guard !deletedExerciseLogIDs.contains(ex.id) else { return nil }
                var copy = ex
                if !deletedSetIDs.isEmpty {
                    copy.sets.removeAll { deletedSetIDs.contains($0.id) }
                }
                for i in copy.sets.indices { copy.sets[i].setIndex = i + 1 }
                return copy
            }
        }

        let cleanLocal = filterDeleted(local)
        let cleanRemote = filterDeleted(remote)
        guard !cleanRemote.isEmpty else { return cleanLocal }
        guard !cleanLocal.isEmpty else { return cleanRemote }

        var result = cleanLocal
        for rEx in cleanRemote {
            if let idx = result.firstIndex(where: { $0.exerciseID == rEx.exerciseID }) {
                var merged = result[idx]
                if merged.notes == nil, let n = rEx.notes { merged.notes = n }
                if merged.supersetGroupID == nil, let g = rEx.supersetGroupID { merged.supersetGroupID = g }
                var setsByID: [UUID: WorkoutSetLog] = Dictionary(uniqueKeysWithValues: merged.sets.map { ($0.id, $0) })
                var orderedIDs: [UUID] = merged.sets.map(\.id)

                for rSet in rEx.sets {
                    if let existing = setsByID[rSet.id] {
                        if preferRemoteValues || (rSet.isCompleted && !existing.isCompleted) {
                            setsByID[rSet.id] = rSet
                        }
                    } else if rSet.isCompleted,
                              let openSlotIdx = orderedIDs.firstIndex(where: { id in
                                  guard let s = setsByID[id] else { return false }
                                  return !s.isCompleted && s.setType == rSet.setType
                              }) {
                        let oldID = orderedIDs[openSlotIdx]
                        setsByID.removeValue(forKey: oldID)
                        setsByID[rSet.id] = rSet
                        orderedIDs[openSlotIdx] = rSet.id
                    } else {
                        setsByID[rSet.id] = rSet
                        orderedIDs.append(rSet.id)
                    }
                }
                var finalSets = orderedIDs.compactMap { setsByID[$0] }
                for i in finalSets.indices { finalSets[i].setIndex = i + 1 }
                merged.sets = finalSets
                result[idx] = merged
            } else {
                result.append(rEx)
            }
        }
        return result
    }
}

// MARK: - Pure Shared Sync Reconciler (Unit-Tested & Used by Both iOS and Watch)

public struct LocalWorkoutSyncContext: Sendable, Equatable {
    public var isWorkoutActive: Bool
    public var workoutID: UUID?
    public var startedAt: Date?
    public var totalCompletedSets: Int
 /// True only when Watch booted via `HKHealthStore.startWatchApp` with a temporary local UUID
 /// before receiving iPhone's authoritative `workoutID`.
    public var isUnreconciledRemotePlaceholder: Bool
    public var terminatedWorkoutDates: [UUID: Date]

    public init(
        isWorkoutActive: Bool,
        workoutID: UUID?,
        startedAt: Date? = nil,
        totalCompletedSets: Int = 0,
        isUnreconciledRemotePlaceholder: Bool = false,
        terminatedWorkoutDates: [UUID: Date] = [:]
    ) {
        self.isWorkoutActive = isWorkoutActive
        self.workoutID = workoutID
        self.startedAt = startedAt
        self.totalCompletedSets = totalCompletedSets
        self.isUnreconciledRemotePlaceholder = isUnreconciledRemotePlaceholder
        self.terminatedWorkoutDates = terminatedWorkoutDates
    }
}

public enum WorkoutSyncReconciliationAction: Sendable, Equatable {
    case ignore
    case startRemote(WatchLiveWorkoutState)
    case adoptRemoteWorkoutID(WatchLiveWorkoutState)
    case updateActive(WatchLiveWorkoutState)
    case terminate(workoutID: UUID, save: Bool, perceivedExertion: Int?)
}

/// Deterministic, side-effect-free Phone <-> Watch workout lifecycle reconciler.
/// Enforces strict workoutID identity and terminated-workout tombstones so delayed
/// endings can never kill a newly started workout and stale heartbeats can never resurrect an ended one.
public enum WorkoutSyncReconciler {
    public static let tombstoneTTL: TimeInterval = 15 * 60
    public static let remoteStartMaxAge: TimeInterval = 10 * 60

    public static func prunedTombstones(_ map: [UUID: Date], now: Date = Date()) -> [UUID: Date] {
        map.filter { now.timeIntervalSince($0.value) <= tombstoneTTL }
    }

    public static func isTerminated(_ workoutID: UUID, in map: [UUID: Date], now: Date = Date()) -> Bool {
        guard let ts = map[workoutID] else { return false }
        return now.timeIntervalSince(ts) <= tombstoneTTL
    }

    public static func reconcile(
        local: LocalWorkoutSyncContext,
        incoming: WatchLiveWorkoutState,
        allowAutoStartFromRemote: Bool,
        allowAdoptWhenIdleSets: Bool = false,
        now: Date = Date()
    ) -> WorkoutSyncReconciliationAction {
        let age = now.timeIntervalSince(incoming.updatedAt)

 // 1. Incoming terminal state (.finished / .discarded)
        if incoming.lifecycleStatus.isTerminated {
            guard local.isWorkoutActive, let localID = local.workoutID else {
                return .ignore
            }
            let exactMatch = (incoming.workoutID == localID)
            let placeholderMatch = local.isUnreconciledRemotePlaceholder
                && local.totalCompletedSets == 0
                && (local.startedAt.map { $0 <= incoming.updatedAt.addingTimeInterval(5) } ?? false)
            guard exactMatch || placeholderMatch else {
 // Never kill an unrelated newly started workout!
                return .ignore
            }
            return .terminate(
                workoutID: incoming.workoutID,
                save: incoming.lifecycleStatus == .finished,
                perceivedExertion: incoming.perceivedExertion
            )
        }

 // 2. Incoming ongoing state (.active / .paused): reject tombstoned workouts unconditionally!
        if isTerminated(incoming.workoutID, in: local.terminatedWorkoutDates, now: now) {
            return .ignore
        }

 // 3. Local is idle -> optionally auto-start from fresh remote ongoing snapshot (Watch side)
        if !local.isWorkoutActive {
            guard allowAutoStartFromRemote, age <= remoteStartMaxAge else {
                return .ignore
            }
            return .startRemote(incoming)
        }

 // 4. Local is active: exact workoutID match updates in place
        if local.workoutID == incoming.workoutID {
            return .updateActive(incoming)
        }

 // 5. Local is active with a different workoutID: adopt ONLY if unreconciled placeholder
 // or explicitly permitted idle-sets handoff (e.g., iPhone had 0 completed sets and Watch logged sets)
        if local.isUnreconciledRemotePlaceholder && local.totalCompletedSets == 0 && age <= remoteStartMaxAge {
            return .adoptRemoteWorkoutID(incoming)
        }
        if allowAdoptWhenIdleSets && local.totalCompletedSets == 0 && incoming.totalCompletedSets > 0 && age <= remoteStartMaxAge {
            return .adoptRemoteWorkoutID(incoming)
        }

        return .ignore
    }
}

public enum WatchLinkState: Sendable, Equatable {
    case unsupported
    case notPaired
    case appNotInstalled
    case paired
    case connected
    case liveWorkout(WatchLiveWorkoutState)

    public var statusText: String {
        switch self {
        case .unsupported: return "Unavailable"
        case .notPaired: return "Not Paired"
        case .appNotInstalled: return "Not Installed"
        case .paired: return "Paired"
        case .connected: return "Connected"
        case .liveWorkout: return "Active"
        }
    }

    public var isConnected: Bool {
        switch self {
        case .connected, .liveWorkout: return true
        default: return false
        }
    }

    public var isAppInstalled: Bool {
        switch self {
        case .paired, .connected, .liveWorkout: return true
        default: return false
        }
    }
}

/// Compact weekly & lifetime lifting stats synced from iPhone to Apple Watch for the
/// Watch Home weekly bronze bar chart (`X WORKOUTS THIS WEEK`) and Total Weight display.
public struct WatchWeeklyStatsSnapshot: Codable, Sendable, Equatable {
    public var workoutsThisWeek: Int
    public var weeklyTarget: Int
 /// 7 daily volumes in kg ordered Monday (0) through Sunday (6).
    public var dailyVolumeKg: [Double]
    public var weeklyVolumeKg: Double
    public var lifetimeVolumeKg: Double
    public var totalWorkouts: Int

    public init(
        workoutsThisWeek: Int = 0,
        weeklyTarget: Int = 4,
        dailyVolumeKg: [Double] = Array(repeating: 0, count: 7),
        weeklyVolumeKg: Double = 0,
        lifetimeVolumeKg: Double = 0,
        totalWorkouts: Int = 0
    ) {
        self.workoutsThisWeek = max(0, workoutsThisWeek)
        self.weeklyTarget = max(1, min(7, weeklyTarget))
        let padded = dailyVolumeKg.prefix(7).map { $0.isFinite ? max(0, $0) : 0 }
        self.dailyVolumeKg = padded.count == 7 ? padded : (padded + Array(repeating: 0, count: 7 - padded.count))
        self.weeklyVolumeKg = weeklyVolumeKg.isFinite ? max(0, weeklyVolumeKg) : 0
        self.lifetimeVolumeKg = lifetimeVolumeKg.isFinite ? max(0, lifetimeVolumeKg) : 0
        self.totalWorkouts = max(0, totalWorkouts)
    }

    public static func build(
        sessions: [WorkoutSession],
        weeklyTarget: Int,
        dumbbellMode: DumbbellWeightMode,
        catalog: ExerciseCatalog = .shared,
        now: Date = Date()
    ) -> WatchWeeklyStatsSnapshot {
        var cal = Calendar(identifier: .iso8601)
        cal.firstWeekday = 2 // Monday
        let startOfWeek = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)

        var weekCount = 0
        var dailyVol = Array(repeating: 0.0, count: 7)
        var weekVol = 0.0
        var totalVol = 0.0

        for s in sessions {
            let vol = s.exercises.reduce(0.0) { acc, ex in
                acc + ex.completedEffectiveVolumeKg(dumbbellMode: dumbbellMode, catalog: catalog)
            }
            if vol.isFinite && vol > 0 {
                totalVol += vol
            }
            if s.startedAt >= startOfWeek && s.startedAt <= now.addingTimeInterval(3600) {
                weekCount += 1
                let weekday = cal.component(.weekday, from: s.startedAt) // Sun=1, Mon=2..Sat=7
                let monIdx = (weekday + 5) % 7
                if vol.isFinite && vol > 0 {
                    dailyVol[monIdx] += vol
                    weekVol += vol
                } else {
 // Record minimal visible bar height indicator via 1.0 kg marker if bodyweight/cardio session
                    dailyVol[monIdx] = max(dailyVol[monIdx], 1.0)
                }
            }
        }

        return WatchWeeklyStatsSnapshot(
            workoutsThisWeek: weekCount,
            weeklyTarget: weeklyTarget,
            dailyVolumeKg: dailyVol,
            weeklyVolumeKg: weekVol,
            lifetimeVolumeKg: totalVol,
            totalWorkouts: sessions.count
        )
    }
}

public struct WatchSyncPreferencesPayload: Codable, Sendable, Equatable {
    public var weightUnit: WeightUnit
    public var preferences: WorkoutPreferences
    public var maxHeartRateBPM: Int
 /// Optional compact gym + history Bayesian prior synced from iPhone to Apple Watch.
    public var contextPrior: ExerciseContextPrior?
 /// Optional weekly workouts + total weight summary synced from iPhone for Watch Home.
    public var weeklyStats: WatchWeeklyStatsSnapshot?

    public init(
        weightUnit: WeightUnit = .kg,
        preferences: WorkoutPreferences = .default,
        maxHeartRateBPM: Int = 190,
        contextPrior: ExerciseContextPrior? = nil,
        weeklyStats: WatchWeeklyStatsSnapshot? = nil
    ) {
        self.weightUnit = weightUnit
        self.preferences = preferences
        self.maxHeartRateBPM = max(140, min(220, maxHeartRateBPM))
        self.contextPrior = contextPrior
        self.weeklyStats = weeklyStats
    }

    private enum CodingKeys: String, CodingKey {
        case weightUnit, preferences, maxHeartRateBPM, contextPrior, weeklyStats
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.weightUnit = try c.decodeIfPresent(WeightUnit.self, forKey: .weightUnit) ?? .kg
        self.preferences = try c.decodeIfPresent(WorkoutPreferences.self, forKey: .preferences) ?? .default
        self.maxHeartRateBPM = max(140, min(220, try c.decodeIfPresent(Int.self, forKey: .maxHeartRateBPM) ?? 190))
        self.contextPrior = try c.decodeIfPresent(ExerciseContextPrior.self, forKey: .contextPrior)
        self.weeklyStats = try c.decodeIfPresent(WatchWeeklyStatsSnapshot.self, forKey: .weeklyStats)
    }
}

public struct WatchWireEnvelope: Sendable {
    public var ack: Bool
    public var pingTimestamp: Double?
    public var pongTimestamp: Double?
    public var requestsTemplates: Bool
    public var lastAppliedIPhoneRevision: Int64?
    public var templates: [WorkoutTemplate]?
    public var preferencesPayload: WatchSyncPreferencesPayload?
    public var liveState: WatchLiveWorkoutState?
    public var completedSession: WorkoutSession?

    public init(
        ack: Bool = false,
        pingTimestamp: Double? = nil,
        pongTimestamp: Double? = nil,
        requestsTemplates: Bool = false,
        lastAppliedIPhoneRevision: Int64? = nil,
        templates: [WorkoutTemplate]? = nil,
        preferencesPayload: WatchSyncPreferencesPayload? = nil,
        liveState: WatchLiveWorkoutState? = nil,
        completedSession: WorkoutSession? = nil
    ) {
        self.ack = ack
        self.pingTimestamp = pingTimestamp
        self.pongTimestamp = pongTimestamp
        self.requestsTemplates = requestsTemplates
        self.lastAppliedIPhoneRevision = lastAppliedIPhoneRevision
        self.templates = templates
        self.preferencesPayload = preferencesPayload
        self.liveState = liveState
        self.completedSession = completedSession
    }
}

public enum WatchWireCodec {
    private enum WireKey: String {
        case ack
        case pingTS = "ping_ts"
        case pongTS = "pong_ts"
        case requestTemplates = "request_templates"
        case lastIPhoneRev = "last_iphone_rev"
        case iphoneRev = "iphone_rev"
        case templatesJSON = "templates_json"
        case preferencesJSON = "preferences_json"
        case weightUnit = "weight_unit"
        case liveWorkoutStateJSON = "live_workout_state_json"
        case completedSessionJSON = "completed_session_json"
        case fileKind = "kind"
        case exerciseID = "exercise_id"
        case updatedAt = "updated_at"
    }

    private static let labeledIMUFileKind = "labeled_imu"

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encodeTemplatesData(_ templates: [WorkoutTemplate]) -> Data? {
        try? makeEncoder().encode(templates)
    }

    public static func encodePreferencesData(_ payload: WatchSyncPreferencesPayload) -> Data? {
        try? makeEncoder().encode(payload)
    }

    public static func encodeLiveStateData(_ state: WatchLiveWorkoutState) -> Data? {
        var compact = state
        compact.loggedExercises = state.loggedExercises.map { $0.compactForWatchSync() }
        return try? makeEncoder().encode(compact)
    }

    public static func encodeCanonicalApplicationContext(
        templatesData: Data?,
        preferencesData: Data?,
        weightUnit: WeightUnit,
        liveStateData: Data?,
        liveStateRevision: Int64,
        updatedAt: Date = Date()
    ) -> [String: Any] {
        var payload = encodeTemplatesContext(
            templatesData: templatesData,
            preferencesData: preferencesData,
            weightUnit: weightUnit,
            updatedAt: updatedAt
        )
        if let liveStateData {
            payload[WireKey.liveWorkoutStateJSON.rawValue] = liveStateData
            payload[WireKey.iphoneRev.rawValue] = liveStateRevision
        }
        return payload
    }

    public static func encodeTemplatesContext(
        templatesData: Data?,
        preferencesData: Data?,
        weightUnit: WeightUnit,
        updatedAt: Date = Date()
    ) -> [String: Any] {
        var payload: [String: Any] = [
            WireKey.weightUnit.rawValue: weightUnit.rawValue,
            WireKey.updatedAt.rawValue: updatedAt.timeIntervalSince1970,
        ]
        if let templatesData {
            payload[WireKey.templatesJSON.rawValue] = templatesData
        }
        if let preferencesData {
            payload[WireKey.preferencesJSON.rawValue] = preferencesData
        }
        return payload
    }

    public static func encodeLiveStatePayload(
        data: Data,
        revision: Int64,
        requestsTemplates: Bool = false,
        lastAppliedIPhoneRevision: Int64? = nil
    ) -> [String: Any] {
        var payload: [String: Any] = [
            WireKey.liveWorkoutStateJSON.rawValue: data,
            WireKey.iphoneRev.rawValue: revision,
            WireKey.updatedAt.rawValue: Date().timeIntervalSince1970,
        ]
        if requestsTemplates {
            payload[WireKey.requestTemplates.rawValue] = true
        }
        if let lastAppliedIPhoneRevision {
            payload[WireKey.lastIPhoneRev.rawValue] = lastAppliedIPhoneRevision
        }
        return payload
    }

    public static func encodeSyncRequest(
        pingTimestamp: Double,
        lastAppliedIPhoneRevision: Int64,
        requestsTemplates: Bool = true
    ) -> [String: Any] {
        var payload: [String: Any] = [
            WireKey.pingTS.rawValue: pingTimestamp,
            WireKey.lastIPhoneRev.rawValue: lastAppliedIPhoneRevision,
        ]
        if requestsTemplates {
            payload[WireKey.requestTemplates.rawValue] = true
        }
        return payload
    }

    public static func encodePing(timestamp: Double) -> [String: Any] {
        [WireKey.pingTS.rawValue: timestamp]
    }

    public static func encodeCompletedSession(_ session: WorkoutSession) -> [String: Any]? {
        guard let data = try? makeEncoder().encode(session) else { return nil }
        return [WireKey.completedSessionJSON.rawValue: data]
    }

 /// Encodes WatchConnectivity `transferFile` metadata for a confirmed 50 Hz labeled IMU CSV trace.
    public static func encodeLabeledIMUFileMetadata(exerciseID: String) -> [String: Any] {
        [
            WireKey.fileKind.rawValue: labeledIMUFileKind,
            WireKey.exerciseID.rawValue: exerciseID,
        ]
    }

 /// Decodes WatchConnectivity `transferFile` metadata; returns the exercise ID iff the file is a labeled IMU trace.
    public static func decodeLabeledIMUFileMetadata(_ metadata: [String: Any]?) -> String? {
        guard let meta = metadata,
              (meta[WireKey.fileKind.rawValue] as? String) == labeledIMUFileKind else {
            return nil
        }
        return (meta[WireKey.exerciseID.rawValue] as? String) ?? "unlabeled"
    }

    public static func makeReply(
        pingTimestamp: Double?,
        templatesData: Data? = nil,
        preferencesData: Data? = nil,
        weightUnitRaw: String? = nil,
        liveStateData: Data? = nil,
        liveStateRevision: Int64? = nil
    ) -> [String: Any] {
        var reply: [String: Any] = [WireKey.ack.rawValue: true]
        if let pingTimestamp {
            reply[WireKey.pongTS.rawValue] = pingTimestamp
        }
        if let templatesData {
            reply[WireKey.templatesJSON.rawValue] = templatesData
        }
        if let preferencesData {
            reply[WireKey.preferencesJSON.rawValue] = preferencesData
        }
        if let weightUnitRaw {
            reply[WireKey.weightUnit.rawValue] = weightUnitRaw
        }
        if let liveStateData, let liveStateRevision {
            reply[WireKey.liveWorkoutStateJSON.rawValue] = liveStateData
            reply[WireKey.iphoneRev.rawValue] = liveStateRevision
        }
        return reply
    }

    public static func rawRequestsTemplates(_ raw: [String: Any]) -> Bool {
        (raw[WireKey.requestTemplates.rawValue] as? Bool) == true
    }

    public static func rawPingTimestamp(_ raw: [String: Any]) -> Double? {
        raw[WireKey.pingTS.rawValue] as? Double
    }

    private static func decodeInt64(_ raw: Any?) -> Int64? {
        if let val = raw as? Int64 { return val }
        if let val = raw as? Int { return Int64(val) }
        if let val = raw as? NSNumber { return val.int64Value }
        return nil
    }

    public static func rawLastAppliedIPhoneRevision(_ raw: [String: Any]) -> Int64 {
        decodeInt64(raw[WireKey.lastIPhoneRev.rawValue]) ?? -1
    }

 /// Decodes a raw WatchConnectivity dictionary into a `Sendable` typed envelope off `@MainActor`.
    public static func decode(_ raw: [String: Any]) -> WatchWireEnvelope {
        let decoder = makeDecoder()
        var env = WatchWireEnvelope()
        env.ack = (raw[WireKey.ack.rawValue] as? Bool) ?? false
        env.pingTimestamp = raw[WireKey.pingTS.rawValue] as? Double
        env.pongTimestamp = raw[WireKey.pongTS.rawValue] as? Double
        env.requestsTemplates = rawRequestsTemplates(raw)
        env.lastAppliedIPhoneRevision = decodeInt64(raw[WireKey.lastIPhoneRev.rawValue])

        if let data = raw[WireKey.templatesJSON.rawValue] as? Data {
            env.templates = try? decoder.decode([WorkoutTemplate].self, from: data)
        }

        if let data = raw[WireKey.preferencesJSON.rawValue] as? Data {
            env.preferencesPayload = try? decoder.decode(WatchSyncPreferencesPayload.self, from: data)
        } else if let unitRaw = raw[WireKey.weightUnit.rawValue] as? String,
                  let unit = WeightUnit(rawValue: unitRaw) {
            env.preferencesPayload = WatchSyncPreferencesPayload(weightUnit: unit)
        }

        if let data = raw[WireKey.liveWorkoutStateJSON.rawValue] as? Data,
           var state = try? decoder.decode(WatchLiveWorkoutState.self, from: data) {
            if state.revision == 0, let r = decodeInt64(raw[WireKey.iphoneRev.rawValue]) {
                state.revision = r
            }
            env.liveState = state
        }

        if let data = raw[WireKey.completedSessionJSON.rawValue] as? Data {
            env.completedSession = try? decoder.decode(WorkoutSession.self, from: data)
        }

        return env
    }

 /// Generates a monotonic revision anchored to Unix epoch milliseconds so app restarts never reset to `0`.
    public static func nextRevision(after previous: Int64, now: Date = Date()) -> Int64 {
        max(previous + 1, Int64(now.timeIntervalSince1970 * 1000.0))
    }
}

public enum BundleEntitlements {
    public static let hasHealthKitEntitlement: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1) else {
            return true
        }
        return text.contains("com.apple.developer.healthkit")
    }()
}

#if canImport(WatchConnectivity)
public extension WCSession {
    nonisolated func sendEnvelopeSafely(
        _ payload: [String: Any],
        onReply: (@Sendable (WatchWireEnvelope) -> Void)? = nil,
        onError: (@Sendable (Error) -> Void)? = nil
    ) {
        guard activationState == .activated, isReachable else { return }
        if let onReply {
            sendMessage(
                payload,
                replyHandler: { raw in
                    onReply(WatchWireCodec.decode(raw))
                },
                errorHandler: { error in
                    onError?(error)
                }
            )
        } else {
            sendMessage(
                payload,
                replyHandler: nil,
                errorHandler: { error in
                    onError?(error)
                }
            )
        }
    }
}
#endif
