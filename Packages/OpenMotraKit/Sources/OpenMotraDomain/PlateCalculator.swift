import Foundation

/// Calculates exact barbell plates per side for a target weight, supporting standard kg and lbs gyms.
public struct PlateLoadingPlan: Sendable, Equatable {
    public let targetWeightKg: Double
    public let achievedWeightKg: Double
    public let barWeightKg: Double
 /// Plates to load on ONE side of the barbell, largest first.
    public let platesPerSide: [Double]
    public let unit: WeightUnit

    public var remainderPerSide: Double {
        let targetDisplay = unit.fromKilograms(targetWeightKg)
        let achievedDisplay = unit.fromKilograms(achievedWeightKg)
        return abs(targetDisplay - achievedDisplay) / 2.0
    }

    public init(
        targetWeightKg: Double,
        achievedWeightKg: Double,
        barWeightKg: Double,
        platesPerSide: [Double],
        unit: WeightUnit
    ) {
        self.targetWeightKg = targetWeightKg
        self.achievedWeightKg = achievedWeightKg
        self.barWeightKg = barWeightKg
        self.platesPerSide = platesPerSide
        self.unit = unit
    }
}

public enum PlateCalculator {
    public static let standardKgPlates: [Double] = [25, 20, 15, 10, 5, 2.5, 1.25]
    public static let standardLbsPlates: [Double] = [45, 35, 25, 10, 5, 2.5]

    public static func calculate(
        targetWeightKg: Double,
        barWeightKg: Double = 20.0,
        unit: WeightUnit = .kg,
        availablePlates: [Double]? = nil
    ) -> PlateLoadingPlan {
        let defaultPlates = unit == .kg ? standardKgPlates : standardLbsPlates
        let plates = (availablePlates?.filter { $0 > 0 }.sorted(by: >)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultPlates
        let targetDisplay = unit.fromKilograms(targetWeightKg)
        let barDisplay: Double
        if unit == .kg {
            barDisplay = barWeightKg
        } else if barWeightKg <= 0 {
            barDisplay = 0.0
        } else if abs(barWeightKg - 20.0) < 0.05 {
            barDisplay = 45.0
        } else {
            barDisplay = (unit.fromKilograms(barWeightKg) * 2.0).rounded() / 2.0
        }

        guard targetDisplay > barDisplay else {
            return PlateLoadingPlan(
                targetWeightKg: targetWeightKg,
                achievedWeightKg: unit.toKilograms(barDisplay),
                barWeightKg: barWeightKg,
                platesPerSide: [],
                unit: unit
            )
        }

        var remainingPerSide = (targetDisplay - barDisplay) / 2.0
        var chosen: [Double] = []

        for plate in plates {
            while remainingPerSide + 0.01 >= plate {
                chosen.append(plate)
                remainingPerSide -= plate
            }
        }

        let loadedDisplay = barDisplay + 2.0 * chosen.reduce(0, +)
        return PlateLoadingPlan(
            targetWeightKg: targetWeightKg,
            achievedWeightKg: unit.toKilograms(loadedDisplay),
            barWeightKg: barWeightKg,
            platesPerSide: chosen,
            unit: unit
        )
    }
}
