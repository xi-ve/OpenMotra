import Foundation

public enum StatsTimeRange: String, CaseIterable, Identifiable, Sendable {
    case sevenDays = "7D"
    case thirtyDays = "30D"
    case ninetyDays = "90D"
    case oneYear = "1Y"
    case allTime = "All"

    public var id: String { rawValue }
    public var label: String { rawValue }

    public var dropdownTitle: String {
        switch self {
        case .sevenDays: return "Last 7 Days"
        case .thirtyDays: return "Last 30 Days"
        case .ninetyDays: return "Last 90 Days"
        case .oneYear: return "Last Year"
        case .allTime: return "All Time"
        }
    }

    public func startDate(relativeTo now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .sevenDays:
            let todayStart = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -6, to: todayStart)
        case .thirtyDays:
            return calendar.date(byAdding: .day, value: -30, to: now)
        case .ninetyDays:
            return calendar.date(byAdding: .day, value: -90, to: now)
        case .oneYear:
            return calendar.date(byAdding: .year, value: -1, to: now)
        case .allTime:
            return nil
        }
    }
}

/// Canonical 6-axis radar muscle buckets in OpenMotra `Trends -> Muscle Groups`.
public enum MuscleRadarAxis: String, CaseIterable, Identifiable, Sendable {
    case back = "Back"
    case shoulders = "Shoulders"
    case core = "Core"
    case arms = "Arms"
    case chest = "Chest"
    case legs = "Legs"

    public var id: String { rawValue }
    public var displayName: String { rawValue }

    public static func axis(for muscle: MuscleGroup) -> MuscleRadarAxis {
        switch muscle {
        case .upperBack, .lats:
            return .back
        case .frontDelts, .sideDelts, .rearDelts:
            return .shoulders
        case .core:
            return .core
        case .biceps, .triceps, .forearms:
            return .arms
        case .chest:
            return .chest
        case .quads, .hamstrings, .glutes, .calves:
            return .legs
        }
    }
}

public struct MuscleRadarBucket: Sendable, Equatable, Identifiable {
    public var id: String { axis.rawValue }
    public let axis: MuscleRadarAxis
    public let reps: Int
    public let sets: Int
    public let volumeKg: Double

    public init(axis: MuscleRadarAxis, reps: Int, sets: Int, volumeKg: Double) {
        self.axis = axis
        self.reps = reps
        self.sets = sets
        self.volumeKg = volumeKg
    }
}

public enum TrainingTimeOfDay: String, Sendable, Equatable, CaseIterable {
    case morning
    case afternoon
    case evening
    case lateNight

    public var displayName: String {
        switch self {
        case .morning: return "Morning"
        case .afternoon: return "Afternoon"
        case .evening: return "Evening"
        case .lateNight: return "Late Night"
        }
    }

    public var symbolName: String {
        switch self {
        case .morning: return "sunrise.fill"
        case .afternoon: return "sun.max.fill"
        case .evening: return "sunset.fill"
        case .lateNight: return "moon.stars.fill"
        }
    }

    public static func bucket(forHour hour: Int) -> TrainingTimeOfDay {
        switch hour {
        case 5..<12: return .morning
        case 12..<17: return .afternoon
        case 17..<22: return .evening
        default: return .lateNight
        }
    }
}

public struct TonnageComparison: Sendable, Equatable {
    public let count: Double
    public let objectName: String
    public let symbolName: String

    public init(count: Double, objectName: String, symbolName: String) {
        self.count = count
        self.objectName = objectName
        self.symbolName = symbolName
    }

    private static let enUSLocale = Locale(identifier: "en_US")

    public var formattedSummary: String {
        guard count.isFinite, count >= 0, count < Double(Int.max / 2) else {
            return "≈ 0 \(objectName)"
        }
        let formattedCount: String
        if count >= 100 || abs(count - count.rounded()) < 0.05 {
            formattedCount = Int(count.rounded()).formatted(.number.locale(Self.enUSLocale))
        } else {
            formattedCount = String(format: "%.1f", count)
        }
        return "≈ \(formattedCount) \(objectName)"
    }
}

