import Foundation

public struct ExercisePRSummary: Sendable, Equatable, Identifiable {
    public var id: String { exerciseID }
    public let exerciseID: String
    public let exerciseName: String
    public let maxWeightKg: Double
    public let best1RMKg: Double
    public let bestSetVolumeKg: Double
    public let totalSets: Int
    public let totalSessions: Int
    public let achievedAt: Date

    public init(
        exerciseID: String,
        exerciseName: String,
        maxWeightKg: Double,
        best1RMKg: Double,
        bestSetVolumeKg: Double,
        totalSets: Int,
        totalSessions: Int,
        achievedAt: Date
    ) {
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.maxWeightKg = maxWeightKg
        self.best1RMKg = best1RMKg
        self.bestSetVolumeKg = bestSetVolumeKg
        self.totalSets = totalSets
        self.totalSessions = totalSessions
        self.achievedAt = achievedAt
    }
}

public struct SetPRBadges: Sendable, Equatable {
    public let isWeightPR: Bool
    public let is1RMPR: Bool
    public let isVolumePR: Bool

    public var hasAnyPR: Bool { isWeightPR || is1RMPR || isVolumePR }

    public init(isWeightPR: Bool, is1RMPR: Bool, isVolumePR: Bool) {
        self.isWeightPR = isWeightPR
        self.is1RMPR = is1RMPR
        self.isVolumePR = isVolumePR
    }
}

public struct SessionPRHighlight: Sendable, Equatable, Identifiable {
    public let id: String
    public let exerciseID: String
    public let exerciseName: String
    public let metricLabel: String
    public let valueKg: Double

    public init(exerciseID: String, exerciseName: String, metricLabel: String, valueKg: Double) {
        self.id = "\(exerciseID)-\(metricLabel)"
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.metricLabel = metricLabel
        self.valueKg = valueKg
    }
}

/// 100% local Personal Record (PR) and training consistency streak analytics.
public enum PREngine {

    public static func allExercisePRs(sessions: [WorkoutSession]) -> [ExercisePRSummary] {
        struct Accum {
            var name: String
            var maxWeight: Double = 0
            var best1RM: Double = 0
            var bestVol: Double = 0
            var totalSets: Int = 0
            var sessionIDs: Set<UUID> = []
            var achievedAt: Date = .distantPast
        }

        var map: [String: Accum] = [:]
        for session in sessions {
            for ex in session.exercises {
                var acc = map[ex.exerciseID] ?? Accum(name: ex.exerciseName)
                acc.sessionIDs.insert(session.id)
                for set in ex.sets where set.isCompleted && set.setType != .warmup && set.reps > 0 {
                    acc.totalSets += 1
                    if set.weightKg > acc.maxWeight {
                        acc.maxWeight = set.weightKg
                    }
                    if set.estimated1RMKg > acc.best1RM {
                        acc.best1RM = set.estimated1RMKg
                        acc.achievedAt = session.startedAt
                    }
                    if set.volumeKg > acc.bestVol {
                        acc.bestVol = set.volumeKg
                    }
                }
                map[ex.exerciseID] = acc
            }
        }

        return map
            .filter { $0.value.totalSets > 0 }
            .map { key, acc in
                ExercisePRSummary(
                    exerciseID: key,
                    exerciseName: acc.name,
                    maxWeightKg: acc.maxWeight,
                    best1RMKg: acc.best1RM,
                    bestSetVolumeKg: acc.bestVol,
                    totalSets: acc.totalSets,
                    totalSessions: acc.sessionIDs.count,
                    achievedAt: acc.achievedAt == .distantPast ? Date() : acc.achievedAt
                )
            }
            .sorted { $0.best1RMKg > $1.best1RMKg }
    }

    public static func checkSetPR(
        exerciseID: String,
        weightKg: Double,
        reps: Int,
        priorHistory: [WorkoutSession]
    ) -> SetPRBadges {
        guard weightKg > 0, reps > 0 else {
            return SetPRBadges(isWeightPR: false, is1RMPR: false, isVolumePR: false)
        }
        var priorMaxWeight = 0.0
        var priorBest1RM = 0.0
        var priorBestVol = 0.0
        var foundPrior = false

        for session in priorHistory {
            for ex in session.exercises where ex.exerciseID == exerciseID {
                for s in ex.sets where s.isCompleted && s.setType != .warmup && s.reps > 0 {
                    foundPrior = true
                    priorMaxWeight = max(priorMaxWeight, s.weightKg)
                    priorBest1RM = max(priorBest1RM, s.estimated1RMKg)
                    priorBestVol = max(priorBestVol, s.volumeKg)
                }
            }
        }
        guard foundPrior else {
            return SetPRBadges(isWeightPR: false, is1RMPR: false, isVolumePR: false)
        }

        let probe = WorkoutSetLog(setIndex: 1, weightKg: weightKg, reps: reps)
        return SetPRBadges(
            isWeightPR: weightKg > priorMaxWeight + 0.05,
            is1RMPR: probe.estimated1RMKg > priorBest1RM + 0.1,
            isVolumePR: probe.volumeKg > priorBestVol + 0.5
        )
    }

    public static func sessionPRHighlights(
        session: WorkoutSession,
        priorHistory: [WorkoutSession]
    ) -> [SessionPRHighlight] {
        let filteredPrior = priorHistory.filter { $0.id != session.id }
        var highlights: [SessionPRHighlight] = []

        for ex in session.exercises {
            let working = ex.sets.filter { $0.isCompleted && $0.setType != .warmup && $0.reps > 0 }
            guard !working.isEmpty else { continue }
            guard let bestSet = working.max(by: { $0.estimated1RMKg < $1.estimated1RMKg }) else { continue }

            let badges = checkSetPR(
                exerciseID: ex.exerciseID,
                weightKg: bestSet.weightKg,
                reps: bestSet.reps,
                priorHistory: filteredPrior
            )
            if badges.is1RMPR {
                highlights.append(SessionPRHighlight(
                    exerciseID: ex.exerciseID,
                    exerciseName: ex.exerciseName,
                    metricLabel: "Est. 1RM PR",
                    valueKg: bestSet.estimated1RMKg
                ))
            } else if badges.isWeightPR {
                highlights.append(SessionPRHighlight(
                    exerciseID: ex.exerciseID,
                    exerciseName: ex.exerciseName,
                    metricLabel: "Max Weight PR",
                    valueKg: bestSet.weightKg
                ))
            }
        }
        return highlights
    }

 /// Normalizes any date to midnight of its Monday-anchored calendar week so current/longest
 /// streaks and Monday–Sunday UI strips always agree across locales and timezones.
    public static func mondayWeekStart(for date: Date, calendar: Calendar = .current) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart) // Sun=1..Sat=7
        let offsetToMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -offsetToMonday, to: dayStart) ?? dayStart
    }

 /// Consecutive Monday-anchored calendar weeks (including current or immediately preceding week)
 /// with at least 1 workout.
    public static func weeklyStreak(
        sessions: [WorkoutSession],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        guard !sessions.isEmpty else { return 0 }
        let activeWeeks: Set<Date> = Set(sessions.map { mondayWeekStart(for: $0.startedAt, calendar: calendar) })

        var streak = 0
        var cursor = mondayWeekStart(for: now, calendar: calendar)
        if !activeWeeks.contains(cursor) {
 // Allow streak to continue if user hasn't trained yet this week but trained last week
            guard let prev = calendar.date(byAdding: .day, value: -7, to: cursor) else { return 0 }
            cursor = prev
        }

        while activeWeeks.contains(cursor) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -7, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }
}
