import Foundation

public enum RecoveryStage: String, Codable, Sendable, Equatable {
    case recovered
    case moderate
    case fatigued

    public var displayName: String {
        switch self {
        case .recovered: return "Recovered"
        case .moderate: return "Moderately Fatigued"
        case .fatigued: return "Heavily Fatigued"
        }
    }
}

/// Optional 1-tap manual user override for muscle soreness/readiness (fixing a common Motra pain point).
public struct MuscleRecoveryOverride: Codable, Sendable, Equatable, Identifiable {
    public var id: MuscleGroup { muscle }
    public let muscle: MuscleGroup
    public let readinessPercent: Double
    public let setAt: Date
    public let expiresAt: Date

    public init(
        muscle: MuscleGroup,
        readinessPercent: Double,
        setAt: Date = Date(),
        durationHours: Double = 24.0
    ) {
        self.muscle = muscle
        self.readinessPercent = min(100, max(0, readinessPercent))
        self.setAt = setAt
        self.expiresAt = setAt.addingTimeInterval(durationHours * 3600.0)
    }
}

public struct MuscleRecoveryStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: MuscleGroup { muscle }
    public let muscle: MuscleGroup
 /// 0 (exhausted) to 100 (fresh / fully recovered).
    public let readinessPercent: Double
    public let stage: RecoveryStage
    public let effectiveRecentSets: Double
    public let lastTrainedAt: Date?
    public let isManuallyOverridden: Bool

    public init(
        muscle: MuscleGroup,
        readinessPercent: Double,
        stage: RecoveryStage,
        effectiveRecentSets: Double,
        lastTrainedAt: Date?,
        isManuallyOverridden: Bool
    ) {
        self.muscle = muscle
        self.readinessPercent = readinessPercent
        self.stage = stage
        self.effectiveRecentSets = effectiveRecentSets
        self.lastTrainedAt = lastTrainedAt
        self.isManuallyOverridden = isManuallyOverridden
    }
}

/// Transparent, auditable exponential-decay muscle recovery calculator.
public enum RecoveryEngine {
    public static func calculate(
        sessions: [WorkoutSession],
        catalog: ExerciseCatalog = .shared,
        overrides: [MuscleGroup: MuscleRecoveryOverride] = [:],
        now: Date = Date()
    ) -> [MuscleGroup: MuscleRecoveryStatus] {
        var fatigueScore: [MuscleGroup: Double] = [:]
        var recentSetCount: [MuscleGroup: Double] = [:]
        var lastTrained: [MuscleGroup: Date] = [:]

        let lookbackSeconds: TimeInterval = 7.0 * 24.0 * 3600.0

        for session in sessions {
            let sessionDate = session.endedAt ?? session.startedAt
            let ageSeconds = now.timeIntervalSince(sessionDate)
            guard ageSeconds >= -300, ageSeconds <= lookbackSeconds else { continue }
            let ageHours = max(0, ageSeconds / 3600.0)

            for exLog in session.exercises {
                guard let def = catalog.exercise(id: exLog.exerciseID) else { continue }
 // Compute effective stimulus units for this exercise
                var stimulus = 0.0
                for set in exLog.sets where set.isCompleted && set.reps > 0 {
                    let typeWeight: Double
                    switch set.setType {
                    case .warmup: typeWeight = 0.15
                    case .working: typeWeight = 1.0
                    case .dropset: typeWeight = 1.2
                    case .failure: typeWeight = 1.35
                    }
                    let repFactor = min(1.3, 0.75 + Double(set.reps) / 25.0)
                    let rpeFactor = set.rpe.map { max(0.7, min(1.3, $0 / 8.0)) } ?? 1.0
                    stimulus += typeWeight * repFactor * rpeFactor
                }
                guard stimulus > 0 else { continue }

                for muscle in def.primaryMuscles {
                    let decay = exp(-ageHours / muscle.recoveryTauHours)
 // Each hard primary set adds ~11 fatigue points before decay
                    fatigueScore[muscle, default: 0] += stimulus * 11.0 * decay
                    recentSetCount[muscle, default: 0] += stimulus
                    if lastTrained[muscle] == nil || sessionDate > lastTrained[muscle]! {
                        lastTrained[muscle] = sessionDate
                    }
                }

                for muscle in def.secondaryMuscles {
                    let decay = exp(-ageHours / muscle.recoveryTauHours)
                    fatigueScore[muscle, default: 0] += stimulus * 4.8 * decay
                    recentSetCount[muscle, default: 0] += stimulus * 0.45
                    if lastTrained[muscle] == nil || sessionDate > lastTrained[muscle]! {
                        lastTrained[muscle] = sessionDate
                    }
                }
            }
        }

        var result: [MuscleGroup: MuscleRecoveryStatus] = [:]
        for muscle in MuscleGroup.allCases {
            if let override = overrides[muscle], override.expiresAt > now {
                let readiness = override.readinessPercent
                result[muscle] = MuscleRecoveryStatus(
                    muscle: muscle,
                    readinessPercent: readiness,
                    stage: stage(for: readiness),
                    effectiveRecentSets: recentSetCount[muscle, default: 0],
                    lastTrainedAt: lastTrained[muscle],
                    isManuallyOverridden: true
                )
            } else {
                let rawFatigue = fatigueScore[muscle, default: 0]
 // Smooth saturation curve so extreme volume approaches 5% readiness without going negative
                let readiness = max(5.0, min(100.0, 100.0 * exp(-rawFatigue / 85.0)))
                result[muscle] = MuscleRecoveryStatus(
                    muscle: muscle,
                    readinessPercent: readiness.rounded(),
                    stage: stage(for: readiness),
                    effectiveRecentSets: recentSetCount[muscle, default: 0],
                    lastTrainedAt: lastTrained[muscle],
                    isManuallyOverridden: false
                )
            }
        }

        return result
    }