public struct SessionVolumeRecord: Sendable, Equatable {
    public let sessionID: UUID
    public let title: String
    public let date: Date
    public let volumeKg: Double

    public init(sessionID: UUID, title: String, date: Date, volumeKg: Double) {
        self.sessionID = sessionID
        self.title = title
        self.date = date
        self.volumeKg = volumeKg
    }
}

public struct SessionDurationRecord: Sendable, Equatable {
    public let sessionID: UUID
    public let title: String
    public let date: Date
    public let durationSeconds: TimeInterval

    public init(sessionID: UUID, title: String, date: Date, durationSeconds: TimeInterval) {
        self.sessionID = sessionID
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds
    }
}

public struct HeaviestLiftRecord: Sendable, Equatable {
    public let exerciseID: String
    public let exerciseName: String
 /// Effective total load in kg (2× logged dumbbell weight when in per-hand mode).
    public let weightKg: Double
 /// Raw logged weight in kg (single-hand weight for dumbbells).
    public let loggedWeightKg: Double
    public let isPerHandDumbbell: Bool
    public let reps: Int
    public let date: Date

    public init(
        exerciseID: String,
        exerciseName: String,
        weightKg: Double,
        loggedWeightKg: Double? = nil,
        isPerHandDumbbell: Bool = false,
        reps: Int,
        date: Date
    ) {
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.weightKg = weightKg
        self.loggedWeightKg = loggedWeightKg ?? weightKg
        self.isPerHandDumbbell = isPerHandDumbbell
        self.reps = reps
        self.date = date
    }
}

public struct WeekdayDistributionStat: Sendable, Equatable, Identifiable {
 /// Monday = 0 ... Sunday = 6
    public let id: Int
    public let shortLabel: String
    public let fullName: String
    public let workoutCount: Int

    public init(id: Int, shortLabel: String, fullName: String, workoutCount: Int) {
        self.id = id
        self.shortLabel = shortLabel
        self.fullName = fullName
        self.workoutCount = workoutCount
    }
}

public struct ExerciseVolumeStat: Sendable, Equatable, Identifiable {
    public var id: String { exerciseID }
    public let exerciseID: String
    public let exerciseName: String
    public let sessionsCount: Int
    public let totalSets: Int
    public let totalReps: Int
    public let totalVolumeKg: Double
    public let bestWeightKg: Double

    public init(
        exerciseID: String,
        exerciseName: String,
        sessionsCount: Int,
        totalSets: Int,
        totalReps: Int,
        totalVolumeKg: Double,
        bestWeightKg: Double
    ) {
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.sessionsCount = sessionsCount
        self.totalSets = totalSets
        self.totalReps = totalReps
        self.totalVolumeKg = totalVolumeKg
        self.bestWeightKg = bestWeightKg
    }
}

public struct MuscleVolumeShare: Sendable, Equatable, Identifiable {
    public var id: String { muscle.rawValue }
    public let muscle: MuscleGroup
    public let workingSets: Int
    public let share: Double

    public init(muscle: MuscleGroup, workingSets: Int, share: Double) {
        self.muscle = muscle
        self.workingSets = workingSets
        self.share = share
    }
}

public enum VolumeTrendGranularity: String, Sendable, Equatable {
    case daily
    case weekly
    case monthly
    case quarterly

    public var chartTitle: String {
        switch self {
        case .daily: return "Daily Volume"
        case .weekly: return "Weekly Volume"
        case .monthly: return "Monthly Volume"
        case .quarterly: return "Quarterly Volume"
        }
    }
}

public struct VolumeTrendBucket: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let volumeKg: Double
    public let workoutCount: Int
    public let periodStart: Date

    public init(
        id: String,
        label: String,
        volumeKg: Double,
        workoutCount: Int,
        periodStart: Date = .distantPast
    ) {
        self.id = id
        self.label = label
        self.volumeKg = volumeKg
        self.workoutCount = workoutCount
        self.periodStart = periodStart
    }
}

