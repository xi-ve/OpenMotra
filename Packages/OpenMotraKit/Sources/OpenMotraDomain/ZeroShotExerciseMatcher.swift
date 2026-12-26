import Foundation
import OpenKineticCore

/// Optimization-free Zero-Shot Hierarchical Semantic Exercise Matcher.
/// Maps observed wrist IMU kinematics (`MotionSignature` + `EquipmentModality`) into hierarchical
/// biomechanical attributes (`MovementPattern`, `EquipmentType`, `BodyRegion`) to surface relevant
/// catalog lifts across all 420+ exercises when CoreML confidence is low or a lift lies outside the
/// 38 supervised CoreML classes.
public enum ZeroShotExerciseMatcher {

 /// Infers normalized biomechanical affinity scores in `[0, 1]` for all 12 `MovementPattern`s
 /// directly from a 24-D `MotionSignature`.
    public static func inferPatternAffinities(from signature: MotionSignature) -> [MovementPattern: Double] {
        let v = signature.values
        guard v.count >= 24 else {
            return Dictionary(uniqueKeysWithValues: MovementPattern.allCases.map { ($0, 0.5) })
        }

        let gravX = v[0]
        let gravY = v[1]
        let gravZ = v[2]
        let verticalRatio = clamp01(v[12])
        let gyroAccelRatio = clamp01(v[13])
        let accelRMS = clamp01(v[17])
        let gyroRMS = clamp01(v[18])
        let linearity = clamp01(v[20])
        let velocitySym = clamp01(v[23])

 // Forearm posture cues from gravity direction
        let uprightForearm = clamp01(abs(gravY) + 0.35 * abs(gravX))
        let horizontalForearm = clamp01(abs(gravZ) + 0.5 * abs(gravX))
        let highArcGyro = clamp01(0.55 * gyroAccelRatio + 0.45 * gyroRMS)
        let lowGyroLinear = clamp01(1.0 - highArcGyro)

        var scores: [MovementPattern: Double] = [:]
 // Vertical compound presses & pulls: strong vertical acceleration, moderate gyro, high linearity
        scores[.verticalPush] = clamp01(0.50 * verticalRatio + 0.25 * uprightForearm + 0.25 * lowGyroLinear)
        scores[.verticalPull] = clamp01(0.45 * verticalRatio + 0.25 * linearity + 0.15 * velocitySym + 0.15 * uprightForearm)
 // Horizontal presses & pulls: lower vertical ratio, linear horizontal path
        scores[.horizontalPush] = clamp01(0.50 * (1.0 - verticalRatio) + 0.30 * linearity + 0.20 * horizontalForearm)
        scores[.horizontalPull] = clamp01(0.45 * (1.0 - verticalRatio) + 0.25 * velocitySym + 0.30 * linearity)
 // Lower-body compounds: vertical translation with minimal wrist arc rotation
        scores[.squat] = clamp01(0.55 * verticalRatio + 0.35 * lowGyroLinear + 0.10 * (1.0 - gyroRMS))
        scores[.hinge] = clamp01(0.45 * verticalRatio + 0.30 * lowGyroLinear + 0.25 * clamp01(abs(gravY)))
        scores[.lunge] = clamp01(0.50 * verticalRatio + 0.30 * lowGyroLinear + 0.20 * (1.0 - linearity))
 // High-gyro single-joint arcs: curls, extensions, lateral raises
        scores[.isolationCurl] = clamp01(0.55 * highArcGyro + 0.25 * uprightForearm + 0.20 * verticalRatio)
        scores[.isolationExtension] = clamp01(0.50 * highArcGyro + 0.30 * velocitySym + 0.20 * linearity)
        scores[.lateralRaise] = clamp01(0.50 * highArcGyro + 0.30 * horizontalForearm + 0.20 * (1.0 - linearity))
 // Core & carries: low linear amplitude / isometric or subtle rhythm
        scores[.core] = clamp01(0.55 * (1.0 - accelRMS) + 0.25 * (1.0 - verticalRatio) + 0.20 * velocitySym)
        scores[.carry] = clamp01(0.60 * (1.0 - accelRMS) + 0.40 * lowGyroLinear)

        return scores
    }

 /// Returns compatibility score in `[0.15, 1.0]` between an observed physical `EquipmentModality`
 /// and a catalog `ExerciseDefinition.equipment`.
    public static func equipmentCompatibility(modality: EquipmentModality, equipment: EquipmentType) -> Double {
        switch modality {
        case .guidedMachine:
            switch equipment {
            case .machine, .smithMachine: return 1.0
            case .cable: return 0.55
            case .barbell, .trapBar: return 0.35
            default: return 0.20
            }
        case .cableMachine:
            switch equipment {
            case .cable: return 1.0
            case .machine, .resistanceBand: return 0.65
            case .dumbbell, .ezBar: return 0.35
            default: return 0.20
            }
        case .freeWeight:
            switch equipment {
            case .barbell, .dumbbell, .kettlebell, .ezBar, .trapBar: return 1.0
            case .smithMachine, .cable: return 0.45
            case .bodyweight, .pullUpBar, .dipBars: return 0.40
            default: return 0.25
            }
        case .bodyweight:
            switch equipment {
            case .bodyweight, .pullUpBar, .dipBars, .resistanceBand: return 1.0
            case .dumbbell, .kettlebell: return 0.45
            default: return 0.20
            }
        }
    }

