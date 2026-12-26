import Foundation
import Observation
import os
import WatchConnectivity
import OpenMotraDomain

/// Isolated WatchConnectivity client + offline cache for `OpenMotraWatch`.
/// Marked `@Observable` so SwiftUI views (e.g., `WatchLauncherView`) reactively update when
/// `isPhoneReachable` or `lastSyncDate` changes.
@MainActor
@Observable
public final class WatchPhoneSyncClient: NSObject {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.openmotra.app.watchkitapp", category: "PhoneSync")

    private struct CachedPhoneData: Codable, Sendable {
        var templates: [WorkoutTemplate] = []
        var preferencesPayload: WatchSyncPreferencesPayload = WatchSyncPreferencesPayload()
        var lastAppliedIPhoneRevision: Int64 = -1
        var terminatedWorkoutDates: [UUID: Date] = [:]
        var pendingCompletedSessions: [WorkoutSession] = []
    }

    public private(set) var isPhoneReachable: Bool = false
    public private(set) var lastAppliedIPhoneRevision: Int64 = -1
    public private(set) var cachedTemplates: [WorkoutTemplate] = []
    public private(set) var cachedPreferences: WatchSyncPreferencesPayload = WatchSyncPreferencesPayload()
    public private(set) var terminatedWorkoutDates: [UUID: Date] = [:]
    public private(set) var lastSyncDate: Date?

    #if DEBUG
    public private(set) var lastPhonePingMs: Int?
    public private(set) var receivedIPhoneLiveEditCount: Int = 0
    public private(set) var lastWCError: String?
    #endif

    @ObservationIgnored public var onTemplatesUpdated: (([WorkoutTemplate]) -> Void)?
    @ObservationIgnored public var onPreferencesUpdated: ((WatchSyncPreferencesPayload) -> Void)?
 /// Returns `true` when the live state was actually accepted/applied so cross-workout
 /// revisions are never burned prematurely before an older termination arrives.
    @ObservationIgnored public var onIPhoneLiveStateReceived: ((WatchLiveWorkoutState) -> Bool)?
    @ObservationIgnored public var onPhoneRequestedLiveSnapshot: (() -> Void)?

    @ObservationIgnored private let cacheURL: URL
    @ObservationIgnored private var pendingCompletedSessions: [WorkoutSession] = []