/// Complete, auditable local training analytics computed purely from user workout history.
public struct TrainingStatistics: Sendable, Equatable {
    public let range: StatsTimeRange
    public let totalWorkouts: Int
    public let strengthWorkouts: Int
    public let cardioWorkouts: Int
    public let totalVolumeKg: Double
    public let totalSets: Int
    public let totalReps: Int
    public let uniqueExercisesCount: Int
    public let totalDurationSeconds: TimeInterval
    public let averageDurationSeconds: TimeInterval
    public let totalActiveCalories: Double
    public let averageWorkoutsPerWeek: Double
    public let currentWeeklyStreak: Int
    public let longestWeeklyStreak: Int
    public let activeDaysCount: Int
    public let averageHeartRateBPM: Double?
    public let averageEffortRPE: Double?
    public let autoTrackedSetRatio: Double?
    public let aggregateHeartRateZones: HeartRateZones?
    public let tonnageComparison: TonnageComparison?
    public let heaviestSession: SessionVolumeRecord?
    public let heaviestLift: HeaviestLiftRecord?
    public let longestSession: SessionDurationRecord?
    public let weekdayDistribution: [WeekdayDistributionStat]
    public let favoriteWeekday: WeekdayDistributionStat?
    public let peakTimeOfDay: TrainingTimeOfDay?
    public let topExercises: [ExerciseVolumeStat]
    public let allExerciseStats: [ExerciseVolumeStat]
    public let muscleDistribution: [MuscleVolumeShare]
    public let muscleRadar: [MuscleRadarBucket]
    public let volumeTrend: [VolumeTrendBucket]
    public let volumeTrendGranularity: VolumeTrendGranularity
}

public enum TrainingStatsEngine {
    private static let weekdayMeta: [(short: String, full: String)] = [
        ("M", "Monday"),
        ("T", "Tuesday"),
        ("W", "Wednesday"),
        ("T", "Thursday"),
        ("F", "Friday"),
        ("S", "Saturday"),
        ("S", "Sunday"),
    ]

