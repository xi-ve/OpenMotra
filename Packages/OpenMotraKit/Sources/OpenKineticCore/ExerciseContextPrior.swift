import Foundation

/// Calibrated Bayesian log-prior fusing the user's active gym equipment, personal workout history
/// frequencies, and current session exercise context into `KineticEngine`'s exercise probabilities.
/// Strong IMU evidence always dominates, while ambiguous gym machine/cable overlaps snap cleanly
/// to the equipment and lifts the athlete actually performs.
public struct ExerciseContextPrior: Codable, Sendable, Equatable {
 /// Exercises available in the athlete's currently selected gym profile (empty = unconstrained).
    public var availableExerciseIDs: Set<String>
 /// Normalized historical frequency [0...1] per exerciseID from local workout history.
    public var historyFrequencyByID: [String: Double]
 /// Session-contextual relatedness boost [0...1] for exercises aligned with current workout muscles.
    public var sessionAffinityByID: [String: Double]
 /// Multiplicative weight applied to the bounded log-prior (default 0.35).
    public var priorStrength: Double

    public init(
        availableExerciseIDs: Set<String> = [],
        historyFrequencyByID: [String: Double] = [:],
        sessionAffinityByID: [String: Double] = [:],
        priorStrength: Double = 0.35
    ) {
        self.availableExerciseIDs = availableExerciseIDs
        self.historyFrequencyByID = historyFrequencyByID
        self.sessionAffinityByID = sessionAffinityByID
        self.priorStrength = max(0.0, min(1.0, priorStrength))
    }

    public var isEmpty: Bool {
        availableExerciseIDs.isEmpty && historyFrequencyByID.isEmpty && sessionAffinityByID.isEmpty
    }

 /// Re-ranks predictions using a bounded Bayesian posterior `P(ex | IMU, context) ∝ P(ex | IMU) * P(ex | context)^α`.
 /// Never overrides `.userLocked` predictions and preserves calibrated confidence ordering.
    public func apply(to predictions: [ExercisePrediction]) -> [ExercisePrediction] {
        guard !isEmpty, priorStrength > 1e-4, predictions.count > 1 else { return predictions }
        if predictions.first?.source == .userLocked { return predictions }

        var logPosteriors = [(ExercisePrediction, Double)]()
        logPosteriors.reserveCapacity(predictions.count)

        for pred in predictions {
            let p = max(1e-4, min(0.9999, pred.confidence))
            var logPrior = 0.0

 // 1. Gym equipment availability prior
            if !availableExerciseIDs.isEmpty {
                logPrior += availableExerciseIDs.contains(pred.exerciseID) ? 0.35 : -0.95
            }

 // 2. Personal workout history frequency prior (e.g., user's 178 workouts)
            if let freq = historyFrequencyByID[pred.exerciseID], freq > 0 {
                logPrior += min(1.15, log(1.0 + freq * 6.0))
            }

 // 3. Same-session muscle-group affinity (e.g., push day -> chest/shoulder/tricep)
            if let aff = sessionAffinityByID[pred.exerciseID], aff > 0 {
                logPrior += min(0.75, aff * 0.75)
            }

            let boundedLogPrior = max(-1.2, min(1.6, logPrior))
            let score = log(p) + priorStrength * boundedLogPrior
            logPosteriors.append((pred, score))
        }

 // Numerically stable softmax re-normalization preserving total probability mass of input list
        let origSum = max(1e-6, min(1.0, predictions.reduce(0.0) { $0 + $1.confidence }))
        let maxScore = logPosteriors.map(\.1).max() ?? 0
        let exps = logPosteriors.map { exp($0.1 - maxScore) }
        let expSum = max(1e-9, exps.reduce(0, +))

        var out = [ExercisePrediction]()
        out.reserveCapacity(predictions.count)
        for i in 0..<predictions.count {
            let normConf = min(0.99, (exps[i] / expSum) * origSum)
            out.append(ExercisePrediction(
                exerciseID: predictions[i].exerciseID,
                confidence: normConf,
                source: predictions[i].source
            ))
        }
        return out.sorted { $0.confidence > $1.confidence }
    }
}