    public override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.cacheURL = docs.appendingPathComponent("watch_cached_sync.json")
        super.init()
        loadCacheFromDisk()

        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    public func markWorkoutTerminated(_ workoutID: UUID) {
        let now = Date()
        terminatedWorkoutDates[workoutID] = now
        terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates, now: now)
        saveCacheToDisk()
    }

    public func clearTerminatedTombstone(_ workoutID: UUID) {
        if terminatedWorkoutDates.removeValue(forKey: workoutID) != nil {
            saveCacheToDisk()
        }
    }

 /// Re-evaluates the latest received `applicationContext` after a local workout terminates
 /// so any queued replacement workout starts immediately without waiting for the next heartbeat.
    public func recheckReceivedApplicationContext() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, !session.receivedApplicationContext.isEmpty else { return }
        applyEnvelope(WatchWireCodec.decode(session.receivedApplicationContext))
    }

    public func requestSync(needsTemplates: Bool = true) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState != .activated {
            session.activate()
            return
        }
        isPhoneReachable = session.isReachable
        if !session.receivedApplicationContext.isEmpty {
            applyEnvelope(WatchWireCodec.decode(session.receivedApplicationContext))
        }
        flushPendingCompletedSessions(using: session)
        guard session.isReachable else { return }

        let startTs = Date().timeIntervalSince1970
        let payload = WatchWireCodec.encodeSyncRequest(
            pingTimestamp: startTs,
            lastAppliedIPhoneRevision: lastAppliedIPhoneRevision,
            requestsTemplates: needsTemplates
        )
        session.sendEnvelopeSafely(
            payload,
            onReply: { [weak self] env in
                #if DEBUG
                let ms = max(1, Int(((Date().timeIntervalSince1970 - startTs) * 1000.0).rounded()))
                #endif
                Task { @MainActor in
                    guard let self else { return }
                    self.lastSyncDate = Date()
                    #if DEBUG
                    self.lastPhonePingMs = ms
                    #endif
                    self.applyEnvelope(env)
                }
            },
            onError: { [weak self] error in
                Self.logger.debug("Phone sync request failed: \(error.localizedDescription)")
                #if DEBUG
                Task { @MainActor in
                    self?.lastWCError = error.localizedDescription
                }
                #endif
            }
        )
    }

 /// Publishes Watch's authoritative `WatchLiveWorkoutState`.
 /// Lifecycle transitions (start, pause, resume, finish, discard) fan out across all 3 channels:
 /// `sendMessage` + `transferUserInfo` + clean `applicationContext`.
    public func publishLiveState(
        _ state: WatchLiveWorkoutState,
        isLifecycleTransition: Bool,
        forceContext: Bool = false,
        needsTemplates: Bool
    ) {
        if state.lifecycleStatus.isTerminated {
            markWorkoutTerminated(state.workoutID)
        } else {
            clearTerminatedTombstone(state.workoutID)
        }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard let data = WatchWireCodec.encodeLiveStateData(state) else { return }

        let payload = WatchWireCodec.encodeLiveStatePayload(
            data: data,
            revision: state.revision,
            requestsTemplates: needsTemplates,
            lastAppliedIPhoneRevision: lastAppliedIPhoneRevision
        )

        if session.isReachable {
            session.sendEnvelopeSafely(
                payload,
                onReply: { [weak self] env in
                    Task { @MainActor in
                        self?.lastSyncDate = Date()
                        self?.applyEnvelope(env)
                    }
                },
                onError: { error in
                    Self.logger.debug("Watch live push error: \(error.localizedDescription)")
                }
            )
        }

        if isLifecycleTransition {
            session.transferUserInfo(payload)
        }

        if isLifecycleTransition || forceContext {
            do {
                try session.updateApplicationContext(payload)
            } catch {
                Self.logger.debug("Watch updateApplicationContext failed: \(error.localizedDescription)")
            }
        }
    }

    public func persistLocalPreferences(_ payload: WatchSyncPreferencesPayload) {
        cachedPreferences = payload
        saveCacheToDisk()
    }

    public func transferCompletedSession(_ completed: WorkoutSession) {
        markWorkoutTerminated(completed.id)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState == .activated,
           let payload = WatchWireCodec.encodeCompletedSession(completed) {
            session.transferUserInfo(payload)
        } else {
            if !pendingCompletedSessions.contains(where: { $0.id == completed.id }) {
                pendingCompletedSessions.append(completed)
                saveCacheToDisk()
            }
            if session.activationState != .activated {
                session.activate()
            }
        }
    }

 /// Transfers a confirmed 50 Hz labeled IMU CSV via `WCSession.transferFile` (no 65 KB limit).
    public func transferLabeledIMU(exerciseID: String, csv: String) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let safeName = "imu_\(UUID().uuidString.prefix(8)).csv"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        do {
            try csv.write(to: tempURL, atomically: true, encoding: .utf8)
            WCSession.default.transferFile(
                tempURL,
                metadata: WatchWireCodec.encodeLabeledIMUFileMetadata(exerciseID: exerciseID)
            )
        } catch {
            Self.logger.debug("Watch labeled IMU transferFile write failed: \(error.localizedDescription)")
        }
    }

    private func flushPendingCompletedSessions(using session: WCSession) {
        guard session.activationState == .activated, !pendingCompletedSessions.isEmpty else { return }
        let queued = pendingCompletedSessions
        pendingCompletedSessions.removeAll()
        for item in queued {
            if let payload = WatchWireCodec.encodeCompletedSession(item) {
                session.transferUserInfo(payload)
            }
        }
        saveCacheToDisk()
    }

    private func applyEnvelope(_ env: WatchWireEnvelope) {
        var didChangeCache = false
        lastSyncDate = Date()

        if let prefs = env.preferencesPayload {
            cachedPreferences = prefs
            onPreferencesUpdated?(prefs)
            didChangeCache = true
        }

        if let templates = env.templates {
            cachedTemplates = templates
            onTemplatesUpdated?(templates)
            didChangeCache = true
        }

        if let live = env.liveState, live.sender == .iphone {
 // Terminal snapshots always bypass the scalar revision gate so out-of-order
 // replacement flows (W2 active arriving before W1 discarded) can never wedge Watch.
            let shouldDeliver = live.lifecycleStatus.isTerminated || live.revision > lastAppliedIPhoneRevision
            if shouldDeliver, let handler = onIPhoneLiveStateReceived {
                let applied = handler(live)
                if applied {
                    if live.revision > lastAppliedIPhoneRevision {
                        lastAppliedIPhoneRevision = live.revision
                    }
                    if live.lifecycleStatus.isTerminated {
                        terminatedWorkoutDates[live.workoutID] = Date()
                    }
                    terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates)
                    didChangeCache = true
                    #if DEBUG
                    receivedIPhoneLiveEditCount += 1
                    #endif
                }
            }
        }

        if didChangeCache {
            saveCacheToDisk()
        }
    }

    private func loadCacheFromDisk() {
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(CachedPhoneData.self, from: data) {
            cachedTemplates = decoded.templates
            cachedPreferences = decoded.preferencesPayload
            lastAppliedIPhoneRevision = decoded.lastAppliedIPhoneRevision
            terminatedWorkoutDates = WorkoutSyncReconciler.prunedTombstones(decoded.terminatedWorkoutDates)
            pendingCompletedSessions = decoded.pendingCompletedSessions
        }
    }

    private func saveCacheToDisk() {
        let snap = CachedPhoneData(
            templates: cachedTemplates,
            preferencesPayload: cachedPreferences,
            lastAppliedIPhoneRevision: lastAppliedIPhoneRevision,
            terminatedWorkoutDates: WorkoutSyncReconciler.prunedTombstones(terminatedWorkoutDates),
            pendingCompletedSessions: pendingCompletedSessions
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snap) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }
}

