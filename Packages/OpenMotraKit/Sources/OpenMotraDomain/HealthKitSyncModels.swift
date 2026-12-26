import Foundation

public enum WorkoutCategory: String, Codable, Sendable, Equatable {
    case strength
    case cardio
}

/// Pure-domain snapshot of biometric values synced from Apple Health.
public struct HealthBiometricsSnapshot: Codable, Sendable, Equatable {
    public var bodyWeightKg: Double?
    public var bodyWeightDate: Date?
    public var heightCm: Double?
    public var birthYear: Int?
    public var restingHeartRateBPM: Double?
    public var hrvSDNNMs: Double?
    public var restingHeartRateBaseline7DayBPM: Double?
    public var hrvBaseline7DayMs: Double?
    public var lastNightSleepHours: Double?

    public init(
        bodyWeightKg: Double? = nil,
        bodyWeightDate: Date? = nil,
        heightCm: Double? = nil,
        birthYear: Int? = nil,
        restingHeartRateBPM: Double? = nil,
        hrvSDNNMs: Double? = nil,
        restingHeartRateBaseline7DayBPM: Double? = nil,
        hrvBaseline7DayMs: Double? = nil,
        lastNightSleepHours: Double? = nil
    ) {
        self.bodyWeightKg = bodyWeightKg
        self.bodyWeightDate = bodyWeightDate
        self.heightCm = heightCm
        self.birthYear = birthYear
        self.restingHeartRateBPM = restingHeartRateBPM
        self.hrvSDNNMs = hrvSDNNMs
        self.restingHeartRateBaseline7DayBPM = restingHeartRateBaseline7DayBPM
        self.hrvBaseline7DayMs = hrvBaseline7DayMs
        self.lastNightSleepHours = lastNightSleepHours
    }

    public var hasAnyValue: Bool {
        bodyWeightKg != nil || heightCm != nil || restingHeartRateBPM != nil || hrvSDNNMs != nil || lastNightSleepHours != nil
    }
}

/// Pure-domain timestamped heart-rate sample used for zone bucketing and HealthKit writes.
public struct HealthHeartRateSample: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let bpm: Double

    public init(timestamp: Date, bpm: Double) {
        self.timestamp = timestamp
        self.bpm = bpm
    }

    public static func isValidBPM(_ bpm: Double) -> Bool {
        bpm > 20 && bpm < 260
    }
}

/// Pure-domain representation of an external workout returned from Apple Health.
public struct ExternalHealthWorkoutDTO: Sendable, Equatable {
    public let healthKitUUID: UUID
    public let externalUUID: UUID?
    public let activityName: String
    public let isStrength: Bool
    public let startedAt: Date
    public let endedAt: Date
    public let activeCalories: Double?
    public let averageHeartRateBPM: Double?
    public let distanceMeters: Double?
    public let sourceName: String?
    public let heartRateSamples: [HealthHeartRateSample]

    public init(
        healthKitUUID: UUID,
        externalUUID: UUID? = nil,
        activityName: String,
        isStrength: Bool = false,
        startedAt: Date,
        endedAt: Date,
        activeCalories: Double? = nil,
        averageHeartRateBPM: Double? = nil,
        distanceMeters: Double? = nil,
        sourceName: String? = nil,
        heartRateSamples: [HealthHeartRateSample] = []
    ) {
        self.healthKitUUID = healthKitUUID
        self.externalUUID = externalUUID
        self.activityName = activityName
        self.isStrength = isStrength
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeCalories = activeCalories
        self.averageHeartRateBPM = averageHeartRateBPM
        self.distanceMeters = distanceMeters
        self.sourceName = sourceName
        self.heartRateSamples = heartRateSamples
    }
}

/// Stateless mappers and deduplication rules shared between HealthKitManager and unit tests.
public enum HealthSyncMapper {
 /// Computes Zone 1–5 durations from timestamped heart-rate samples, clamping inter-sample gaps to 1–60 s.
    public static func computeHeartRateZones(
        samples: [HealthHeartRateSample],
        maxHeartRateBPM: Int
    ) -> HeartRateZones? {
        let valid = samples.filter { HealthHeartRateSample.isValidBPM($0.bpm) }.sorted { $0.timestamp < $1.timestamp }
        guard !valid.isEmpty else { return nil }

        var deltas: [TimeInterval] = []
        if valid.count >= 2 {
            deltas.reserveCapacity(valid.count - 1)
            for i in 0..<(valid.count - 1) {
                let dt = valid[i + 1].timestamp.timeIntervalSince(valid[i].timestamp)
                deltas.append(max(1.0, min(60.0, dt)))
            }
        }
        let sortedDeltas = deltas.sorted()
        let trailingDelta = sortedDeltas.isEmpty ? 5.0 : min(15.0, sortedDeltas[sortedDeltas.count / 2])

        var zones = HeartRateZones()
        for i in valid.indices {
            let duration = i < deltas.count ? deltas[i] : trailingDelta
            zones.add(seconds: duration, bpm: valid[i].bpm, maxHeartRateBPM: maxHeartRateBPM)
        }
        return zones.hasData ? zones : nil
    }

    public static func averageBPM(from samples: [HealthHeartRateSample]) -> Double? {
        let valid = samples.map(\.bpm).filter(HealthHeartRateSample.isValidBPM)
        guard !valid.isEmpty else { return nil }
        return valid.reduce(0, +) / Double(valid.count)
    }

