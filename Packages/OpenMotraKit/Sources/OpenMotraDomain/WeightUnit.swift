import Foundation

public enum WeightUnit: String, Codable, Sendable, CaseIterable, Identifiable {
    case kg
    case lbs

    private static let enUSLocale = Locale(identifier: "en_US")

    public var id: String { rawValue }
    public var label: String { rawValue }

    public func fromKilograms(_ kg: Double) -> Double {
        switch self {
        case .kg: return kg
        case .lbs: return kg * 2.2046226218
        }
    }

    public func toKilograms(_ value: Double) -> Double {
        switch self {
        case .kg: return value
        case .lbs: return value / 2.2046226218
        }
    }

 /// Formats a weight or volume in kilograms using `en_US` thousands grouping
 /// and half-step rounding (e.g. `12,328 kg`, `3,159.5 kg`, `20 kg`).
    public func formatted(_ kg: Double) -> String {
        "\(formattedGroupedValue(kg)) \(label)"
    }

 /// Formats a numeric value already in display units using `en_US` thousands grouping
 /// and half-step rounding without a unit suffix. Safe for non-finite values, overflow, and `-0`.
    public static func formattedDisplayNumber(_ displayValue: Double) -> String {
        guard displayValue.isFinite else { return "0" }
        let scaled = displayValue * 2.0
        guard scaled.isFinite else { return "0" }
        let rounded = scaled.rounded() / 2.0
        let normalized = rounded == 0 ? 0.0 : rounded
        let fracDigits = normalized.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1
        return normalized.formatted(
            .number
                .locale(enUSLocale)
                .precision(.fractionLength(fracDigits))
        )
    }

 /// Formats a weight or volume in kilograms as a grouped display number without unit suffix.
    public func formattedGroupedValue(_ kg: Double) -> String {
        guard kg.isFinite else { return "0" }
        return Self.formattedDisplayNumber(fromKilograms(kg))
    }

 /// Formats a weight in kilograms as an ungrouped numeric string suitable for text input fields.
    public func formattedValue(_ kg: Double) -> String {
        guard kg.isFinite else { return "0" }
        let converted = fromKilograms(kg)
        let scaled = converted * 2.0
        guard scaled.isFinite else { return "0" }
        let rounded = scaled.rounded() / 2.0
        let normalized = rounded == 0 ? 0.0 : rounded
        if normalized.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", normalized)
        }
        return String(format: "%.1f", normalized)
    }

 /// Parses user-entered numeric weight text across dot-decimal (`"22.5"`) and
 /// comma-decimal (`"22,5"`) keyboards, as well as grouped dot-decimal input (`"1,250.5"`).
    public static func parseInput(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        guard !trimmed.isEmpty else { return nil }
        let normalized: String
        if trimmed.contains(",") && trimmed.contains(".") {
            normalized = trimmed.replacingOccurrences(of: ",", with: "")
        } else {
            normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(normalized), value.isFinite else { return nil }
        return value
    }

 /// Formats a display-unit volume compactly (`1.1M`, `184k`, `950`) with safe non-finite/negative handling.
    public static func formattedCompactValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        if mag >= 999_500 {
            let millions = mag / 1_000_000.0
            guard millions.isFinite else { return "0" }
            if millions >= 1_000 {
                let grouped = millions.formatted(.number.locale(enUSLocale).precision(.fractionLength(1)))
                return "\(sign)\(grouped)M"
            }
            return "\(sign)\(String(format: "%.1fM", millions))"
        }
        if mag >= 999.5 {
            return "\(sign)\(String(format: "%.0fk", mag / 1000.0))"
        }
        let roundedInt = Int(mag.rounded())
        return roundedInt == 0 ? "0" : "\(sign)\(roundedInt)"
    }

 /// Formats a volume in kilograms compactly with unit suffix (e.g. `1.1M kg`, `184k kg`, `850 lbs`).
    public func formattedCompactVolume(_ kg: Double) -> String {
        guard kg.isFinite else { return "0 \(label)" }
        let converted = fromKilograms(kg)
        guard converted.isFinite else { return "0 \(label)" }
        return "\(Self.formattedCompactValue(converted)) \(label)"
    }

 /// Formats a headline total volume in kilograms (`1.11M kg` at `>= 999,999.5`, else `48,364 kg`).
    public func formattedTotalVolume(_ kg: Double) -> String {
        guard kg.isFinite else { return "0 \(label)" }
        let val = fromKilograms(kg)
        guard val.isFinite else { return "0 \(label)" }
        let sign = val < 0 ? "-" : ""
        let mag = abs(val)
        if mag >= 999_999.5 {
            let millions = mag / 1_000_000.0
            guard millions.isFinite else { return "0 \(label)" }
            if millions >= 1_000 {
                let grouped = millions.formatted(.number.locale(Self.enUSLocale).precision(.fractionLength(2)))
                return "\(sign)\(grouped)M \(label)"
            }
            return "\(sign)\(String(format: "%.2fM", millions)) \(label)"
        }
        let roundedInt = Int(mag.rounded())
        let formattedInt = roundedInt.formatted(.number.locale(Self.enUSLocale))
        return roundedInt == 0 ? "0 \(label)" : "\(sign)\(formattedInt) \(label)"
    }

    public func formattedLoad(_ kg: Double, isPerHandDumbbell: Bool) -> String {
        let base = formatted(kg)
        return (isPerHandDumbbell && kg.isFinite && kg > 0) ? "\(base) ×2" : base
    }

    public func unitSuffix(isPerHandDumbbell: Bool) -> String {
        let base = label.uppercased()
        return isPerHandDumbbell ? "\(base) ×2" : base
    }

    public func displayStep(for equipment: EquipmentType? = nil) -> Double {
        switch self {
        case .kg:
            if equipment == .dumbbell || equipment == .kettlebell { return 2.0 }
            return 2.5
        case .lbs:
            if equipment == .dumbbell || equipment == .kettlebell { return 2.5 }
            return 5.0
        }
    }

    public func bodyWeightStepKg() -> Double {
        switch self {
        case .kg: return 0.5
        case .lbs: return toKilograms(1.0)
        }
    }

    public func stepWeightKg(from currentKg: Double, deltaSteps: Double, equipment: EquipmentType? = nil) -> Double {
        let stepDisplay = displayStep(for: equipment)
        let currentDisplay = fromKilograms(currentKg)
        let snapped = (currentDisplay / stepDisplay).rounded() * stepDisplay
        let nextDisplay = max(0, snapped + deltaSteps * stepDisplay)
        return toKilograms(nextDisplay)
    }
}
