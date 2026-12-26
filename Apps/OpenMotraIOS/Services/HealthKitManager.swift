import Foundation
import Observation
import os
import HealthKit
import OpenMotraDomain

public enum HealthConnectionState: String, Sendable, Equatable {
    case unavailable
    case notConnected
    case connected
    case partial
    case readOnly

    public var statusText: String {
        switch self {
        case .unavailable: return "Unavailable"
        case .notConnected: return "Not Connected"
        case .connected: return "Connected"
        case .partial: return "Partial"
        case .readOnly: return "Read Only"
        }
    }
}

public struct HealthWriteCapabilities: Sendable, Equatable {
    public var workouts: Bool = false
    public var energy: Bool = false
    public var heartRate: Bool = false
    public var bodyMass: Bool = false
}

@MainActor
@Observable
public final class HealthKitManager {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.openmotra.app", category: "HealthKit")

    public let isSupported: Bool
    public private(set) var connectionState: HealthConnectionState = .notConnected
    public private(set) var writeCapabilities: HealthWriteCapabilities = HealthWriteCapabilities()
    public private(set) var biometrics: HealthBiometricsSnapshot = HealthBiometricsSnapshot()
    public private(set) var needsAuthorizationRequest: Bool = false
    public private(set) var isSyncing: Bool = false

    public var isAuthorized: Bool {
        connectionState == .connected || connectionState == .partial || connectionState == .readOnly
    }

    @ObservationIgnored private let healthStore: HKHealthStore?
    @ObservationIgnored private var observerQueries: [HKObserverQuery] = []
    @ObservationIgnored private var isObserving: Bool = false

