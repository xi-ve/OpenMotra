import Foundation
import simd
import WearableBridge

/// Physical equipment modality inferred strictly from on-device wrist IMU kinematics
/// (trajectory linearity, gyro planarity, weight-stack end-stop sharpness, and tension symmetry).
public enum EquipmentModality: String, Codable, Sendable, CaseIterable, Identifiable {
    case freeWeight
    case guidedMachine
    case cableMachine
    case bodyweight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .freeWeight: return "Free Weight"
        case .guidedMachine: return "Guided Machine"
        case .cableMachine: return "Cable Machine"
        case .bodyweight: return "Bodyweight"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .freeWeight: return "dumbbell.fill"
        case .guidedMachine: return "gearshape.2.fill"
        case .cableMachine: return "arrow.up.and.down.circle.fill"
        case .bodyweight: return "figure.core.training"
        }
    }
}

/// Compact 24-dimensional biomechanical feature vector describing a lifting set or 2-second movement window.
/// Dimensions 20..23 specifically discriminate guided gym machines, cables, and free weights.
public struct MotionSignature: Codable, Sendable, Equatable {
    public let values: [Double]

    public static let dimension = 24

    public init(values: [Double]) {
        self.values = values
    }

    public var trajectoryLinearity: Double { values.count > 20 ? values[20] : 0.8 }
    public var gyroPlanarity: Double { values.count > 21 ? values[21] : 0.8 }
    public var endStopSharpness: Double { values.count > 22 ? values[22] : 0.2 }
    public var velocitySymmetry: Double { values.count > 23 ? values[23] : 0.8 }

 /// Weighted Euclidean similarity in (0, 1] (higher = closer match).
    public func similarity(to other: MotionSignature) -> Double {
        let count = min(values.count, other.values.count)
        guard count > 0 else { return 0 }
        let weights: [Double] = [
            2.4, 2.4, 2.4, // mean gravity (x, y, z)
            1.6, 1.6, 1.6, // dominant accel axis (x, y, z)
            1.1, 1.1, 1.1, // accel RMS (x, y, z)
            1.3, 1.3, 1.3, // gyro RMS (x, y, z)
            1.6,           // vertical accel energy ratio
            2.0,           // gyro / accel ratio (normalized)
            1.2, 1.2, 1.2, // dominant gyro axis (x, y, z)
            0.8,           // total accel RMS
            0.9,           // total gyro RMS
            0.4,           // cadence Hz (normalized)
            2.6,           // trajectory linearity (machine vs free weight)
            2.2,           // gyro planarity (rail constraint)
            2.5,           // end-stop sharpness (weight stack turnaround)
            1.8            // velocity symmetry (constant tension cable)
        ]

        var weightedSqDist = 0.0
        var totalWeight = 0.0
        for i in 0..<count {
            let w = i < weights.count ? weights[i] : 1.0
            let diff = values[i] - other.values[i]
            weightedSqDist += w * diff * diff
            totalWeight += w
        }
        let rmsDist = sqrt(weightedSqDist / max(1.0, totalWeight))
        return exp(-1.8 * rmsDist)
    }

 /// Exponential moving average blend when adapting a user's personal prototype.
    public func blended(with newer: MotionSignature, weight: Double = 0.35) -> MotionSignature {
        guard values.count == newer.values.count else { return newer }
        let clamped = min(max(weight, 0.05), 0.95)
        let merged = zip(values, newer.values).map { old, new in
            old * (1.0 - clamped) + new * clamped
        }
        return MotionSignature(values: merged)
    }
}

/// Deterministic biomechanical modality classifier distinguishing Guided Machines, Cables, and Free Weights.
public enum EquipmentModalityClassifier {
    public static func classify(signature: MotionSignature) -> (modality: EquipmentModality, confidence: Double) {
        let linearity = signature.trajectoryLinearity
        let planarity = signature.gyroPlanarity
        let endStop = signature.endStopSharpness
        let symmetry = signature.velocitySymmetry

 // Free weights have lower trajectory linearity (<0.972) because of 3D stabilization wobble.
 // Guided machines have ultra-high linearity (>0.995) and crisp weight-stack end-stop sharpness (>0.34).
 // Cable machines sit right in between: smooth linear pull (~0.975–0.994), lower end-stop (<0.34), high symmetry.
        let machineScore =
            0.48 * clamp01((linearity - 0.990) / 0.008) +
            0.12 * clamp01((planarity - 0.94) / 0.06) +
            0.40 * clamp01((endStop - 0.27) / 0.12)

        let cableScore =
            0.45 * clamp01(1.0 - abs(linearity - 0.989) / 0.009) +
            0.35 * clamp01(1.0 - abs(endStop - 0.24) / 0.06) +
            0.20 * clamp01((symmetry - 0.96) / 0.04)

        let freeScore =
            0.65 * clamp01((0.978 - linearity) / 0.032) +
            0.20 * clamp01((0.96 - planarity) / 0.10) +
            0.15 * clamp01((0.30 - endStop) / 0.18)

        let scores: [(EquipmentModality, Double)] = [
            (.guidedMachine, machineScore),
            (.cableMachine, cableScore),
            (.freeWeight, freeScore),
        ]
        let sorted = scores.sorted { $0.1 > $1.1 }
        let top = sorted[0]
        let runnerUp = sorted[1]
        let margin = max(0, top.1 - runnerUp.1)
        let confidence = min(0.98, max(0.55, 0.56 + top.1 * 0.28 + margin * 0.28))
        return (top.0, confidence)
    }

    private static func clamp01(_ v: Double) -> Double {
        max(0, min(1, v))
    }
}