extension WatchPhoneSyncClient: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        let env = WatchWireCodec.decode(session.receivedApplicationContext)
        if let error {
            Self.logger.error("Watch WCSession activation error: \(error.localizedDescription)")
        }
        Task { @MainActor in
            self.isPhoneReachable = reachable
            self.applyEnvelope(env)
            self.flushPendingCompletedSessions(using: WCSession.default)
            if reachable {
                self.requestSync(needsTemplates: self.cachedTemplates.isEmpty)
            }
        }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isPhoneReachable = reachable
            if reachable {
                self.requestSync(needsTemplates: self.cachedTemplates.isEmpty)
                self.onPhoneRequestedLiveSnapshot?()
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let env = WatchWireCodec.decode(applicationContext)
        Task { @MainActor in
            self.applyEnvelope(env)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let env = WatchWireCodec.decode(userInfo)
        Task { @MainActor in
            self.applyEnvelope(env)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let env = WatchWireCodec.decode(message)
        Task { @MainActor in
            self.applyEnvelope(env)
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        didFinish fileTransfer: WCSessionFileTransfer,
        error: Error?
    ) {
        if let error {
            Self.logger.debug("Watch fileTransfer finished with error: \(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let reply = WatchWireCodec.makeReply(pingTimestamp: WatchWireCodec.rawPingTimestamp(message))
        replyHandler(reply)

        let env = WatchWireCodec.decode(message)
        Task { @MainActor in
            self.applyEnvelope(env)
            self.onPhoneRequestedLiveSnapshot?()
        }
    }
}