    private var shareTypes: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.heartRate),
            HKQuantityType(.bodyMass),
        ]
    }

    private var readTypes: Set<HKObjectType> {
        [
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.bodyMass),
            HKQuantityType(.height),
            HKCharacteristicType(.dateOfBirth),
        ]
    }

    public init() {
        #if HEALTHKIT_ENTITLED
        let compiled = true
        #else
        let compiled = false
        #endif
        let supported = compiled && BundleEntitlements.hasHealthKitEntitlement && HKHealthStore.isHealthDataAvailable()
        self.isSupported = supported
        self.healthStore = supported ? HKHealthStore() : nil
        if !supported {
            self.connectionState = .unavailable
        }
    }

    public func refreshAuthorizationStatus() async {
        guard let store = healthStore else {
            setConnectionState(.unavailable)
            setWriteCapabilities(HealthWriteCapabilities())
            return
        }

        let workoutStatus = store.authorizationStatus(for: HKObjectType.workoutType())
        let energyStatus = store.authorizationStatus(for: HKQuantityType(.activeEnergyBurned))
        let hrStatus = store.authorizationStatus(for: HKQuantityType(.heartRate))
        let massStatus = store.authorizationStatus(for: HKQuantityType(.bodyMass))

        let caps = HealthWriteCapabilities(
            workouts: workoutStatus == .sharingAuthorized,
            energy: energyStatus == .sharingAuthorized,
            heartRate: hrStatus == .sharingAuthorized,
            bodyMass: massStatus == .sharingAuthorized
        )
        setWriteCapabilities(caps)

        let reqStatus = try? await store.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes)
        let shouldReq = reqStatus == .shouldRequest
        if needsAuthorizationRequest != shouldReq { needsAuthorizationRequest = shouldReq }

        let statuses = [workoutStatus, energyStatus, hrStatus, massStatus]
        if statuses.allSatisfy({ $0 == .sharingAuthorized }) {
            setConnectionState(.connected)
            return
        }
        if statuses.contains(.sharingAuthorized) {
            setConnectionState(.partial)
            return
        }

        if reqStatus == .unnecessary || statuses.contains(.sharingDenied) {
 // Apple masks read permissions, so once requested with no write grants treat as Read Only.
            setConnectionState(.readOnly)
        } else {
            setConnectionState(.notConnected)
        }
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        guard let store = healthStore else {
            setConnectionState(.unavailable)
            return false
        }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
        } catch {
            Self.logger.error("HealthKit auth failed: \(error.localizedDescription)")
        }
        await refreshAuthorizationStatus()
        return isAuthorized
    }

 /// Wakes and launches the companion Apple Watch app directly into a foreground strength workout session.
    public func launchWatchWorkout(
        activityType: HKWorkoutActivityType = .traditionalStrengthTraining,
        locationType: HKWorkoutSessionLocationType = .indoor
    ) async {
        guard let store = healthStore else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = activityType
        config.locationType = locationType
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                store.startWatchApp(with: config) { success, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if success {
                        cont.resume(returning: ())
                    } else {
                        cont.resume(throwing: NSError(domain: "OpenMotra.HealthKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "startWatchApp returned false"]))
                    }
                }
            }
            Self.logger.info("Launched companion Watch workout app via HKHealthStore.startWatchApp")
        } catch {
            Self.logger.debug("HKHealthStore.startWatchApp skipped/failed: \(error.localizedDescription)")
        }
    }

 // MARK: - Write

    @discardableResult
    public func saveWorkout(
        _ session: WorkoutSession,
        heartRateSamples: [HealthHeartRateSample] = [],
        finishedOnPhone: Bool = false
    ) async -> UUID? {
        if session.healthKitUUID != nil { return session.healthKitUUID }
        if session.sourceWearable == "Apple Watch" && !finishedOnPhone { return nil }
        guard let store = healthStore else { return nil }

        await refreshAuthorizationStatus()
        guard writeCapabilities.workouts else { return nil }

        if session.sourceWearable == "Apple Watch",
           let existingUUID = await existingWorkoutUUID(store: store, externalUUID: session.id) {
            return existingUUID
        }

        let activityType = Self.activityType(for: session)
        let config = HKWorkoutConfiguration()
        config.activityType = activityType
        config.locationType = activityType == .traditionalStrengthTraining ? .indoor : .unknown

        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        let start = session.startedAt
        let end = max(start.addingTimeInterval(1), session.endedAt ?? Date())

        do {
            try await builder.beginCollection(at: start)

            var metadata: [String: Any] = [
                HKMetadataKeyWorkoutBrandName: "OpenMotra",
                HKMetadataKeyExternalUUID: session.id.uuidString,
                "OpenMotraSets": session.totalSets,
            ]
            if let rpe = session.perceivedExertion {
                metadata["OpenMotraRPE"] = rpe
            }
            try? await builder.addMetadata(metadata)

            var samples: [HKSample] = []
            if writeCapabilities.energy, let kcal = session.activeCalories, kcal > 0 {
                samples.append(
                    HKCumulativeQuantitySample(
                        type: HKQuantityType(.activeEnergyBurned),
                        quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal),
                        start: start,
                        end: end
                    )
                )
            }

            if writeCapabilities.heartRate {
                let bpmUnit = HKUnit.count().unitDivided(by: .minute())
                let validHR = heartRateSamples.filter {
                    HealthHeartRateSample.isValidBPM($0.bpm) && $0.timestamp >= start && $0.timestamp <= end
                }
                if !validHR.isEmpty {
                    for sample in validHR {
                        samples.append(
                            HKQuantitySample(
                                type: HKQuantityType(.heartRate),
                                quantity: HKQuantity(unit: bpmUnit, doubleValue: sample.bpm),
                                start: sample.timestamp,
                                end: sample.timestamp
                            )
                        )
                    }
                } else if let avgHR = session.averageHeartRateBPM, HealthHeartRateSample.isValidBPM(avgHR) {
                    let mid = start.addingTimeInterval(end.timeIntervalSince(start) / 2.0)
                    samples.append(
                        HKQuantitySample(
                            type: HKQuantityType(.heartRate),
                            quantity: HKQuantity(unit: bpmUnit, doubleValue: avgHR),
                            start: mid,
                            end: mid
                        )
                    )
                }
            }

            if !samples.isEmpty {
                do {
                    try await builder.addSamples(samples)
                } catch {
                    Self.logger.error("HealthKit addSamples failed: \(error.localizedDescription)")
                }
            }

            try await builder.endCollection(at: end)
            let workout = try await builder.finishWorkout()
            return workout?.uuid
        } catch {
            builder.discardWorkout()
            Self.logger.error("HealthKit save workout failed: \(error.localizedDescription)")
            return nil
        }
    }

    public func saveBodyWeight(kg: Double, date: Date = Date()) async {
        guard let store = healthStore, (25.0...250.0).contains(kg) else { return }
        await refreshAuthorizationStatus()
        guard writeCapabilities.bodyMass else { return }
        let sample = HKQuantitySample(
            type: HKQuantityType(.bodyMass),
            quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg),
            start: date,
            end: date,
            metadata: [HKMetadataKeyWasUserEntered: true]
        )
        do {
            try await store.save(sample)
        } catch {
            Self.logger.error("HealthKit save bodyMass failed: \(error.localizedDescription)")
        }
    }

 // MARK: - Read

    public func fetchBiometrics() async -> HealthBiometricsSnapshot {
        guard let store = healthStore else { return biometrics }

        async let mass = latestQuantitySample(store: store, type: .bodyMass, unit: .gramUnit(with: .kilo), maxAgeDays: nil)
        async let height = latestQuantitySample(store: store, type: .height, unit: .meterUnit(with: .centi), maxAgeDays: nil)
        async let rhrSummary = recentDailyQuantitySummary(
            store: store,
            type: .restingHeartRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            days: 8
        )
        async let hrvSummary = recentDailyQuantitySummary(
            store: store,
            type: .heartRateVariabilitySDNN,
            unit: .secondUnit(with: .milli),
            days: 8
        )
        async let sleepHours = fetchLastNightSleepHours(store: store)

        var next = HealthBiometricsSnapshot()
        if let dob = try? store.dateOfBirthComponents(), let year = dob.year {
            next.birthYear = year
        }
        if let m = await mass {
            next.bodyWeightKg = m.value
            next.bodyWeightDate = m.date
        }
        if let h = await height {
            next.heightCm = h.value
        }
        let rhr = await rhrSummary
        let hrv = await hrvSummary
        next.restingHeartRateBPM = rhr.latest
        next.restingHeartRateBaseline7DayBPM = rhr.priorDailyBaseline
        next.hrvSDNNMs = hrv.latest
        next.hrvBaseline7DayMs = hrv.priorDailyBaseline
        next.lastNightSleepHours = await sleepHours

        if biometrics != next {
            biometrics = next
        }
        return next
    }

    public func fetchRecentExternalWorkouts(
        days: Int = 90,
        limit: Int = 100,
        excludingUUIDs: Set<UUID> = [],
        excludingIDs: Set<UUID> = []
    ) async -> [ExternalHealthWorkoutDTO] {
        guard let store = healthStore else { return [] }

        let since = Date().addingTimeInterval(-Double(days) * 86_400.0)
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: limit
        )

        guard let workouts = try? await descriptor.result(for: store) else { return [] }
        let ownBundleID = Bundle.main.bundleIdentifier

 // Filter own iPhone/Watch workouts and already-imported/dismissed entries BEFORE fetching HR samples.
        var candidates: [(workout: HKWorkout, externalUUID: UUID?)] = []
        for w in workouts {
            let sourceBundle = w.sourceRevision.source.bundleIdentifier
            if let ownBundleID, sourceBundle == ownBundleID || sourceBundle.hasPrefix("\(ownBundleID).") {
                continue
            }
            if (w.metadata?[HKMetadataKeyWorkoutBrandName] as? String) == "OpenMotra" {
                continue
            }
            if excludingUUIDs.contains(w.uuid) {
                continue
            }
            let externalUUID = (w.metadata?[HKMetadataKeyExternalUUID] as? String).flatMap(UUID.init(uuidString:))
            if let ext = externalUUID, excludingIDs.contains(ext) {
                continue
            }
            candidates.append((w, externalUUID))
        }

        let hrMap: [UUID: [HealthHeartRateSample]] = await withTaskGroup(of: (UUID, [HealthHeartRateSample]).self) { group in
            for item in candidates.prefix(25) {
                let w = item.workout
                group.addTask {
                    let samples = await Self.fetchHeartRateSamples(store: store, start: w.startDate, end: w.endDate)
                    return (w.uuid, samples)
                }
            }
            var map: [UUID: [HealthHeartRateSample]] = [:]
            for await (id, samples) in group {
                map[id] = samples
            }
            return map
        }

        return candidates.map { item in
            let w = item.workout
            let kcal = w.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie())
            let distance = w.totalDistance?.doubleValue(for: .meter())
            let avgHRStat = w.statistics(for: HKQuantityType(.heartRate))?
                .averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            let isStrength = w.workoutActivityType == .traditionalStrengthTraining
                || w.workoutActivityType == .functionalStrengthTraining
                || w.workoutActivityType == .coreTraining

            return ExternalHealthWorkoutDTO(
                healthKitUUID: w.uuid,
                externalUUID: item.externalUUID,
                activityName: Self.displayName(for: w.workoutActivityType),
                isStrength: isStrength,
                startedAt: w.startDate,
                endedAt: w.endDate,
                activeCalories: kcal,
                averageHeartRateBPM: avgHRStat,
                distanceMeters: distance,
                sourceName: w.sourceRevision.source.name,
                heartRateSamples: hrMap[w.uuid] ?? []
            )
        }
    }

 // MARK: - Observers

    public func startObserving(onUpdate: @escaping @MainActor @Sendable () -> Void) {
        guard !isObserving, let store = healthStore else { return }
        isObserving = true

        let observedTypes: [HKSampleType] = [
            HKObjectType.workoutType(),
            HKQuantityType(.bodyMass),
        ]
        for sampleType in observedTypes {
            let query = HKObserverQuery(sampleType: sampleType, predicate: nil) { _, completionHandler, error in
 // Always invoke completionHandler so HealthKit does not throttle future deliveries.
                completionHandler()
                guard error == nil else { return }
                Task { @MainActor in
                    onUpdate()
                }
            }
            observerQueries.append(query)
            store.execute(query)
        }
    }

    public func setSyncing(_ syncing: Bool) {
        if isSyncing != syncing { isSyncing = syncing }
    }

 // MARK: - Helpers

    private func setConnectionState(_ next: HealthConnectionState) {
        if connectionState != next { connectionState = next }
    }

    private func setWriteCapabilities(_ next: HealthWriteCapabilities) {
        if writeCapabilities != next { writeCapabilities = next }
    }

    private func latestQuantitySample(
        store: HKHealthStore,
        type identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        maxAgeDays: Int?
    ) async -> (value: Double, date: Date)? {
        let predicate: NSPredicate? = maxAgeDays.map {
            HKQuery.predicateForSamples(
                withStart: Date().addingTimeInterval(-Double($0) * 86_400.0),
                end: nil,
                options: .strictStartDate
            )
        }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(identifier), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        return (sample.quantity.doubleValue(for: unit), sample.startDate)
    }

 /// Fetches recent quantity samples in a single HealthKit query and computes both the latest
 /// reading and a daily-averaged prior baseline (excluding today to prevent acute self-inclusion).
    private func recentDailyQuantitySummary(
        store: HKHealthStore,
        type identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        days: Int
    ) async -> (latest: Double?, priorDailyBaseline: Double?) {
        let now = Date()
        let predicate = HKQuery.predicateForSamples(
            withStart: now.addingTimeInterval(-Double(days) * 86_400.0),
            end: now,
            options: .strictStartDate
        )
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(identifier), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 300
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else {
            return (nil, nil)
        }
        let latest = samples.first.map { $0.quantity.doubleValue(for: unit) }.flatMap { $0.isFinite ? $0 : nil }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)

        var dayBuckets: [Date: [Double]] = [:]
        for s in samples {
            let v = s.quantity.doubleValue(for: unit)
            guard v.isFinite else { continue }
            let day = cal.startOfDay(for: s.startDate)
 // Exclude today's samples from the multi-day baseline
            guard day < todayStart else { continue }
            dayBuckets[day, default: []].append(v)
        }
        guard dayBuckets.count >= 2 else {
            return (latest, nil)
        }
        let dailyMeans = dayBuckets.values.map { vals in vals.reduce(0, +) / Double(vals.count) }
        let baseline = dailyMeans.reduce(0, +) / Double(dailyMeans.count)
        return (latest, baseline.isFinite ? baseline : nil)
    }

 /// Returns hours slept in the single most recent main sleep bout ending within the last 18 hours,
 /// clamping sample bounds and splitting nights across >2.5 h awake gaps so two consecutive nights
 /// are never double-counted.
    private func fetchLastNightSleepHours(store: HKHealthStore) async -> Double? {
        let now = Date()
        let windowStart = now.addingTimeInterval(-30.0 * 3600.0)
        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: now, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 500
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else { return nil }
        let asleepValues: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        ]
 // Clamp strictly to [windowStart, now] so samples overlapping the boundary aren't inflated
        let intervals: [(Date, Date)] = samples.compactMap { s in
            guard asleepValues.contains(s.value) else { return nil }
            let lo = max(windowStart, s.startDate)
            let hi = min(now, s.endDate)
            return hi > lo ? (lo, hi) : nil
        }.sorted { $0.0 < $1.0 }
        guard !intervals.isEmpty else { return nil }

 // Merge overlapping intervals (Watch + iPhone duplicate sources)
        var merged: [(Date, Date)] = [intervals[0]]
        for interval in intervals.dropFirst() {
            if interval.0 <= merged[merged.count - 1].1 {
                merged[merged.count - 1].1 = max(merged[merged.count - 1].1, interval.1)
            } else {
                merged.append(interval)
            }
        }

 // Partition into separate sleep bouts whenever awake gap exceeds 2.5 hours
        var bouts: [[(Date, Date)]] = [[merged[0]]]
        for seg in merged.dropFirst() {
            let prevEnd = bouts[bouts.count - 1].last!.1
            if seg.0.timeIntervalSince(prevEnd) > 2.5 * 3600.0 {
                bouts.append([seg])
            } else {
                bouts[bouts.count - 1].append(seg)
            }
        }

 // Prefer the most recent main sleep bout (>= 3.0 h) ending within the last 18 hours so a
 // short afternoon nap never replaces last night's full sleep; fall back to the longest bout.
        let cutoffEnd = now.addingTimeInterval(-18.0 * 3600.0)
        let eligible = bouts.compactMap { bout -> (end: Date, asleepSec: TimeInterval)? in
            guard let end = bout.last?.1, end >= cutoffEnd else { return nil }
            let sec = bout.reduce(0.0) { $0 + $1.1.timeIntervalSince($1.0) }
            return sec >= 2700 ? (end, sec) : nil
        }
        let chosen = eligible.last(where: { $0.asleepSec >= 10_800 })
            ?? eligible.max(by: { $0.asleepSec < $1.asleepSec })
        guard let latestBout = chosen else { return nil }
        return min(16.0, latestBout.asleepSec / 3600.0)
    }

    private nonisolated static func fetchHeartRateSamples(
        store: HKHealthStore,
        start: Date,
        end: Date
    ) async -> [HealthHeartRateSample] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 5_000
        )
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        let unit = HKUnit.count().unitDivided(by: .minute())
        return samples.map { HealthHeartRateSample(timestamp: $0.startDate, bpm: $0.quantity.doubleValue(for: unit)) }
    }

    private func existingWorkoutUUID(store: HKHealthStore, externalUUID: UUID) async -> UUID? {
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            allowedValues: [externalUUID.uuidString]
        )
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1
        )
        return try? await descriptor.result(for: store).first?.uuid
    }

    private static func activityType(for session: WorkoutSession) -> HKWorkoutActivityType {
        let low = session.title.lowercased()
        if session.isCardioOnly {
            if low.contains("run") { return .running }
            if low.contains("walk") || low.contains("hike") { return .walking }
            if low.contains("cycl") || low.contains("bike") { return .cycling }
        }
        return .traditionalStrengthTraining
    }

    private static func displayName(for type: HKWorkoutActivityType) -> String {
        switch type {
        case .traditionalStrengthTraining: return "Strength Training"
        case .functionalStrengthTraining: return "Functional Strength"
        case .walking: return "Outdoor Walk"
        case .running: return "Run"
        case .cycling: return "Cycling"
        case .highIntensityIntervalTraining: return "HIIT"
        case .coreTraining: return "Core Training"
        case .rowing: return "Rowing"
        case .swimming: return "Swimming"
        case .yoga: return "Yoga"
        case .hiking: return "Hike"
        case .elliptical: return "Elliptical"
        case .stairClimbing: return "Stair Climbing"
        default: return "Workout"
        }
    }
}