    public static func stage(for readinessPercent: Double) -> RecoveryStage {
        if readinessPercent >= 80 {
            return .recovered
        } else if readinessPercent >= 45 {
            return .moderate
        } else {
            return .fatigued
        }
    }

 /// Evaluates systemic CNS/autonomic readiness by combining muscular recovery with
 /// Apple Health HRV SDNN, Resting Heart Rate, Sleep duration, and multi-week hard-set load.
    public static func assessSystemicReadiness(
        sessions: [WorkoutSession],
        recoveryMap: [MuscleGroup: MuscleRecoveryStatus],
        biometrics: HealthBiometricsSnapshot,
        now: Date = Date()
    ) -> SystemicReadinessAssessment {
        let muscleVals = recoveryMap.values.map(\.readinessPercent)
        let muscleAvg = muscleVals.isEmpty ? 100.0 : muscleVals.reduce(0, +) / Double(muscleVals.count)

        var modifier = 0.0
        var hrvDeltaPct: Double?
 // Only score HRV deviations when a personal multi-day baseline exists (never compare against a hardcoded population mean)
        if let hrv = biometrics.hrvSDNNMs, hrv > 5,
           let baseline = biometrics.hrvBaseline7DayMs, baseline > 5 {
            let pct = ((hrv - baseline) / baseline) * 100.0
            hrvDeltaPct = pct
            if pct < -20 {
                modifier -= 14.0
            } else if pct < -10 {
                modifier -= 7.0
            } else if pct > 12 {
                modifier += 4.0
            }
        }

        var rhrDeltaBPM: Double?
        if let rhr = biometrics.restingHeartRateBPM, rhr > 30 {
            let baseline = (biometrics.restingHeartRateBaseline7DayBPM ?? rhr)
            let delta = rhr - baseline
            rhrDeltaBPM = delta
            if delta >= 6.0 {
                modifier -= 12.0
            } else if delta >= 3.0 {
                modifier -= 6.0
            } else if delta <= -2.5 {
                modifier += 3.0
            }
        }

        var sleepScorePct: Double?
        if let sleep = biometrics.lastNightSleepHours, sleep > 0 {
            let score = min(100.0, max(20.0, (sleep / 7.5) * 100.0))
            sleepScorePct = score
            if sleep < 5.5 {
                modifier -= 12.0
            } else if sleep < 6.5 {
                modifier -= 6.0
            } else if sleep >= 8.0 {
                modifier += 3.0
            }
        }

        let sevenDaysAgo = now.addingTimeInterval(-7 * 86_400)
        let fourteenDaysAgo = now.addingTimeInterval(-14 * 86_400)
        var hardSets7d = 0
        var hardSets14d = 0
        var rpeSum = 0.0
        var rpeCount = 0

        for session in sessions {
            let dt = session.endedAt ?? session.startedAt
            guard dt <= now.addingTimeInterval(300) else { continue }
            let isIn7d = dt >= sevenDaysAgo
            let isIn14d = dt >= fourteenDaysAgo
            guard isIn14d else { continue }
            for ex in session.exercises {
                for set in ex.sets where set.isCompleted && set.setType != .warmup && set.reps > 0 {
                    hardSets14d += 1
                    if isIn7d { hardSets7d += 1 }
                    if let rpe = set.rpe, rpe > 0 {
                        rpeSum += rpe
                        rpeCount += 1
                    }
                }
            }
            if let sessionRPE = session.perceivedExertion, sessionRPE > 0, isIn7d {
                rpeSum += Double(sessionRPE)
                rpeCount += 1
            }
        }

        let avgRecentRPE: Double? = rpeCount > 0 ? (rpeSum / Double(rpeCount)) : nil
        let clampedMod = min(10.0, max(-30.0, modifier))
        let combined = min(100.0, max(5.0, (muscleAvg + clampedMod).rounded()))

 // Auto-deload heuristic: triggers when systemic stress + high recent volume converge
        var stressSignals = 0
        var reasons: [String] = []
        if let pct = hrvDeltaPct, pct <= -15.0 {
            stressSignals += 2
            reasons.append("HRV \(Int(pct.rounded()))% vs 7d baseline")
        }
        if let delta = rhrDeltaBPM, delta >= 4.0 {
            stressSignals += 2
            reasons.append("RHR +\(Int(delta.rounded())) bpm")
        }
        if let sleep = biometrics.lastNightSleepHours, sleep < 6.0 {
            stressSignals += 1
            reasons.append(String(format: "%.1fh sleep", sleep))
        }
        if hardSets14d >= 110 || hardSets7d >= 65 {
            stressSignals += 2
            reasons.append("\(hardSets7d) hard sets/7d")
        }
        if let rpe = avgRecentRPE, rpe >= 8.8 && hardSets7d >= 35 {
            stressSignals += 1
            reasons.append(String(format: "avg RPE %.1f", rpe))
        }
        if muscleAvg < 52 {
            stressSignals += 1
        }

        let severity: DeloadSeverity
        let reasonText: String?
        if stressSignals >= 4 || combined < 48 {
            severity = .recommended
            reasonText = reasons.isEmpty
                ? "Sustained fatigue detected: consider a 40% volume deload."
                : "Consider a light/deload session (\(reasons.prefix(2).joined(separator: ", ")))."
        } else if stressSignals >= 2 || combined < 68 {
            severity = .advisory
            reasonText = reasons.isEmpty
                ? "Elevated systemic load: keep 2-3 reps in reserve today."
                : "Watch intensity today (\(reasons.prefix(2).joined(separator: ", ")))."
        } else {
            severity = .none
            reasonText = nil
        }

        return SystemicReadinessAssessment(
            muscleReadinessPercent: Int(muscleAvg.rounded()),
            systemicModifierPercent: Int(clampedMod.rounded()),
            combinedReadinessPercent: Int(combined),
            stage: stage(for: combined),
            hrvDeltaPercent: hrvDeltaPct,
            rhrDeltaBPM: rhrDeltaBPM,
            sleepScorePercent: sleepScorePct,
            hardSetsLast7Days: hardSets7d,
            hardSetsLast14Days: hardSets14d,
            deloadSeverity: severity,
            deloadGuidance: reasonText
        )
    }
}