 /// Scores all exercises in `catalog` purely from hierarchical biomechanical attributes and active gym equipment.
    public static func match(
        signature: MotionSignature,
        modality: EquipmentModality,
        gym: GymProfile? = nil,
        catalog: ExerciseCatalog = .shared,
        excludeIDs: Set<String> = [],
        topK: Int = 5
    ) -> [ExercisePrediction] {
        guard topK > 0 else { return [] }
        let patternScores = inferPatternAffinities(from: signature)
        let allExercises = catalog.allExercises
        guard !allExercises.isEmpty else { return [] }

        var scored: [(id: String, score: Double)] = []
        scored.reserveCapacity(allExercises.count)

        for ex in allExercises {
            if excludeIDs.contains(ex.id) { continue }
            let patternAff = patternScores[ex.movementPattern] ?? 0.4
            let equipAff = equipmentCompatibility(modality: modality, equipment: ex.equipment)
            let gymFactor: Double
            if let gym {
                gymFactor = gym.availableEquipment.contains(ex.equipment) ? 1.0 : 0.45
            } else {
                gymFactor = 1.0
            }
 // Mild preference for compound / standard catalog lifts when biomechanical scores tie
            let popularityTieBreak = ex.supportsAutoDetect ? 0.03 : 0.0
            let raw = (0.58 * patternAff + 0.42 * equipAff) * gymFactor + popularityTieBreak
 // Keep zero-shot confidence calibrated strictly below high-confidence CoreML / personal matches
            let calibrated = max(0.05, min(0.58, raw * 0.56))
            scored.append((ex.id, calibrated))
        }

        scored.sort {
            if abs($0.score - $1.score) > 1e-6 {
                return $0.score > $1.score
            }
            return $0.id < $1.id
        }

        return scored.prefix(topK).map {
            ExercisePrediction(exerciseID: $0.id, confidence: $0.score, source: .zeroShotSemantic)
        }
    }

 /// Augments existing classifier predictions with zero-shot catalog matches when CoreML is uncertain
 /// (`topConfidence < lowConfidenceThreshold`) or fewer than `maxTotal` distinct candidates exist.
 /// NEVER overrides `.userLocked`, strong `.personalProfile`, or confident `.coreML` predictions.
    public static func augmentPredictions(
        _ existing: [ExercisePrediction],
        signature: MotionSignature,
        modality: EquipmentModality,
        gym: GymProfile? = nil,
        catalog: ExerciseCatalog = .shared,
        lowConfidenceThreshold: Double = 0.45,
        maxTotal: Int = 5
    ) -> [ExercisePrediction] {
        if existing.first?.source == .userLocked { return existing }
        let topConf = existing.first?.confidence ?? 0
        let isStrongPersonal = existing.first?.source == .personalProfile && topConf >= 0.70

        let existingIDs = Set(existing.map(\.exerciseID))
        let zeroShot = match(
            signature: signature,
            modality: modality,
            gym: gym,
            catalog: catalog,
            excludeIDs: existingIDs,
            topK: maxTotal
        )
        guard !zeroShot.isEmpty else { return existing }

 // When top prediction is confident or personally calibrated, preserve exact ranking and only append extras
        if isStrongPersonal || topConf >= lowConfidenceThreshold {
            let needed = max(0, maxTotal - existing.count)
            guard needed > 0 else { return existing }
            let cappedExtras = zeroShot.prefix(needed).map { pred in
                ExercisePrediction(
                    exerciseID: pred.exerciseID,
                    confidence: min(pred.confidence, max(0.05, topConf * 0.70)),
                    source: .zeroShotSemantic
                )
            }
            return existing + cappedExtras
        }

 // Low-confidence regime (e.g., unseen machine/cable lift outside the 38 CoreML classes):
 // merge existing predictions with zero-shot biomechanical candidates and rank cleanly.
        let merged = (existing + zeroShot)
            .sorted { $0.confidence > $1.confidence }
        var seen = Set<String>()
        var deduped: [ExercisePrediction] = []
        for p in merged where seen.insert(p.exerciseID).inserted {
            deduped.append(p)
            if deduped.count >= maxTotal { break }
        }
        return deduped
    }

    private static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0.0, min(1.0, value))
    }
}
