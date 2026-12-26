import Foundation
import Observation
import os
import WatchConnectivity
import OpenKineticCore
import OpenMotraDomain

/// Offline-first iPhone <-> Apple Watch synchronization coordinator using `WatchWireCodec`.
/// Uses a single monotonic versioned `WatchLiveWorkoutState` snapshot across all three
/// WatchConnectivity channels (`sendMessage`, `transferUserInfo`, and canonical `applicationContext`)
/// with terminated-workout tombstones so stale heartbeats or replies can never resurrect ended sessions.
@MainActor
@Observable
public final class WatchSyncCoordinator: NSObject {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.openmotra.app", category: "WatchSync")
    private static let liveStateStalenessSeconds: TimeInterval = 15 * 60

    private struct ReplyCache: Sendable {
        var templatesData: Data?
        var preferencesData: Data?
        var weightUnitRaw: String = "kg"
        var pendingIPhoneLiveStateData: Data?
        var pendingIPhoneLiveStateRevision: Int64 = 0
        var pendingIPhoneLiveStateWorkoutID: UUID?
        var pendingIPhoneLiveStateStatus: WorkoutSyncLifecycleStatus = .discarded
    }

    public private(set) var linkState: WatchLinkState = WCSession.isSupported() ? .notPaired : .unsupported
    public private(set) var isPaired: Bool = false
    public private(set) var isReachable: Bool = false
    public private(set) var lastSyncDate: Date?
    public private(set) var watchLiveState: WatchLiveWorkoutState?
    @ObservationIgnored public private(set) var terminatedWorkoutDates: [UUID: Date] = [:]

    #if DEBUG
    public private(set) var lastPingLatencyMs: Int?
    public private(set) var lastSelfTestCompletedSessionTitle: String?
    public private(set) var lastSelfTestCompletedSets: Int = 0
    #endif

    @ObservationIgnored public var onReceiveCompletedSession: ((WorkoutSession) -> Void)?
    @ObservationIgnored public var onReceiveLabeledIMUCSV: ((String, String) -> Void)?
 /// Second parameter is `watchIsBehindIPhone`: true when Watch built this heartbeat before
 /// receiving iPhone's latest revision, so iPhone should preserve its own newer edits/rest timer.
    @ObservationIgnored public var onReceiveLiveState: ((WatchLiveWorkoutState, Bool) -> Void)?

    @ObservationIgnored private var isActivated: Bool = false
    @ObservationIgnored private var isWatchAppInstalled: Bool = false
    @ObservationIgnored private var didHearFromWatch: Bool = false
    @ObservationIgnored private var hasQueuedPayload: Bool = false
    @ObservationIgnored private var pendingUnit: WeightUnit = .kg
    @ObservationIgnored private var pendingTemplatesData: Data?
    @ObservationIgnored private var pendingPreferencesData: Data?
    @ObservationIgnored private var lastReceivedWatchRevision: Int64 = -1
    @ObservationIgnored nonisolated private let replyCache = OSAllocatedUnfairLock(initialState: ReplyCache())