    public static func toWorkoutSession(
        _ dto: ExternalHealthWorkoutDTO,
        maxHeartRateBPM: Int
    ) -> WorkoutSession {
        let avgHR: Double?
        if let explicit = dto.averageHeartRateBPM, HealthHeartRateSample.isValidBPM(explicit) {
            avgHR = explicit
        } else {
            avgHR = averageBPM(from: dto.heartRateSamples)
        }

        let zones = computeHeartRateZones(samples: dto.heartRateSamples, maxHeartRateBPM: maxHeartRateBPM)
        let duration = max(0, dto.endedAt.timeIntervalSince(dto.startedAt))

        var exercises: [WorkoutExerciseLog] = []
        if let dist = dto.distanceMeters, dist > 0 {
            exercises.append(
                WorkoutExerciseLog(
                    exerciseID: ExerciseCatalog.slugify(dto.activityName),
                    exerciseName: dto.activityName,
                    sets: [
                        WorkoutSetLog(
                            setIndex: 1,
                            weightKg: 0,
                            reps: 0,
                            setType: .working,
                            detectedAutomatically: false,
                            averageHeartRateBPM: avgHR,
                            completedAt: dto.endedAt,
                            isCompleted: true,
                            durationSeconds: duration > 0 ? duration : nil,
                            distanceMeters: dist
                        )
                    ]
                )
            )
        }

        return WorkoutSession(
            id: dto.externalUUID ?? dto.healthKitUUID,
            title: dto.activityName,
            startedAt: dto.startedAt,
            endedAt: dto.endedAt,
            exercises: exercises,
            averageHeartRateBPM: avgHR,
            activeCalories: dto.activeCalories.flatMap { $0 > 0 ? $0 : nil },
            sourceWearable: dto.sourceName ?? "Apple Health",
            heartRateZones: zones,
            healthKitUUID: dto.healthKitUUID,
            workoutCategory: dto.isStrength ? .strength : .cardio
        )
    }

 /// Deduplicates external workouts against existing history (and within `incoming`) by HK UUID, dismissed UUID, session ID, or start/duration overlap.
    public static func deduplicateExternalWorkouts(
        _ incoming: [WorkoutSession],
        against existing: [WorkoutSession],
        dismissedHKUUIDs: Set<UUID> = []
    ) -> [WorkoutSession] {
        var seenHKUUIDs = Set(existing.compactMap(\.healthKitUUID)).union(dismissedHKUUIDs)
        var seenIDs = Set(existing.map(\.id))
        var accepted: [WorkoutSession] = []

        func overlaps(_ candidate: WorkoutSession, with other: WorkoutSession) -> Bool {
            let startDiff = abs(candidate.startedAt.timeIntervalSince(other.startedAt))
            let durDiff = abs(candidate.durationSeconds - other.durationSeconds)
            return startDiff <= 120.0 && durDiff <= 180.0
        }

        for candidate in incoming {
            if let hk = candidate.healthKitUUID, seenHKUUIDs.contains(hk) { continue }
            if seenIDs.contains(candidate.id) { continue }
            if existing.contains(where: { overlaps(candidate, with: $0) }) { continue }
            if accepted.contains(where: { overlaps(candidate, with: $0) }) { continue }

            if let hk = candidate.healthKitUUID { seenHKUUIDs.insert(hk) }
            seenIDs.insert(candidate.id)
            accepted.append(candidate)
        }
        return accepted
    }

 /// Applies Apple Health biometrics into `UserProfile`, preserving manual height/birthYear edits and custom `maxHeartRateBPM`.
    @discardableResult
    public static func applyBiometrics(
        _ snapshot: HealthBiometricsSnapshot,
        to profile: inout UserProfile,
        now: Date = Date()
    ) -> Bool {
        var changed = false
        let defaults = UserProfile.default

        if let height = snapshot.heightCm,
           (100.0...250.0).contains(height),
           abs(profile.heightCm - defaults.heightCm) < 0.1,
           abs(height - profile.heightCm) >= 0.25 {
            profile.heightCm = height
            changed = true
        }

        if let birthYear = snapshot.birthYear,
           (1920...2016).contains(birthYear),
           profile.birthYear == defaults.birthYear,
           birthYear != profile.birthYear {
            let oldDefaultMaxHR = UserProfile.defaultMaxHeartRate(birthYear: profile.birthYear, now: now)
            let usesDefaultMaxHR = profile.maxHeartRateBPM == defaults.maxHeartRateBPM
                || abs(profile.maxHeartRateBPM - oldDefaultMaxHR) <= 2

            profile.birthYear = birthYear
            if usesDefaultMaxHR {
                profile.maxHeartRateBPM = UserProfile.defaultMaxHeartRate(birthYear: birthYear, now: now)
            }
            changed = true
        }

        if let weightKg = snapshot.bodyWeightKg, (25.0...250.0).contains(weightKg) {
            let sampleDate = snapshot.bodyWeightDate ?? now
            let latestEntryDate = profile.bodyWeightHistory.map(\.date).max() ?? .distantPast
            if sampleDate > latestEntryDate && abs(weightKg - profile.bodyWeightKg) >= 0.05 {
                profile.bodyWeightKg = weightKg
                profile.bodyWeightHistory.append(BodyWeightEntry(date: sampleDate, weightKg: weightKg))
                changed = true
            }
        }

        return changed
    }
}