 /// Computes complete training statistics for a selected time window.
    public static func compute(
        sessions allSessions: [WorkoutSession],
        range: StatsTimeRange = .allTime,
        dumbbellMode: DumbbellWeightMode = .perHand,
        catalog: ExerciseCatalog = .shared,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TrainingStatistics {
        let cutoff = range.startDate(relativeTo: now, calendar: calendar)
        let sessions = allSessions.filter { session in
            guard let cutoff else { return true }
            return session.startedAt >= cutoff
        }

        let currentStreak = PREngine.weeklyStreak(sessions: allSessions, now: now, calendar: calendar)
        let longestStreak = longestWeeklyStreak(sessions: allSessions, calendar: calendar)

        var strengthCount = 0
        var cardioCount = 0
        var totalVolKg = 0.0
        var totalSets = 0
        var totalReps = 0
        var autoTrackedSets = 0
        var uniqueExIDs = Set<String>()
        var totalDuration: TimeInterval = 0
        var durationCount = 0
        var totalCalories = 0.0
        var hrSum = 0.0
        var hrCount = 0
        var rpeSum = 0.0
        var rpeCount = 0
        var aggZones = HeartRateZones()
        var activeDays = Set<Date>()

        var weekdayCounts = Array(repeating: 0, count: 7)
        var timeOfDayCounts: [TrainingTimeOfDay: Int] = [:]

        var bestSessionVol: SessionVolumeRecord?
        var bestLift: HeaviestLiftRecord?
        var longestDur: SessionDurationRecord?

        struct ExAccum {
            var name: String
            var sessionIDs = Set<UUID>()
            var sets: Int = 0
            var reps: Int = 0
            var volumeKg: Double = 0
            var bestWeightKg: Double = 0
        }
        var exMap: [String: ExAccum] = [:]
        var muscleWorkingSets: [MuscleGroup: Int] = [:]
        struct RadarAccum { var reps: Int = 0; var sets: Int = 0; var volumeKg: Double = 0 }
        var radarMap: [MuscleRadarAxis: RadarAccum] = [:]

        var sessionVolumes: [(session: WorkoutSession, volumeKg: Double)] = []
        sessionVolumes.reserveCapacity(sessions.count)

        for session in sessions {
            if session.isCardioOnly {
                cardioCount += 1
            } else {
                strengthCount += 1
            }

            if let dur = session.completedDurationSeconds {
                totalDuration += dur
                durationCount += 1
                if longestDur == nil || dur > longestDur!.durationSeconds {
                    longestDur = SessionDurationRecord(
                        sessionID: session.id,
                        title: session.title,
                        date: session.startedAt,
                        durationSeconds: dur
                    )
                }
            }

            if let cal = session.activeCalories, cal.isFinite, cal > 0 {
                totalCalories += cal
            }
            if let hr = session.averageHeartRateBPM, hr.isFinite, hr > 30, hr < 240 {
                hrSum += hr
                hrCount += 1
            }
            if let rpe = session.perceivedExertion, rpe >= 1, rpe <= 10 {
                rpeSum += Double(rpe)
                rpeCount += 1
            }
            if let zones = session.heartRateZones, zones.hasData {
                aggZones.zone1Seconds += zones.zone1Seconds
                aggZones.zone2Seconds += zones.zone2Seconds
                aggZones.zone3Seconds += zones.zone3Seconds
                aggZones.zone4Seconds += zones.zone4Seconds
                aggZones.zone5Seconds += zones.zone5Seconds
            }

            activeDays.insert(calendar.startOfDay(for: session.startedAt))

            let rawWeekday = calendar.component(.weekday, from: session.startedAt) // Sun=1..Sat=7
            let monBased = (rawWeekday + 5) % 7
            weekdayCounts[monBased] += 1

            let hour = calendar.component(.hour, from: session.startedAt)
            let tod = TrainingTimeOfDay.bucket(forHour: hour)
            timeOfDayCounts[tod, default: 0] += 1

            var sessionVolKg = 0.0
            for ex in session.exercises {
                let completedSets = ex.sets.filter(\.isCompleted)
                guard !completedSets.isEmpty else { continue }
                uniqueExIDs.insert(ex.exerciseID)

                let def = catalog.exercise(id: ex.exerciseID)
                let isDBPerHand = dumbbellMode == .perHand && def?.equipment == .dumbbell
                let mult = isDBPerHand ? 2.0 : 1.0

                var acc = exMap[ex.exerciseID] ?? ExAccum(name: ex.exerciseName)
                acc.sessionIDs.insert(session.id)

                var workingForExercise = 0
                var workingRepsForExercise = 0
                var workingVolForExercise = 0.0
                for s in completedSets {
                    let safeReps = max(0, s.reps)
                    let safeWeight = (s.weightKg.isFinite && s.weightKg >= 0) ? s.weightKg : 0.0
                    let setVol = safeWeight * Double(safeReps) * mult
                    totalSets += 1
                    totalReps += safeReps
                    if s.detectedAutomatically {
                        autoTrackedSets += 1
                    }
                    acc.sets += 1
                    acc.reps += safeReps
                    acc.volumeKg += setVol
                    sessionVolKg += setVol
                    if safeWeight > acc.bestWeightKg {
                        acc.bestWeightKg = safeWeight
                    }
                    if s.setType != .warmup {
                        workingForExercise += 1
                        workingRepsForExercise += safeReps
                        workingVolForExercise += setVol
                        let effectiveLoadKg = safeWeight * mult
                        if effectiveLoadKg > 0 && safeReps > 0 {
                            if bestLift == nil || effectiveLoadKg > bestLift!.weightKg
                                || (abs(effectiveLoadKg - bestLift!.weightKg) < 0.01 && safeReps > bestLift!.reps) {
                                bestLift = HeaviestLiftRecord(
                                    exerciseID: ex.exerciseID,
                                    exerciseName: ex.exerciseName,
                                    weightKg: effectiveLoadKg,
                                    loggedWeightKg: safeWeight,
                                    isPerHandDumbbell: isDBPerHand,
                                    reps: safeReps,
                                    date: session.startedAt
                                )
                            }
                        }
                    }
                }
                exMap[ex.exerciseID] = acc

                if workingForExercise > 0, let def {
                    var seenAxes = Set<MuscleRadarAxis>()
                    for m in def.primaryMuscles {
                        muscleWorkingSets[m, default: 0] += workingForExercise
                        let axis = MuscleRadarAxis.axis(for: m)
                        if seenAxes.insert(axis).inserted {
                            var ra = radarMap[axis] ?? RadarAccum()
                            ra.sets += workingForExercise
                            ra.reps += workingRepsForExercise
                            ra.volumeKg += workingVolForExercise
                            radarMap[axis] = ra
                        }
                    }
                }
            }

            totalVolKg += sessionVolKg
            sessionVolumes.append((session: session, volumeKg: sessionVolKg))
            if sessionVolKg > 0, (bestSessionVol == nil || sessionVolKg > bestSessionVol!.volumeKg) {
                bestSessionVol = SessionVolumeRecord(
                    sessionID: session.id,
                    title: session.title,
                    date: session.startedAt,
                    volumeKg: sessionVolKg
                )
            }
        }

        let avgDuration = durationCount > 0 ? (totalDuration / Double(durationCount)) : 0
        let avgHR = hrCount > 0 ? (hrSum / Double(hrCount)) : nil
        let avgRPE = rpeCount > 0 ? (rpeSum / Double(rpeCount)) : nil
        let autoRatio: Double? = (totalSets > 0 && autoTrackedSets > 0)
            ? (Double(autoTrackedSets) / Double(totalSets))
            : nil

        let weeksSpan = computeWeeksSpan(sessions: sessions, range: range, now: now)
        let workoutsPerWeek = sessions.isEmpty ? 0.0 : (Double(sessions.count) / max(1.0, weeksSpan))

        let weekdayStats = (0..<7).map { idx in
            WeekdayDistributionStat(
                id: idx,
                shortLabel: weekdayMeta[idx].short,
                fullName: weekdayMeta[idx].full,
                workoutCount: weekdayCounts[idx]
            )
        }
        let favDay = weekdayStats.max(by: { $0.workoutCount < $1.workoutCount }).flatMap {
            $0.workoutCount > 0 ? $0 : nil
        }

        let peakTOD = timeOfDayCounts.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key.rawValue > rhs.key.rawValue
        })?.key