    public override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        } else {
            linkState = .unsupported
        }
    }

    private var effectiveWatchAppInstalled: Bool {
        isWatchAppInstalled || didHearFromWatch || isReachable
    }

    public func refreshAndSyncNow() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState != .activated {
            session.activate()
            return
        }
        refreshSessionState(session)
        flushPendingContext(using: session)
        if session.isReachable {
            pingWatch()
        }
        recomputeLinkState()
    }

    public func pingWatch() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            recomputeLinkState()
            return
        }
        let startTs = Date().timeIntervalSince1970
        session.sendEnvelopeSafely(
            WatchWireCodec.encodePing(timestamp: startTs),
            onReply: { [weak self] _ in
                #if DEBUG
                let ms = max(1, Int(((Date().timeIntervalSince1970 - startTs) * 1000.0).rounded()))
                #endif
                Task { @MainActor in
                    guard let self else { return }
                    self.didHearFromWatch = true
                    self.lastSyncDate = Date()
                    #if DEBUG
                    self.lastPingLatencyMs = ms
                    #endif
                    self.recomputeLinkState()
                }
            },
            onError: { error in
                Self.logger.debug("Watch ping failed: \(error.localizedDescription)")
            }
        )
    }

    public func pushTemplatesAndPreferences(
        templates: [WorkoutTemplate],
        unit: WeightUnit,
        preferences: WorkoutPreferences,
        maxHeartRateBPM: Int,
        contextPrior: ExerciseContextPrior? = nil,
        weeklyStats: WatchWeeklyStatsSnapshot? = nil
    ) {
        let templatesData = WatchWireCodec.encodeTemplatesData(templates)
        let prefsPayload = WatchSyncPreferencesPayload(
            weightUnit: unit,
            preferences: preferences,
            maxHeartRateBPM: maxHeartRateBPM,
            contextPrior: contextPrior,
            weeklyStats: weeklyStats
        )
        let prefsData = WatchWireCodec.encodePreferencesData(prefsPayload)

        pendingTemplatesData = templatesData
        pendingPreferencesData = prefsData
        pendingUnit = unit
        hasQueuedPayload = true

        replyCache.withLock { cache in
            cache.templatesData = templatesData
            cache.preferencesData = prefsData
            cache.weightUnitRaw = unit.rawValue
        }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        flushPendingContext(using: session)
    }

 /// Records a terminated workout tombstone AND supersedes any ongoing cached snapshot for the same
 /// workoutID so neither replies nor reconnect flushes can resurrect an ended session on Watch.
    public func markWorkoutTerminated(
        _ workoutID: UUID,
        status: WorkoutSyncLifecycleStatus = .discarded,
        publishInactiveContext: Bool = false
    ) {
        let now = Date()
        terminatedWorkoutDates[workoutID] = now
        terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates, now: now)
        if watchLiveState?.workoutID == workoutID {
            watchLiveState = nil
        }

        let terminalStatus: WorkoutSyncLifecycleStatus = status.isTerminated ? status : .discarded
        replyCache.withLock { cache in
            if cache.pendingIPhoneLiveStateWorkoutID == workoutID && cache.pendingIPhoneLiveStateStatus.isOngoing {
                let next = WatchWireCodec.nextRevision(after: cache.pendingIPhoneLiveStateRevision, now: now)
                let ended = WatchLiveWorkoutState(
                    workoutID: workoutID,
                    revision: next,
                    lifecycleStatus: terminalStatus,
                    sender: .iphone,
                    updatedAt: now
                )
                cache.pendingIPhoneLiveStateRevision = next
                cache.pendingIPhoneLiveStateData = WatchWireCodec.encodeLiveStateData(ended)
                cache.pendingIPhoneLiveStateStatus = terminalStatus
            }
        }

        if publishInactiveContext && WCSession.isSupported() {
            let session = WCSession.default
            if session.activationState == .activated, session.isPaired, effectiveWatchAppInstalled {
                updateCanonicalApplicationContext(using: session)
            }
        }
        recomputeLinkState()
    }

    private func isWorkoutTerminated(_ workoutID: UUID) -> Bool {
        let now = Date()
        terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates, now: now)
        return WorkoutSyncReconciler.isTerminated(workoutID, in: terminatedWorkoutDates, now: now)
    }

 /// Publishes the authoritative iPhone `WatchLiveWorkoutState`.
 /// Lifecycle transitions (start, pause, resume, finish, discard) fan out across all 3 channels:
 /// `sendMessage` (immediate) + `transferUserInfo` (guaranteed offline FIFO) + canonical `applicationContext`.
    public func publishLiveWorkoutState(
        _ state: WatchLiveWorkoutState,
        isLifecycleTransition: Bool = false,
        updateContext: Bool = false
    ) {
        let now = Date()
        if state.lifecycleStatus.isTerminated {
            terminatedWorkoutDates[state.workoutID] = now
            terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates, now: now)
            if watchLiveState?.workoutID == state.workoutID {
                watchLiveState = nil
            }
        } else {
            terminatedWorkoutDates.removeValue(forKey: state.workoutID)
        }

        let encoded: (rev: Int64, data: Data)? = replyCache.withLock { cache in
            let next = WatchWireCodec.nextRevision(after: cache.pendingIPhoneLiveStateRevision, now: now)
            var versioned = state
            versioned.revision = next
            guard let data = WatchWireCodec.encodeLiveStateData(versioned) else { return nil }
            cache.pendingIPhoneLiveStateRevision = next
            cache.pendingIPhoneLiveStateData = data
            cache.pendingIPhoneLiveStateWorkoutID = versioned.workoutID
            cache.pendingIPhoneLiveStateStatus = versioned.lifecycleStatus
            return (next, data)
        }
        guard let (rev, data) = encoded else { return }
        recomputeLinkState()

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired else { return }

        let payload = WatchWireCodec.encodeLiveStatePayload(data: data, revision: rev)
        if session.isReachable {
            session.sendEnvelopeSafely(
                payload,
                onReply: { [weak self] env in
                    Task { @MainActor in
                        self?.didHearFromWatch = true
                        self?.lastSyncDate = Date()
                        self?.handleEnvelope(env, fromInteractiveMessage: true)
                    }
                },
                onError: { error in
                    Self.logger.debug("Live state sendMessage failed: \(error.localizedDescription)")
                }
            )
        }

        if isLifecycleTransition && effectiveWatchAppInstalled {
            session.transferUserInfo(payload)
        }
        if (isLifecycleTransition || updateContext) && effectiveWatchAppInstalled {
            updateCanonicalApplicationContext(using: session)
        }
    }

    public func clearWatchLiveState() {
        watchLiveState = nil
        recomputeLinkState()
    }

    private func updateCanonicalApplicationContext(using session: WCSession) {
        guard session.activationState == .activated, session.isPaired, effectiveWatchAppInstalled else { return }
        let snap = replyCache.withLock { $0 }
        let context = WatchWireCodec.encodeCanonicalApplicationContext(
            templatesData: snap.templatesData ?? pendingTemplatesData,
            preferencesData: snap.preferencesData ?? pendingPreferencesData,
            weightUnit: pendingUnit,
            liveStateData: snap.pendingIPhoneLiveStateData,
            liveStateRevision: snap.pendingIPhoneLiveStateRevision
        )
        do {
            try session.updateApplicationContext(context)
            lastSyncDate = Date()
        } catch {
            Self.logger.debug("updateApplicationContext (canonical) failed: \(error.localizedDescription)")
        }
    }

    private func flushPendingContext(using session: WCSession) {
        refreshSessionState(session)
        guard session.isPaired else {
            recomputeLinkState()
            return
        }

        let snap = replyCache.withLock { $0 }
        if session.isReachable {
            if hasQueuedPayload {
                let tplPayload = WatchWireCodec.encodeTemplatesContext(
                    templatesData: snap.templatesData ?? pendingTemplatesData,
                    preferencesData: snap.preferencesData ?? pendingPreferencesData,
                    weightUnit: pendingUnit
                )
                session.sendEnvelopeSafely(tplPayload)
                lastSyncDate = Date()
            }
            if let liveData = snap.pendingIPhoneLiveStateData {
                let livePayload = WatchWireCodec.encodeLiveStatePayload(
                    data: liveData,
                    revision: snap.pendingIPhoneLiveStateRevision
                )
                session.sendEnvelopeSafely(livePayload)
            }
        }

        if effectiveWatchAppInstalled {
            updateCanonicalApplicationContext(using: session)
        }
        recomputeLinkState()
    }

    private func refreshSessionState(_ session: WCSession) {
        isActivated = session.activationState == .activated
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        isReachable = session.isReachable
        if !isPaired {
            didHearFromWatch = false
            watchLiveState = nil
        }
    }

    private func recomputeLinkState() {
        guard WCSession.isSupported() else {
            linkState = .unsupported
            return
        }
        guard isPaired else {
            linkState = .notPaired
            return
        }
        if let live = watchLiveState, live.isActive {
            if !isWorkoutTerminated(live.workoutID),
               Date().timeIntervalSince(live.updatedAt) <= Self.liveStateStalenessSeconds {
                linkState = .liveWorkout(live)
                return
            } else {
                watchLiveState = nil
            }
        }
        if isReachable {
            linkState = .connected
        } else if effectiveWatchAppInstalled {
            linkState = .paired
        } else {
            linkState = .appNotInstalled
        }
    }

    private func handleEnvelope(
        _ env: WatchWireEnvelope,
        fromInteractiveMessage: Bool,
        alreadyRepliedWithTemplates: Bool = false
    ) {
        if fromInteractiveMessage {
            didHearFromWatch = true
        }

        if let liveState = env.liveState, liveState.sender == .watch {
            let cacheSnap = replyCache.withLock { $0 }
            let watchIsBehindIPhone: Bool = {
                guard liveState.lifecycleStatus.isOngoing,
                      cacheSnap.pendingIPhoneLiveStateStatus.isOngoing,
                      cacheSnap.pendingIPhoneLiveStateRevision > 0,
                      cacheSnap.pendingIPhoneLiveStateWorkoutID == liveState.workoutID else {
                    return false
                }
                let watchAckRev = env.lastAppliedIPhoneRevision ?? -1
                return watchAckRev < cacheSnap.pendingIPhoneLiveStateRevision
            }()

            if liveState.lifecycleStatus.isTerminated {
                markWorkoutTerminated(
                    liveState.workoutID,
                    status: liveState.lifecycleStatus,
                    publishInactiveContext: true
                )
                if liveState.revision > lastReceivedWatchRevision {
                    lastReceivedWatchRevision = liveState.revision
                }
                lastSyncDate = Date()
                onReceiveLiveState?(liveState, false)
            } else if isWorkoutTerminated(liveState.workoutID) {
 // Re-assert terminal state so Watch catches up if it missed our termination message.
                if WCSession.isSupported(),
                   cacheSnap.pendingIPhoneLiveStateWorkoutID == liveState.workoutID,
                   cacheSnap.pendingIPhoneLiveStateStatus.isTerminated,
                   let data = cacheSnap.pendingIPhoneLiveStateData,
                   WCSession.default.isReachable {
                    WCSession.default.sendEnvelopeSafely(
                        WatchWireCodec.encodeLiveStatePayload(data: data, revision: cacheSnap.pendingIPhoneLiveStateRevision)
                    )
                }
            } else {
                let isStale = liveState.revision > 0 && liveState.revision <= lastReceivedWatchRevision
                if !isStale {
                    if !watchIsBehindIPhone && liveState.revision > 0 {
                        lastReceivedWatchRevision = liveState.revision
                    }
                    let isFresh = Date().timeIntervalSince(liveState.updatedAt) <= Self.liveStateStalenessSeconds
                    if isFresh {
                        if !watchIsBehindIPhone {
                            watchLiveState = liveState
                        }
                        lastSyncDate = Date()
                        onReceiveLiveState?(liveState, watchIsBehindIPhone)
                    }
                }
            }
        }

        if let completed = env.completedSession {
            lastSyncDate = Date()
            #if DEBUG
            if completed.title == "__openmotra_sync_selftest__" {
                lastSelfTestCompletedSessionTitle = completed.title
                lastSelfTestCompletedSets = completed.exercises.reduce(0) { $0 + $1.sets.count }
                recomputeLinkState()
                return
            }
            #endif
            markWorkoutTerminated(completed.id, status: .finished, publishInactiveContext: true)
            onReceiveCompletedSession?(completed)
        }

        if env.requestsTemplates && hasQueuedPayload && !alreadyRepliedWithTemplates && WCSession.isSupported() {
            flushPendingContext(using: WCSession.default)
        }

        recomputeLinkState()
    }

    private func applyWatchSessionState(paired: Bool, installed: Bool, reachable: Bool) {
        isPaired = paired
        isWatchAppInstalled = installed
        isReachable = reachable
        if !paired || (!installed && !reachable) {
            didHearFromWatch = false
            if !paired { watchLiveState = nil }
        }
        if paired && effectiveWatchAppInstalled {
            flushPendingContext(using: WCSession.default)
        } else {
            recomputeLinkState()
        }
    }
}

