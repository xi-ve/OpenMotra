import Foundation
import OpenKineticCore

/// Single fresh load-velocity observation aggregated from a completed set.
public struct LoadVelocityPoint: Sendable, Equatable {
    public let date: Date
    public let loadKg: Double
    public let meanVelocityMPS: Double
    public let velocityLossPercent: Double

    public init(date: Date, loadKg: Double, meanVelocityMPS: Double, velocityLossPercent: Double = 0) {
        self.date = date
        self.loadKg = loadKg
        self.meanVelocityMPS = meanVelocityMPS
        self.velocityLossPercent = velocityLossPercent
    }
}

/// Fitted linear Load-Velocity Profile (`v = intercept + slope * loadKg`, `slope < 0`)
/// enabling auto-estimated 1RM at the exercise's Minimum Velocity Threshold (MVT) and
/// daily bar-speed readiness comparison without maxing out.
public struct LoadVelocityProfile: Sendable, Equatable {
    public let exerciseID: String
    public let estimated1RMKg: Double
    public let minimumVelocityThresholdMPS: Double
 /// Linear slope in (m/s) per kg (always negative: heavier loads move slower).
    public let slopeMPSPerKg: Double
 /// Zero-load velocity intercept in m/s.
    public let interceptMPS: Double
 /// Coefficient of determination `R^2` in `[0, 1]`.
    public let rSquared: Double
    public let sampleCount: Int
 /// Daily readiness score (`70...120`, 100 = right on historical speed trend) from the latest session.
    public let dailyReadinessPercent: Int?
 /// Signed percentage speed difference of the latest session vs historical expectation at the same load.
    public let recentVelocityDeltaPercent: Double?

    public init(
        exerciseID: String,
        estimated1RMKg: Double,
        minimumVelocityThresholdMPS: Double,
        slopeMPSPerKg: Double,
        interceptMPS: Double,
        rSquared: Double,
        sampleCount: Int,
        dailyReadinessPercent: Int? = nil,
        recentVelocityDeltaPercent: Double? = nil
    ) {
        self.exerciseID = exerciseID
        self.estimated1RMKg = estimated1RMKg
        self.minimumVelocityThresholdMPS = minimumVelocityThresholdMPS
        self.slopeMPSPerKg = slopeMPSPerKg
        self.interceptMPS = interceptMPS
        self.rSquared = rSquared
        self.sampleCount = sampleCount
        self.dailyReadinessPercent = dailyReadinessPercent
        self.recentVelocityDeltaPercent = recentVelocityDeltaPercent
    }

    public func predictedVelocityMPS(atLoadKg loadKg: Double) -> Double {
        max(0.05, interceptMPS + slopeMPSPerKg * max(0, loadKg))
    }

    public func targetLoadKg(forVelocityMPS velocityMPS: Double) -> Double {
        guard slopeMPSPerKg < -1e-6 else { return 0 }
        return max(0, (velocityMPS - interceptMPS) / slopeMPSPerKg)
    }
}

/// Fits individualized Load-Velocity Profiles (LVP) and daily auto-1RM estimates from VBT history.
public enum LoadVelocityProfileEngine {
 /// Sports-science Minimum Velocity Threshold (MVT, m/s) at 1RM by movement pattern.
    public static func minimumVelocityThresholdMPS(for pattern: MovementPattern) -> Double {
        switch pattern {
        case .horizontalPush:
            return 0.17
        case .verticalPush:
            return 0.22
        case .squat, .lunge:
            return 0.30
        case .hinge:
            return 0.28
        case .horizontalPull, .verticalPull:
            return 0.35
        case .isolationCurl, .isolationExtension, .lateralRaise, .core, .carry:
            return 0.25
        }
    }

 /// Builds a Load-Velocity Profile for `exercise` from historical sessions containing VBT metrics.
 /// Returns `nil` when fewer than 3 valid sets exist, loads span `< 5 kg`, slope is non-negative,
 /// or goodness-of-fit `R^2 < 0.35`.
    public static func build(
        for exercise: ExerciseDefinition,
        sessions: [WorkoutSession],
        lookbackDays: Int = 90,
        referenceDate: Date = Date()
    ) -> LoadVelocityProfile? {
        let cutoff = referenceDate.addingTimeInterval(-Double(max(7, lookbackDays)) * 86_400)
        var points: [LoadVelocityPoint] = []

        for session in sessions where session.startedAt >= cutoff {
            let matchingLogs = session.exercises.filter { $0.exerciseID == exercise.id }
            guard !matchingLogs.isEmpty else { continue }

 // Pick the freshest (highest mean concentric velocity) set per distinct load bucket within a session
 // so fatigue-heavy drop/failure sets don't distort the athlete's fresh load-velocity curve.
            var bestByLoadBucket: [Int: LoadVelocityPoint] = [:]
            for log in matchingLogs {
                for set in log.sets where set.isCompleted && set.reps >= 1 && set.weightKg.isFinite && set.weightKg > 0 {
                    guard let vbt = set.velocityMetrics else { continue }
                    let mcv = vbt.meanConcentricVelocityMPS
                    guard mcv.isFinite, mcv >= 0.08, mcv <= 2.2 else { continue }
                    let bucket = Int((set.weightKg * 2.0).rounded())
                    let candidate = LoadVelocityPoint(
                        date: set.completedAt,
                        loadKg: set.weightKg,
                        meanVelocityMPS: mcv,
                        velocityLossPercent: vbt.velocityLossPercent
                    )
                    if let existing = bestByLoadBucket[bucket] {
                        if candidate.meanVelocityMPS > existing.meanVelocityMPS {
                            bestByLoadBucket[bucket] = candidate
                        }
                    } else {
                        bestByLoadBucket[bucket] = candidate
                    }
                }
            }
            points.append(contentsOf: bestByLoadBucket.values)
        }

        let mvt = minimumVelocityThresholdMPS(for: exercise.movementPattern)
        return fit(exerciseID: exercise.id, points: points, minimumVelocityThresholdMPS: mvt, referenceDate: referenceDate)
    }

