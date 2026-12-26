import SwiftUI
import Charts
import OpenMotraDomain

/// OpenMotra Exercise Trends sheet:
/// Capsule `M | 6M | Y | All` picker, cleanly binned warm-bronze bar chart (zero dense bar wall,
/// zero truncated X-axis ellipses!), Berry Smart Weight pill, Best Est. 1RM, and Load-Velocity Profile.
struct ExerciseTrendsSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let exercise: ExerciseDefinition

    private enum TrendRange: String, CaseIterable, Identifiable {
        case month = "M"
        case sixMonths = "6M"
        case year = "Y"
        case all = "All"
        var id: String { rawValue }
    }

    private enum TrendMetric: String, CaseIterable, Identifiable {
        case maxWeight = "Max Weight"
        case est1RM = "Est. 1RM"
        case volume = "Volume"
        var id: String { rawValue }
    }

    private struct BinnedBar: Identifiable {
        let id: String
        let label: String
        let date: Date
        let value: Double
    }

    @State private var selectedRange: TrendRange = .sixMonths
    @State private var selectedMetric: TrendMetric = .maxWeight

    var body: some View {
        let unit = appState.preferredUnit
        let smart = AdaptiveWorkoutPlanner.suggestSmartWeight(
            for: exercise,
            history: appState.sessions,
            gym: appState.activeGym,
            progressionStyle: appState.preferences.progressionStyle,
            enabled: appState.preferences.smartWeightsEnabled
        )
        let lvp = LoadVelocityProfileEngine.build(for: exercise, sessions: appState.sessions)
        let rawPoints = rawSessionPoints(unit: unit)
        let binnedBars = binPoints(rawPoints)
        let isDBPerHand = exercise.isPerHandDumbbell(mode: appState.preferences.dumbbellDisplayMode)
        let headlineVal = binnedBars.map(\.value).max() ?? (rawPoints.map(\.value).max() ?? 0)
        let headlineUnitLabel = (selectedMetric != .volume && isDBPerHand) ? "\(unit.label) ×2" : unit.label
        let rangeSubtitle: String? = {
            guard let first = rawPoints.first?.date, let last = rawPoints.last?.date else { return nil }
            let cal = Calendar.current
            let sameYear = cal.component(.year, from: first) == cal.component(.year, from: last)
            let fmt: Date.FormatStyle = sameYear
                ? Date.FormatStyle().month(.abbreviated).day()
                : Date.FormatStyle().month(.abbreviated).year()
            return "\(first.formatted(fmt)) – \(last.formatted(fmt))"
        }()

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    MotraCapsuleSegmentedControl(
                        options: TrendRange.allCases,
                        selection: $selectedRange,
                        label: \.rawValue
                    )

 // Main Warm Bronze Chart Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Menu {
                                ForEach(TrendMetric.allCases) { metric in
                                    Button {
                                        selectedMetric = metric
                                    } label: {
                                        Label(metric.rawValue, systemImage: selectedMetric == metric ? "checkmark" : "chart.bar")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(selectedMetric.rawValue)
                                        .font(.subheadline.weight(.medium))
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            Spacer()
                            if let rangeSubtitle {
                                Text(rangeSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(headlineVal > 0 ? WeightUnit.formattedDisplayNumber(headlineVal) : "-")
                                .font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            if headlineVal > 0 {
                                Text(headlineUnitLabel)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.bronze)
                            }
                        }

                        if !binnedBars.isEmpty {
                            let visibleIDs = visibleAxisIDs(binnedBars)
                            Chart(binnedBars) { bar in
                                BarMark(
                                    x: .value("Period", bar.id),
                                    y: .value(selectedMetric.rawValue, bar.value),
                                    width: .ratio(0.62)
                                )
                                .foregroundStyle(MotraTheme.bronze)
                                .cornerRadius(6)
                            }
                            .chartXScale(range: .plotDimension(padding: 18))
                            .chartXAxis {
                                AxisMarks(values: visibleIDs) { val in
                                    AxisValueLabel(centered: true) {
                                        if let id = val.as(String.self),
                                           let match = binnedBars.first(where: { $0.id == id }) {
                                            Text(match.label)
                                                .font(.caption2)
                                                .foregroundStyle(MotraTheme.secondaryLabel)
                                                .fixedSize()
                                        }
                                    }
                                }
                            }
                            .chartYAxis {
                                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                        .foregroundStyle(MotraTheme.quaternaryLabel)
                                    AxisValueLabel {
                                        if let num = value.as(Double.self) {
                                            Text(MotraTheme.compactVolumeValue(num))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(MotraTheme.secondaryLabel)
                                        }
                                    }
                                }
                            }
                            .frame(height: 196)
                        } else {
                            Text("No data in this range")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 52)
                        }
                    }
                    .padding(18)
                    .motraCard(radius: 22)

 // Smart Weight, Est. 1RM & Load-Velocity Profile Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Suggested Weight")
                                .font(.headline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                                Text(smart.recommendedWeightKg > 0 ? unit.formatted(smart.recommendedWeightKg) : "BW")
                                    .font(.caption.bold().monospacedDigit())
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(MotraTheme.berry, in: Capsule())
                        }

                        if let pr = smart.previousBest1RMKg, pr > 0 {
                            Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5)
                            LabeledContent("Best Est. 1RM", value: unit.formattedLoad(pr, isPerHandDumbbell: isDBPerHand))
                                .font(.subheadline.weight(.semibold))
                        }

                        if let lvp {
                            Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5)
                            LabeledContent("Velocity 1RM", value: unit.formattedLoad(lvp.estimated1RMKg, isPerHandDumbbell: isDBPerHand))
                                .font(.subheadline.weight(.semibold))
                            if let delta = lvp.recentVelocityDeltaPercent {
                                LabeledContent("Bar Speed Today", value: String(format: "%+.0f%%", delta))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(delta >= 0 ? MotraTheme.green : MotraTheme.bronze)
                            }
                        }
                    }
                    .padding(18)
                    .motraCard(radius: 22)
                }
                .padding(16)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle(exercise.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
            }
            #if DEBUG
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--trends-volume") {
                    selectedMetric = .volume
                }
                if args.contains("--trends-all") {
                    selectedRange = .all
                }
            }
            #endif
        }
    }

    private func rawSessionPoints(unit: WeightUnit) -> [(date: Date, value: Double)] {
        let now = Date()
        let cutoff: Date = {
            switch selectedRange {
            case .month: return now.addingTimeInterval(-30 * 86400)
            case .sixMonths: return now.addingTimeInterval(-180 * 86400)
            case .year: return now.addingTimeInterval(-365 * 86400)
            case .all: return .distantPast
            }
        }()

        return appState.sessions
            .filter { $0.startedAt >= cutoff }
            .sorted { $0.startedAt < $1.startedAt }
            .compactMap { s in
                let matchingLogs = s.exercises.filter { $0.exerciseID == exercise.id }
                let completedSets = matchingLogs.flatMap(\.sets).filter(\.isCompleted)
                guard !completedSets.isEmpty else { return nil }
                let valKg: Double
                switch selectedMetric {
                case .maxWeight:
                    valKg = completedSets.compactMap { $0.weightKg.isFinite ? $0.weightKg : nil }.max() ?? 0
                case .est1RM:
                    valKg = completedSets.compactMap { $0.estimated1RMKg.isFinite ? $0.estimated1RMKg : nil }.max() ?? 0
                case .volume:
                    valKg = matchingLogs.reduce(0.0) { $0 + $1.completedEffectiveVolumeKg(dumbbellMode: appState.preferences.dumbbellDisplayMode, catalog: appState.catalog) }
                }
                return valKg > 0 ? (s.startedAt, unit.fromKilograms(valKg)) : nil
            }
    }

 /// Cleanly bins dense history into spaced monthly or weekly columns
 /// so charts never collapse into a dense wall or truncate X-axis ticks.
    private func binPoints(_ pts: [(date: Date, value: Double)]) -> [BinnedBar] {
        guard !pts.isEmpty else { return [] }
        let cal = Calendar.current

        if selectedRange == .month || pts.count <= 10 {
            return pts.enumerated().map { idx, pt in
                BinnedBar(
                    id: "s-\(idx)",
                    label: pt.date.formatted(.dateTime.month(.abbreviated).day()),
                    date: pt.date,
                    value: pt.value
                )
            }
        }

 // Bin by calendar month (keeping concise `MMM` labels)
        var order: [String] = []
        var grouped: [String: (date: Date, values: [Double])] = [:]
        for pt in pts {
            let comps = cal.dateComponents([.year, .month], from: pt.date)
            let key = String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
            if grouped[key] == nil {
                order.append(key)
                let start = cal.date(from: comps) ?? pt.date
                grouped[key] = (start, [pt.value])
            } else {
                grouped[key]?.values.append(pt.value)
            }
        }

        return order.compactMap { key in
            guard let entry = grouped[key] else { return nil }
            let aggValue: Double = selectedMetric == .volume
                ? entry.values.reduce(0, +)
                : (entry.values.max() ?? 0)
            let label = entry.date.formatted(.dateTime.month(.abbreviated))
            return BinnedBar(id: key, label: label, date: entry.date, value: aggValue)
        }
    }

    private func visibleAxisIDs(_ bars: [BinnedBar]) -> [String] {
        guard bars.count > 6 else { return bars.map(\.id) }
        let step = max(1, bars.count / 4)
        var out: [String] = []
        for idx in stride(from: 1, to: bars.count - 1, by: step) {
            out.append(bars[idx].id)
        }
        return out
    }
}
