import SwiftUI
import OpenMotraDomain

/// Visual Olympic Barbell Plate Calculator styled in `MotraTheme`.
struct PlateCalculatorSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State var targetWeightKg: Double
    @State var barWeightKg: Double

    var body: some View {
        let unit = appState.preferredUnit
        let plates = unit == .kg ? appState.preferences.availablePlatesKg : appState.preferences.availablePlatesLbs
        let plan = PlateCalculator.calculate(
            targetWeightKg: targetWeightKg,
            barWeightKg: barWeightKg,
            unit: unit,
            availablePlates: plates
        )

        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 4) {
                        Text("TARGET WEIGHT")
                            .font(.caption2.bold())
                            .tracking(1.4)
                            .foregroundStyle(MotraTheme.secondaryInk)
                        Text(unit.formatted(plan.targetWeightKg))
                            .font(.system(size: 44, weight: .black, design: .rounded).monospacedDigit())
                            .foregroundStyle(MotraTheme.accent)
                        if abs(plan.achievedWeightKg - plan.targetWeightKg) > 0.2 {
                            HStack(spacing: 8) {
                                Text("Actual: \(unit.formatted(plan.achievedWeightKg))")
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.amber)
                                Button("Use") {
                                    targetWeightKg = plan.achievedWeightKg
                                }
                                .font(.caption.bold())
                                .foregroundStyle(MotraTheme.accent)
                            }
                        }
                    }
                    .padding(.top, 12)

                    VStack(spacing: 10) {
                        Text("LOAD PER SIDE")
                            .font(.caption2.bold())
                            .tracking(1.4)
                            .foregroundStyle(MotraTheme.secondaryInk)

                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.gray.opacity(0.45))
                                .frame(width: 48, height: 14)

                            RoundedRectangle(cornerRadius: 2)
                                .fill(MotraTheme.primaryInk.opacity(0.8))
                                .frame(width: 8, height: 34)

                            if plan.platesPerSide.isEmpty {
                                Text("Empty Bar")
                                    .font(.caption.bold())
                                    .foregroundStyle(MotraTheme.secondaryInk)
                                    .padding(.leading, 8)
                            } else {
                                ForEach(Array(plan.platesPerSide.enumerated()), id: \.offset) { _, plate in
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(plateColor(plate, unit: unit))
                                        .frame(width: plateWidth(plate, unit: unit), height: plateHeight(plate, unit: unit))
                                        .overlay(
                                            Text(plateLabel(plate))
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.white)
                                                .rotationEffect(.degrees(-90))
                                        )
                                }
                            }

                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.gray.opacity(0.35))
                                .frame(width: 34, height: 12)
                        }
                        .frame(height: 118)
                        .frame(maxWidth: .infinity)
                        .motraCard(radius: 16)

                        if !plan.platesPerSide.isEmpty {
                            Text(plan.platesPerSide.map { "\(plateLabel($0)) \(unit.label)" }.joined(separator: "  +  "))
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.primaryInk)
                        }
                    }

                    VStack(spacing: 12) {
                        Stepper(
                            "Target: \(unit.formatted(targetWeightKg))",
                            value: $targetWeightKg,
                            in: 0...320,
                            step: unit.toKilograms(unit.displayStep(for: .barbell))
                        )
                        Stepper(
                            "Bar: \(unit.formatted(barWeightKg))",
                            value: $barWeightKg,
                            in: 0...30,
                            step: unit == .kg ? 2.5 : unit.toKilograms(5.0)
                        )
                    }
                    .padding()
                    .motraCard(radius: 16)
                }
                .padding(.horizontal)
                .padding(.bottom, 20)
            }
            .background(MotraTheme.canvas.ignoresSafeArea())
            .navigationTitle("Plate Calculator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }

    private func plateLabel(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(value))" : String(format: "%.2g", value)
    }

    private func plateColor(_ plate: Double, unit: WeightUnit) -> Color {
        if unit == .kg {
            switch plate {
            case 25: return MotraTheme.red
            case 20: return Color(red: 0.20, green: 0.45, blue: 0.90)
            case 15: return MotraTheme.amber
            case 10: return MotraTheme.green
            case 5: return Color(white: 0.24)
            default: return MotraTheme.bronze
            }
        } else {
            switch plate {
            case 45: return Color(red: 0.20, green: 0.45, blue: 0.90)
            case 35: return MotraTheme.amber
            case 25: return MotraTheme.green
            case 10: return Color(white: 0.24)
            default: return MotraTheme.bronze
            }
        }
    }

    private func plateHeight(_ plate: Double, unit: WeightUnit) -> CGFloat {
        let ratio = unit == .kg ? (plate / 25.0) : (plate / 45.0)
        return max(42, min(100, 40 + 60 * ratio))
    }

    private func plateWidth(_ plate: Double, unit: WeightUnit) -> CGFloat {
        let ratio = unit == .kg ? (plate / 25.0) : (plate / 45.0)
        return max(18, min(30, 18 + 12 * ratio))
    }
}