extension WatchSyncCoordinator: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let activated = activationState == .activated
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let env = WatchWireCodec.decode(session.receivedApplicationContext)
        if let error {
            Self.logger.error("WCSession activation error: \(error.localizedDescription)")
        }

        Task { @MainActor in
            self.isActivated = activated
            if env.liveState != nil || env.completedSession != nil {
                self.handleEnvelope(env, fromInteractiveMessage: false)
            }
            self.applyWatchSessionState(paired: paired, installed: installed, reachable: reachable)
        }
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.applyWatchSessionState(paired: paired, installed: installed, reachable: reachable)
        }
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if reachable && self.isPaired {
                self.flushPendingContext(using: WCSession.default)
            } else {
                self.recomputeLinkState()
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let env = WatchWireCodec.decode(applicationContext)
        Task { @MainActor in
            self.handleEnvelope(env, fromInteractiveMessage: false)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let env = WatchWireCodec.decode(userInfo)
        Task { @MainActor in
            self.handleEnvelope(env, fromInteractiveMessage: true)
        }
    }

 /// Receives Watch-captured 50 Hz labeled IMU CSVs transferred via `WCSession.transferFile`
 /// (bypassing the 65 KB `transferUserInfo` payload limit). Reads file synchronously before
 /// returning, as WatchConnectivity deletes `file.fileURL` immediately after delegate return.
    nonisolated public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let exID = WatchWireCodec.decodeLabeledIMUFileMetadata(file.metadata) else { return }
        guard let csv = try? String(contentsOf: file.fileURL, encoding: .utf8), !csv.isEmpty else { return }
        Task { @MainActor in
            self.lastSyncDate = Date()
            self.onReceiveLabeledIMUCSV?(exID, csv)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let env = WatchWireCodec.decode(message)
        Task { @MainActor in
            self.handleEnvelope(env, fromInteractiveMessage: true)
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let env = WatchWireCodec.decode(message)
        let wantsTemplates = env.requestsTemplates
        let lastWatchRev = env.lastAppliedIPhoneRevision ?? -1
        let pingTs = env.pingTimestamp
        let watchTerminatingID: UUID? = (env.liveState?.sender == .watch && env.liveState?.lifecycleStatus.isTerminated == true)
            ? env.liveState?.workoutID
            : env.completedSession?.id

        let snapshot: ReplyCache = replyCache.withLock { cache in
 // CRITICAL: Never bounce a stale active iPhone snapshot back to a Watch that just terminated that workout!
            if let termID = watchTerminatingID,
               cache.pendingIPhoneLiveStateWorkoutID == termID,
               cache.pendingIPhoneLiveStateStatus.isOngoing {
                cache.pendingIPhoneLiveStateData = nil
                cache.pendingIPhoneLiveStateStatus = env.liveState?.lifecycleStatus ?? .finished
            }
            return cache
        }

        let sendLive = snapshot.pendingIPhoneLiveStateData != nil
            && snapshot.pendingIPhoneLiveStateRevision > lastWatchRev
            && (watchTerminatingID == nil || snapshot.pendingIPhoneLiveStateWorkoutID != watchTerminatingID)

        let reply = WatchWireCodec.makeReply(
            pingTimestamp: pingTs,
            templatesData: wantsTemplates ? snapshot.templatesData : nil,
            preferencesData: wantsTemplates ? snapshot.preferencesData : nil,
            weightUnitRaw: wantsTemplates ? snapshot.weightUnitRaw : nil,
            liveStateData: sendLive ? snapshot.pendingIPhoneLiveStateData : nil,
            liveStateRevision: sendLive ? snapshot.pendingIPhoneLiveStateRevision : nil
        )
        replyHandler(reply)

        let didReplyTemplates = wantsTemplates && snapshot.templatesData != nil
        Task { @MainActor in
            self.handleEnvelope(
                env,
                fromInteractiveMessage: true,
                alreadyRepliedWithTemplates: didReplyTemplates
            )
        }
    }
}
