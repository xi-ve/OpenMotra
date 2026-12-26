import Foundation
import HealthKit
import OpenMotraDomain

/// Encapsulates Apple Watch `HKWorkoutSession` & `HKLiveWorkoutBuilder` lifecycle.
/// Guards asynchronous HealthKit startup with an immutable `localSessionToken` so adopting
/// an iPhone `workoutID` mid-authorization never aborts background workout execution.
@MainActor
final class WatchHealthWorkoutController: NSObject {
    private let healthStore = HKHealthStore()
    private var workoutSession: HKWorkoutSession?
    private var workoutBuilder: HKLiveWorkoutBuilder?
    private var startTask: Task<Void, Never>?
    private var activeSessionToken: UUID?
    private var suppressInitialRunningCallback: Bool = false
    private var didRequestHealthAuth: Bool = false

    var onPauseStateChanged: ((Bool, Date) -> Void)?
    var onMetricsUpdated: ((Double?, Double?) -> Void)?

    var hasActiveSessionOrBuilder: Bool {
        workoutSession != nil || workoutBuilder != nil
    }

    var averageHeartRateBPM: Double? {
        workoutBuilder?
            .statistics(for: HKQuantityType(.heartRate))?
            .averageQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
    }

    static var isHealthKitSupported: Bool {
        #if HEALTHKIT_ENTITLED
        let compiled = true
        #else
        let compiled = false
        #endif
        return compiled && BundleEntitlements.hasHealthKitEntitlement && HKHealthStore.isHealthDataAvailable()
    }

    func requestHealthAuthorizationIfNeeded() async {
        guard !didRequestHealthAuth, Self.isHealthKitSupported else { return }
        didRequestHealthAuth = true
        var toShare: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.heartRate),
        ]
        if #available(watchOS 11.0, *) {
            toShare.insert(HKQuantityType(.workoutEffortScore))
        }
        let toRead: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
        ]
        try? await healthStore.requestAuthorization(toShare: toShare, read: toRead)
    }

    func startSession(token: UUID, configuration: HKWorkoutConfiguration? = nil, startPaused: Bool = false) {
        startTask?.cancel()
        activeSessionToken = token
        suppressInitialRunningCallback = startPaused
        guard Self.isHealthKitSupported else { return }

        startTask = Task { [weak self] in
            guard let self else { return }
            await self.requestHealthAuthorizationIfNeeded()
            guard !Task.isCancelled, self.activeSessionToken == token else { return }

            let config = configuration ?? {
                let c = HKWorkoutConfiguration()
                c.activityType = .traditionalStrengthTraining
                c.locationType = .indoor
                return c
            }()

            do {
                let session = try HKWorkoutSession(healthStore: self.healthStore, configuration: config)
                session.delegate = self
                let builder = session.associatedWorkoutBuilder()
                builder.dataSource = HKLiveWorkoutDataSource(healthStore: self.healthStore, workoutConfiguration: config)
                builder.delegate = self
                self.workoutSession = session
                self.workoutBuilder = builder
                let now = Date()
                session.startActivity(with: now)
                try? await builder.beginCollection(at: now)
                if startPaused {
                    session.pause()
                }
            } catch {
 // Standalone IMU tracking continues cleanly if HealthKit session startup fails.
            }
        }
    }

    func pause() {
        workoutSession?.pause()
    }

    func resume() {
        workoutSession?.resume()
    }

    func finishOrDiscard(
        workoutID: UUID,
        startedAt: Date,
        endedAt: Date,
        shouldWriteHK: Bool,
        perceivedExertion: Int?
    ) {
        startTask?.cancel()
        startTask = nil
        activeSessionToken = nil

        let session = workoutSession
        let builder = workoutBuilder
        workoutSession = nil
        workoutBuilder = nil

        let hkStore = self.healthStore
        if let builder {
            Task {
                if shouldWriteHK {
                    do {
                        var metadata: [String: Any] = [
                            HKMetadataKeyWorkoutBrandName: "OpenMotra",
                            HKMetadataKeyExternalUUID: workoutID.uuidString,
                        ]
                        if let rpe = perceivedExertion { metadata["OpenMotraRPE"] = rpe }
                        try? await builder.addMetadata(metadata)
                        try await builder.endCollection(at: endedAt)
                        if let savedWorkout = try await builder.finishWorkout(),
                           let rpe = perceivedExertion {
                            if #available(watchOS 11.0, *) {
                                let scoreQty = HKQuantity(unit: .appleEffortScore(), doubleValue: Double(max(1, min(10, rpe))))
                                let effortSample = HKQuantitySample(
                                    type: HKQuantityType(.workoutEffortScore),
                                    quantity: scoreQty,
                                    start: startedAt,
                                    end: endedAt
                                )
                                _ = try? await hkStore.relateWorkoutEffortSample(effortSample, with: savedWorkout, activity: nil)
                            }
                        }
                    } catch {
                        builder.discardWorkout()
                    }
                } else {
                    builder.discardWorkout()
                }
                session?.end()
            }
        } else {
            session?.end()
        }
    }
}

extension WatchHealthWorkoutController: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in
            switch toState {
            case .paused:
                self.suppressInitialRunningCallback = false
                self.onPauseStateChanged?(true, date)
            case .running:
                if self.suppressInitialRunningCallback {
                    self.suppressInitialRunningCallback = false
                    return
                }
                self.onPauseStateChanged?(false, date)
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {}
}

extension WatchHealthWorkoutController: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        let hrType = HKQuantityType(.heartRate)
        let energyType = HKQuantityType(.activeEnergyBurned)
        let latestHR = workoutBuilder.statistics(for: hrType)?
            .mostRecentQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let totalKcal = workoutBuilder.statistics(for: energyType)?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie())

        Task { @MainActor in
            self.onMetricsUpdated?(latestHR, totalKcal)
        }
    }
}