public enum ExerciseFeatureExtractor {
 /// Extracts a normalized 24D `MotionSignature` (including machine/cable/free-weight physics) from active IMU frames.
    public static func extract(from frames: [NormalizedIMUFrame], estimatedCadenceHz: Double = 0.5) -> MotionSignature {
        guard !frames.isEmpty else {
            return MotionSignature(values: Array(repeating: 0, count: MotionSignature.dimension))
        }

        let n = Double(frames.count)
        var gravitySum = SIMD3<Double>.zero
        var accelSqSum = SIMD3<Double>.zero
        var gyroSqSum = SIMD3<Double>.zero
        var verticalSqSum = 0.0
        var totalAccelSqSum = 0.0
        var totalGyroSqSum = 0.0

        var accelVectors: [SIMD3<Double>] = []
        var gyroVectors: [SIMD3<Double>] = []
        accelVectors.reserveCapacity(frames.count)
        gyroVectors.reserveCapacity(frames.count)

        for f in frames {
            gravitySum += f.gravity
            accelSqSum += f.userAccel * f.userAccel
            gyroSqSum += f.rotationRate * f.rotationRate
            let vert = f.verticalAccel
            verticalSqSum += vert * vert
            totalAccelSqSum += simd_length_squared(f.userAccel)
            totalGyroSqSum += simd_length_squared(f.rotationRate)
            accelVectors.append(f.userAccel)
            gyroVectors.append(f.rotationRate)
        }

        let meanGravityRaw = gravitySum / n
        let meanGravity = simd_length(meanGravityRaw) > 1e-6 ? simd_normalize(meanGravityRaw) : SIMD3(0, -1, 0)

        let accelRMS = SIMD3(
            sqrt(accelSqSum.x / n),
            sqrt(accelSqSum.y / n),
            sqrt(accelSqSum.z / n)
        )
        let gyroRMS = SIMD3(
            sqrt(gyroSqSum.x / n),
            sqrt(gyroSqSum.y / n),
            sqrt(gyroSqSum.z / n)
        )

        let totalAccelRMS = sqrt(totalAccelSqSum / n)
        let totalGyroRMS = sqrt(totalGyroSqSum / n)
        let verticalRatio = totalAccelSqSum > 1e-6 ? min(1.0, verticalSqSum / totalAccelSqSum) : 0.0
        let gyroToAccelRatio = min(1.0, (totalGyroRMS / max(0.08, totalAccelRMS)) / 6.0)

        let domAccel = PrincipalAxisExtractor.dominantAxis(from: accelVectors)
        let domGyro = PrincipalAxisExtractor.dominantAxis(from: gyroVectors)

 // Machine-detection kinematic features [20..23]
        var projAccelSq = 0.0
        var posProjSq = 0.0
        var negProjSq = 0.0
        var posCount = 0.0
        var negCount = 0.0
        var projGyroSq = 0.0
        var maxAbsAccel = 0.0
        var peakDiff = 0.0

        var prevProj: Double?
        for i in 0..<frames.count {
            let pA = simd_dot(accelVectors[i], domAccel)
            let pG = simd_dot(gyroVectors[i], domGyro)
            projAccelSq += pA * pA
            projGyroSq += pG * pG
            maxAbsAccel = max(maxAbsAccel, abs(pA))
            if pA >= 0 {
                posProjSq += pA * pA
                posCount += 1
            } else {
                negProjSq += pA * pA
                negCount += 1
            }
            if let prev = prevProj {
                peakDiff = max(peakDiff, abs(pA - prev))
            }
            prevProj = pA
        }

 // [20] Trajectory linearity: guided machines stay locked to ~0.97–0.995; free weights wobble ~0.82–0.94.
        let trajectoryLinearity = totalAccelSqSum > 1e-6 ? min(1.0, projAccelSq / totalAccelSqSum) : 0.5
 // [21] Gyro planarity: rails suppress off-axis wrist rotation.
        let gyroPlanarity = totalGyroSqSum > 1e-6 ? min(1.0, projGyroSq / totalGyroSqSum) : 0.5
 // [22] End-stop sharpness: normalized crest/jerk ratio capturing weight-stack & rail turnarounds.
        let projRMS = sqrt(projAccelSq / n)
        let crest = projRMS > 1e-5 ? (maxAbsAccel / projRMS) : 1.0
        let normalizedJerk = projRMS > 1e-5 ? (peakDiff / projRMS) : 0.0
        let endStopSharpness = min(1.0, max(0.0, 0.55 * ((crest - 1.25) / 1.1) + 0.45 * (normalizedJerk / 0.55)))
 // [23] Velocity symmetry: constant-tension cables balance positive & negative phases tightly.
        let posRMS = posCount > 0 ? sqrt(posProjSq / posCount) : 0.0
        let negRMS = negCount > 0 ? sqrt(negProjSq / negCount) : 0.0
        let symDenom = max(1e-5, posRMS + negRMS)
        let velocitySymmetry = max(0.0, min(1.0, 1.0 - abs(posRMS - negRMS) / symDenom))

        let values: [Double] = [
            meanGravity.x, meanGravity.y, meanGravity.z,
            abs(domAccel.x), abs(domAccel.y), abs(domAccel.z),
            min(1.5, accelRMS.x), min(1.5, accelRMS.y), min(1.5, accelRMS.z),
            min(1.5, gyroRMS.x / 3.0), min(1.5, gyroRMS.y / 3.0), min(1.5, gyroRMS.z / 3.0),
            verticalRatio,
            gyroToAccelRatio,
            abs(domGyro.x), abs(domGyro.y), abs(domGyro.z),
            min(1.5, totalAccelRMS),
            min(1.5, totalGyroRMS / 3.0),
            min(1.5, estimatedCadenceHz / 2.0),
            trajectoryLinearity,
            gyroPlanarity,
            endStopSharpness,
            velocitySymmetry
        ]

        return MotionSignature(values: values)
    }
}