public enum DeloadSeverity: String, Codable, Sendable, Equatable {
    case none
    case advisory
    case recommended
}

public struct SystemicReadinessAssessment: Codable, Sendable, Equatable {
    public let muscleReadinessPercent: Int
    public let systemicModifierPercent: Int
    public let combinedReadinessPercent: Int
    public let stage: RecoveryStage
    public let hrvDeltaPercent: Double?
    public let rhrDeltaBPM: Double?
    public let sleepScorePercent: Double?
    public let hardSetsLast7Days: Int
    public let hardSetsLast14Days: Int
    public let deloadSeverity: DeloadSeverity
    public let deloadGuidance: String?

    public init(
        muscleReadinessPercent: Int,
        systemicModifierPercent: Int,
        combinedReadinessPercent: Int,
        stage: RecoveryStage,
        hrvDeltaPercent: Double? = nil,
        rhrDeltaBPM: Double? = nil,
        sleepScorePercent: Double? = nil,
        hardSetsLast7Days: Int = 0,
        hardSetsLast14Days: Int = 0,
        deloadSeverity: DeloadSeverity = .none,
        deloadGuidance: String? = nil
    ) {
        self.muscleReadinessPercent = muscleReadinessPercent
        self.systemicModifierPercent = systemicModifierPercent
        self.combinedReadinessPercent = combinedReadinessPercent
        self.stage = stage
        self.hrvDeltaPercent = hrvDeltaPercent
        self.rhrDeltaBPM = rhrDeltaBPM
        self.sleepScorePercent = sleepScorePercent
        self.hardSetsLast7Days = hardSetsLast7Days
        self.hardSetsLast14Days = hardSetsLast14Days
        self.deloadSeverity = deloadSeverity
        self.deloadGuidance = deloadGuidance
    }
}