 /// Pure OLS fitting entry point usable directly by unit tests and custom pipelines.
    public static func fit(
        exerciseID: String,
        points: [LoadVelocityPoint],
        minimumVelocityThresholdMPS mvt: Double,
        referenceDate: Date = Date()
    ) -> LoadVelocityProfile? {
        let valid = points.filter {
            $0.loadKg.isFinite && $0.loadKg > 0
                && $0.meanVelocityMPS.isFinite && $0.meanVelocityMPS >= 0.08 && $0.meanVelocityMPS <= 2.2
        }
        guard valid.count >= 3 else { return nil }

        let loads = valid.map(\.loadKg)
        guard let minLoad = loads.min(), let maxLoad = loads.max(), (maxLoad - minLoad) >= 5.0 else {
            return nil
        }

        guard let reg = fitWeightedOLS(valid) else { return nil }
        guard reg.slope <= -0.0005, reg.rSquared >= 0.35 else { return nil }

        let raw1RM = (mvt - reg.intercept) / reg.slope
        guard raw1RM.isFinite, raw1RM > 0 else { return nil }
 // Guard against noisy extrapolation far outside observed training loads
        let clamped1RM = min(maxLoad * 2.2, max(maxLoad * 0.95, raw1RM))

 // Daily bar-speed readiness: compare latest recent session (within 7 days) against historical baseline
        let recentCutoff = referenceDate.addingTimeInterval(-7 * 86_400)
        var dailyReadiness: Int?
        var recentDeltaPct: Double?

        if let latestDate = valid.map(\.date).max(), latestDate >= recentCutoff {
            let latestDayStart = Calendar.current.startOfDay(for: latestDate)
            let latestPoints = valid.filter { Calendar.current.startOfDay(for: $0.date) == latestDayStart }
            let priorPoints = valid.filter { Calendar.current.startOfDay(for: $0.date) < latestDayStart }

 // Prefer comparing against prior-day regression when prior history spans >= 2 loads;
 // otherwise evaluate latest points against the full curve.
            let refReg: (slope: Double, intercept: Double)
            if priorPoints.count >= 3,
               let pMin = priorPoints.map(\.loadKg).min(),
               let pMax = priorPoints.map(\.loadKg).max(),
               (pMax - pMin) >= 5.0,
               let priorFit = fitWeightedOLS(priorPoints),
               priorFit.slope <= -0.0005,
               priorFit.rSquared >= 0.35 {
                refReg = (priorFit.slope, priorFit.intercept)
            } else {
                refReg = (reg.slope, reg.intercept)
            }

            var deltas: [Double] = []
            for p in latestPoints {
                let expected = max(0.08, refReg.intercept + refReg.slope * p.loadKg)
                let pct = ((p.meanVelocityMPS - expected) / expected) * 100.0
                if pct.isFinite {
                    deltas.append(max(-35.0, min(35.0, pct)))
                }
            }
            if !deltas.isEmpty {
                let meanDelta = deltas.reduce(0, +) / Double(deltas.count)
                recentDeltaPct = (meanDelta * 10).rounded() / 10
                dailyReadiness = max(70, min(120, Int((100.0 + meanDelta).rounded())))
            }
        }

        return LoadVelocityProfile(
            exerciseID: exerciseID,
            estimated1RMKg: (clamped1RM * 2).rounded() / 2,
            minimumVelocityThresholdMPS: mvt,
            slopeMPSPerKg: reg.slope,
            interceptMPS: reg.intercept,
            rSquared: (reg.rSquared * 1000).rounded() / 1000,
            sampleCount: valid.count,
            dailyReadinessPercent: dailyReadiness,
            recentVelocityDeltaPercent: recentDeltaPct
        )
    }

    private static func fitWeightedOLS(
        _ points: [LoadVelocityPoint]
    ) -> (slope: Double, intercept: Double, rSquared: Double)? {
 // Weight fresher (low velocity-loss) sets slightly higher than fatigued high-VL sets
        var sumW = 0.0
        var sumWX = 0.0
        var sumWY = 0.0
        var weights = [Double]()
        weights.reserveCapacity(points.count)

        for p in points {
            let vlPenalty = max(0.45, 1.0 - max(0, p.velocityLossPercent) / 100.0)
            weights.append(vlPenalty)
            sumW += vlPenalty
            sumWX += vlPenalty * p.loadKg
            sumWY += vlPenalty * p.meanVelocityMPS
        }
        guard sumW > 1e-6 else { return nil }
        let meanX = sumWX / sumW
        let meanY = sumWY / sumW

        var sXX = 0.0
        var sXY = 0.0
        var sYY = 0.0
        for i in 0..<points.count {
            let w = weights[i]
            let dx = points[i].loadKg - meanX
            let dy = points[i].meanVelocityMPS - meanY
            sXX += w * dx * dx
            sXY += w * dx * dy
            sYY += w * dy * dy
        }
        guard sXX > 1e-6, sYY > 1e-8 else { return nil }

        let slope = sXY / sXX
        let intercept = meanY - slope * meanX

        var ssRes = 0.0
        for i in 0..<points.count {
            let pred = intercept + slope * points[i].loadKg
            let err = points[i].meanVelocityMPS - pred
            ssRes += weights[i] * err * err
        }
        let rSq = max(0.0, min(1.0, 1.0 - ssRes / sYY))
        guard slope.isFinite && intercept.isFinite && rSq.isFinite else { return nil }
        return (slope, intercept, rSq)
    }
}