        let allExerciseStats: [ExerciseVolumeStat] = exMap.map { key, acc in
            ExerciseVolumeStat(
                exerciseID: key,
                exerciseName: acc.name,
                sessionsCount: acc.sessionIDs.count,
                totalSets: acc.sets,
                totalReps: acc.reps,
                totalVolumeKg: acc.volumeKg,
                bestWeightKg: acc.bestWeightKg
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalSets != rhs.totalSets { return lhs.totalSets > rhs.totalSets }
            return lhs.totalVolumeKg > rhs.totalVolumeKg
        }
        let topExercises: [ExerciseVolumeStat] = Array(allExerciseStats.prefix(5))

        let muscleRadar: [MuscleRadarBucket] = MuscleRadarAxis.allCases.map { axis in
            let ra = radarMap[axis] ?? RadarAccum()
            return MuscleRadarBucket(axis: axis, reps: ra.reps, sets: ra.sets, volumeKg: ra.volumeKg)
        }

        let totalMuscleSets = max(1, muscleWorkingSets.values.reduce(0, +))
        let muscleShares: [MuscleVolumeShare] = muscleWorkingSets
            .filter { $0.value > 0 }
            .map { muscle, sets in
                MuscleVolumeShare(
                    muscle: muscle,
                    workingSets: sets,
                    share: Double(sets) / Double(totalMuscleSets)
                )
            }
            .sorted { lhs, rhs in
                if lhs.workingSets != rhs.workingSets { return lhs.workingSets > rhs.workingSets }
                return lhs.muscle.displayName < rhs.muscle.displayName
            }

        let (trend, granularity) = buildVolumeTrend(
            sessionVolumes: sessionVolumes,
            range: range,
            cutoff: cutoff,
            now: now,
            calendar: calendar
        )

        return TrainingStatistics(
            range: range,
            totalWorkouts: sessions.count,
            strengthWorkouts: strengthCount,
            cardioWorkouts: cardioCount,
            totalVolumeKg: totalVolKg,
            totalSets: totalSets,
            totalReps: totalReps,
            uniqueExercisesCount: uniqueExIDs.count,
            totalDurationSeconds: totalDuration,
            averageDurationSeconds: avgDuration,
            totalActiveCalories: totalCalories,
            averageWorkoutsPerWeek: workoutsPerWeek,
            currentWeeklyStreak: currentStreak,
            longestWeeklyStreak: longestStreak,
            activeDaysCount: activeDays.count,
            averageHeartRateBPM: avgHR,
            averageEffortRPE: avgRPE,
            autoTrackedSetRatio: autoRatio,
            aggregateHeartRateZones: aggZones.hasData ? aggZones : nil,
            tonnageComparison: tonnageComparison(forKg: totalVolKg),
            heaviestSession: bestSessionVol,
            heaviestLift: bestLift,
            longestSession: longestDur,
            weekdayDistribution: weekdayStats,
            favoriteWeekday: favDay,
            peakTimeOfDay: peakTOD,
            topExercises: topExercises,
            allExerciseStats: allExerciseStats,
            muscleDistribution: muscleShares,
            muscleRadar: muscleRadar,
            volumeTrend: trend,
            volumeTrendGranularity: granularity
        )
    }

 /// Computes longest consecutive Monday-anchored calendar-week streak across history.
    public static func longestWeeklyStreak(sessions: [WorkoutSession], calendar: Calendar = .current) -> Int {
        guard !sessions.isEmpty else { return 0 }
        let weekStarts = Set(sessions.map { PREngine.mondayWeekStart(for: $0.startedAt, calendar: calendar) })
        let sorted = weekStarts.sorted()
        guard !sorted.isEmpty else { return 0 }

        var best = 1
        var current = 1
        for i in 1..<sorted.count {
            let days = calendar.dateComponents([.day], from: sorted[i - 1], to: sorted[i]).day ?? 0
            if days == 7 {
                current += 1
                best = max(best, current)
            } else if days > 7 {
                current = 1
            }
        }
        return best
    }

 /// Returns a clean, memorable real-world mass comparison for lifted tonnage.
    public static func tonnageComparison(forKg kg: Double) -> TonnageComparison? {
        guard kg.isFinite, kg >= 400 else { return nil }
        let tiers: [(massKg: Double, singular: String, plural: String, icon: String)] = [
            (2_000_000, "Shuttle", "Shuttles", "airplane"),
            (140_000, "Blue Whale", "Blue Whales", "water.waves"),
            (41_400, "Boeing 737", "Boeing 737s", "airplane"),
            (11_500, "School Bus", "School Buses", "bus.fill"),
            (6_000, "Elephant", "Elephants", "pawprint.fill"),
            (1_400, "Car", "Cars", "car.fill"),
            (480, "Grand Piano", "Grand Pianos", "pianokeys"),
        ]
        for tier in tiers {
            let ratio = kg / tier.massKg
            if ratio >= 1.0 {
                let name = abs(ratio - 1.0) < 0.05 ? tier.singular : tier.plural
                return TonnageComparison(count: ratio, objectName: name, symbolName: tier.icon)
            }
        }
        let ratio = kg / 480.0
        let name = abs(ratio - 1.0) < 0.05 ? "Grand Piano" : "Grand Pianos"
        return TonnageComparison(count: ratio, objectName: name, symbolName: "pianokeys")
    }

    private static func computeWeeksSpan(sessions: [WorkoutSession], range: StatsTimeRange, now: Date) -> Double {
        switch range {
        case .sevenDays:
            return 1.0
        case .thirtyDays:
            return 30.0 / 7.0
        case .ninetyDays:
            return 90.0 / 7.0
        case .oneYear:
            return 52.0
        case .allTime:
            guard let earliest = sessions.map(\.startedAt).min() else { return 1.0 }
            let latest = max(now, sessions.map(\.startedAt).max() ?? now)
            let days = max(7.0, latest.timeIntervalSince(earliest) / 86400.0)
            return days / 7.0
        }
    }

    private static func buildVolumeTrend(
        sessionVolumes: [(session: WorkoutSession, volumeKg: Double)],
        range: StatsTimeRange,
        cutoff: Date?,
        now: Date,
        calendar: Calendar
    ) -> ([VolumeTrendBucket], VolumeTrendGranularity) {
        guard !sessionVolumes.isEmpty else {
            let defaultGran: VolumeTrendGranularity = range == .sevenDays ? .daily : ((range == .thirtyDays || range == .ninetyDays) ? .weekly : .monthly)
            return ([], defaultGran)
        }
        let earliestDate = sessionVolumes.map(\.session.startedAt).min() ?? now
        let latestDate = sessionVolumes.map(\.session.startedAt).max() ?? now
        let anchor = max(now, latestDate)

        switch range {
        case .sevenDays:
            let todayStart = calendar.startOfDay(for: anchor)
            let buckets: [VolumeTrendBucket] = (0..<7).reversed().map { daysAgo in
                let start = calendar.date(byAdding: .day, value: -daysAgo, to: todayStart) ?? todayStart
                let end = calendar.date(byAdding: .day, value: 1, to: start) ?? anchor
                let matching = sessionVolumes.filter { $0.session.startedAt >= start && $0.session.startedAt < end }
                let vol = matching.reduce(0.0) { $0 + $1.volumeKg }
                let label = start.formatted(.dateTime.weekday(.narrow))
                return VolumeTrendBucket(
                    id: "d-\(Int(start.timeIntervalSince1970))",
                    label: label,
                    volumeKg: vol,
                    workoutCount: matching.count,
                    periodStart: start
                )
            }
            return (buckets, .daily)

        case .thirtyDays, .ninetyDays:
            let thisMonday = PREngine.mondayWeekStart(for: anchor, calendar: calendar)
            let defaultWeeks = range == .thirtyDays ? 5 : 13
            let rangeStartDate = min(cutoff ?? earliestDate, earliestDate)
            let firstNeededMonday = PREngine.mondayWeekStart(for: rangeStartDate, calendar: calendar)
            let spanDays = max(0, calendar.dateComponents([.day], from: firstNeededMonday, to: thisMonday).day ?? 0)
            let numWeeks = max(defaultWeeks, (spanDays / 7) + 1)

            let buckets: [VolumeTrendBucket] = (0..<numWeeks).reversed().map { weeksAgo in
                let start = calendar.date(byAdding: .day, value: -(weeksAgo * 7), to: thisMonday) ?? thisMonday
                let end = calendar.date(byAdding: .day, value: 7, to: start) ?? anchor
                let matching = sessionVolumes.filter { $0.session.startedAt >= start && $0.session.startedAt < end }
                let vol = matching.reduce(0.0) { $0 + $1.volumeKg }
                let label: String
                if weeksAgo == 0 {
                    label = "Now"
                } else if numWeeks <= 6 {
                    label = "-\(weeksAgo)w"
                } else {
                    label = start.formatted(.dateTime.month(.abbreviated).day())
                }
                return VolumeTrendBucket(
                    id: "w-\(Int(start.timeIntervalSince1970))",
                    label: label,
                    volumeKg: vol,
                    workoutCount: matching.count,
                    periodStart: start
                )
            }
            return (buckets, .weekly)

        case .oneYear, .allTime:
            let anchorMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)) ?? anchor
            let earliestMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: earliestDate)) ?? anchorMonthStart
            let firstMonthStart: Date
            if range == .oneYear {
                let elevenMonthsAgo = calendar.date(byAdding: .month, value: -11, to: anchorMonthStart) ?? anchorMonthStart
                firstMonthStart = min(elevenMonthsAgo, earliestMonthStart)
            } else {
                let threeMonthsAgo = calendar.date(byAdding: .month, value: -3, to: anchorMonthStart) ?? anchorMonthStart
                firstMonthStart = min(threeMonthsAgo, earliestMonthStart)
            }

            let monthDiff = max(0, calendar.dateComponents([.month], from: firstMonthStart, to: anchorMonthStart).month ?? 0)
            let monthCount = monthDiff + 1

 // Use quarterly buckets only for > 24-month histories so every workout across all years is visible
            if range == .allTime && monthCount > 24 {
                let eComps = calendar.dateComponents([.year, .month], from: earliestMonthStart)
                let aComps = calendar.dateComponents([.year, .month], from: anchorMonthStart)
                let startQMonth = (((eComps.month ?? 1) - 1) / 3) * 3 + 1
                let endQMonth = (((aComps.month ?? 1) - 1) / 3) * 3 + 1
                let firstQuarter = calendar.date(from: DateComponents(year: eComps.year, month: startQMonth, day: 1)) ?? earliestMonthStart
                let lastQuarter = calendar.date(from: DateComponents(year: aComps.year, month: endQMonth, day: 1)) ?? anchorMonthStart

                var buckets: [VolumeTrendBucket] = []
                var cursor = firstQuarter
                while cursor <= lastQuarter {
                    guard let next = calendar.date(byAdding: .month, value: 3, to: cursor) else { break }
                    let matching = sessionVolumes.filter { $0.session.startedAt >= cursor && $0.session.startedAt < next }
                    let vol = matching.reduce(0.0) { $0 + $1.volumeKg }
                    let c = calendar.dateComponents([.year, .month], from: cursor)
                    let q = (((c.month ?? 1) - 1) / 3) + 1
                    let yr2 = (c.year ?? 0) % 100
                    buckets.append(VolumeTrendBucket(
                        id: "q-\(c.year ?? 0)-\(q)",
                        label: String(format: "Q%d '%02d", q, yr2),
                        volumeKg: vol,
                        workoutCount: matching.count,
                        periodStart: cursor
                    ))
                    cursor = next
                }
                return (buckets, .quarterly)
            }

            let spansMultipleYears = calendar.component(.year, from: firstMonthStart) != calendar.component(.year, from: anchorMonthStart)
            let buckets: [VolumeTrendBucket] = (0..<monthCount).map { offset in
                let start = calendar.date(byAdding: .month, value: offset, to: firstMonthStart) ?? firstMonthStart
                let end = calendar.date(byAdding: .month, value: 1, to: start) ?? anchor
                let matching = sessionVolumes.filter { $0.session.startedAt >= start && $0.session.startedAt < end }
                let vol = matching.reduce(0.0) { $0 + $1.volumeKg }
                let comps = calendar.dateComponents([.year, .month], from: start)
                let mShort = start.formatted(.dateTime.month(.abbreviated))
                let showYear = spansMultipleYears && (offset == 0 || comps.month == 1)
                let label = showYear ? String(format: "%@ '%02d", mShort, (comps.year ?? 0) % 100) : mShort
                return VolumeTrendBucket(
                    id: String(format: "m-%04d-%02d", comps.year ?? 0, comps.month ?? 0),
                    label: label,
                    volumeKg: vol,
                    workoutCount: matching.count,
                    periodStart: start
                )
            }
            return (buckets, .monthly)
        }
    }
}
