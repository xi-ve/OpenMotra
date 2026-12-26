import SwiftUI
import Charts
import OpenMotraDomain

/// OpenMotra Analytics & Insights cards for Tab 3 (`Trends`):
/// Volume Trend bronze bars, Consistency & Streaks, Highlights, Personal Records, and Intensity / HR Zones.
/// Zero novelty gimmick chips, zero harsh borders, crisp warm bronze accents.
struct TrendsInsightsSection: View {
    @Environment(OpenMotraAppState.self) private var appState
    let stats: TrainingStatistics
    let prs: [ExercisePRSummary]
    let onInspectExercise: (ExerciseDefinition) -> Void
    let onInspectSession: (WorkoutSession) -> Void

    var body: some View {
        VStack(spacing: 16) {
            if !stats.volumeTrend.isEmpty {
                volumeTrendCard
            }
            consistencyCard
            highlightsCard
            if !prs.isEmpty {
                personalRecordsCarousel
            }
            if stats.averageHeartRateBPM != nil || stats.averageEffortRPE != nil || stats.aggregateHeartRateZones != nil {
                intensityCard
            }
        }
    }

 // MARK: - Volume Trend Bronze Bar Chart
    private var volumeTrendCard: some View {
        let unit = appState.preferredUnit
        let peakKg = stats.volumeTrend.map(\.volumeKg).max() ?? 0
        let barCount = stats.volumeTrend.count
        let visibleLabels = selectedXAxisLabels(buckets: stats.volumeTrend)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(stats.volumeTrendGranularity.chartTitle)
                    .font(.headline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                if peakKg > 0 {
                    Text("Peak \(MotraTheme.compactVolume(peakKg, unit: unit))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(MotraTheme.bronze)
                }
            }

 // 6 compact summary metrics
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), alignment: .leading, spacing: 10) {
                kpiCell(MotraTheme.formatCount(stats.totalWorkouts), "Workouts")
                kpiCell(MotraTheme.formatCount(stats.totalSets), "Sets")
                kpiCell(MotraTheme.formatCount(stats.totalReps), "Reps")
                kpiCell(MotraTheme.formatDurationMinutes(stats.totalDurationSeconds), "Total Time")
                kpiCell(MotraTheme.formatDurationMinutes(stats.averageDurationSeconds), "Avg Session")
                kpiCell(stats.totalActiveCalories > 0 ? (MotraTheme.formatRoundedCount(stats.totalActiveCalories) ?? "-") : "-", "Calories")
            }

            Chart(stats.volumeTrend) { bucket in
                BarMark(
                    x: .value("Period", bucket.id),
                    y: .value("Volume", unit.fromKilograms(bucket.volumeKg)),
                    width: .ratio(barCount > 16 ? 0.55 : 0.62)
                )
                .foregroundStyle(MotraTheme.bronze)
                .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: visibleLabels) { value in
                    AxisValueLabel {
                        if let id = value.as(String.self),
                           let bucket = stats.volumeTrend.first(where: { $0.id == id }) {
                            Text(bucket.label)
                                .font(.caption2)
                                .foregroundStyle(MotraTheme.secondaryLabel)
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
            .frame(height: 156)
        }
        .padding(18)
        .motraCard(radius: 22)
    }

 // MARK: - Consistency & Weekday Cadence
    private var consistencyCard: some View {
        let maxDay = max(1, stats.weekdayDistribution.map(\.workoutCount).max() ?? 1)
        let rateText = String(format: "%.1f / wk", stats.averageWorkoutsPerWeek)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Consistency")
                    .font(.headline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                Text(rateText)
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(MotraTheme.bronze)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(MotraTheme.bronzeSoft, in: Capsule())
            }

            HStack(spacing: 0) {
                kpiCell("\(MotraTheme.formatCount(stats.currentWeeklyStreak))w", "Current Streak")
                    .frame(maxWidth: .infinity, alignment: .leading)
                kpiCell("\(MotraTheme.formatCount(stats.longestWeeklyStreak))w", "Best Streak")
                    .frame(maxWidth: .infinity, alignment: .leading)
                kpiCell(MotraTheme.formatCount(stats.activeDaysCount), "Active Days")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(stats.weekdayDistribution) { day in
                    let ratio = CGFloat(day.workoutCount) / CGFloat(maxDay)
                    let isFav = stats.favoriteWeekday?.id == day.id
                    VStack(spacing: 5) {
                        Text(day.workoutCount > 0 ? "\(day.workoutCount)" : "")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isFav ? MotraTheme.bronze : MotraTheme.bronze.opacity(0.32))
                            .frame(height: max(6, ratio * 56))
                        Text(day.shortLabel)
                            .font(.caption2.weight(isFav ? .bold : .medium))
                            .foregroundStyle(isFav ? MotraTheme.primaryLabel : MotraTheme.secondaryLabel)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 88, alignment: .bottom)
        }
        .padding(18)
        .motraCard(radius: 22)
    }

 // MARK: - Highlights
    private var highlightsCard: some View {
        let unit = appState.preferredUnit
        return VStack(alignment: .leading, spacing: 12) {
            Text("Highlights")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

            VStack(spacing: 0) {
                if let heaviest = stats.heaviestSession {
                    Button {
                        if let s = appState.sessions.first(where: { $0.id == heaviest.sessionID }) {
                            onInspectSession(s)
                        }
                    } label: {
                        highlightRow(
                            title: "Biggest Session",
                            subtitle: heaviest.title,
                            value: unit.formatted(heaviest.volumeKg),
                            showChevron: true
                        )
                    }
                    .buttonStyle(.plain)
                    hairlineDivider
                }

                if let lift = stats.heaviestLift {
                    Button {
                        onInspectExercise(appState.exerciseOrFallback(id: lift.exerciseID, name: lift.exerciseName))
                    } label: {
                        highlightRow(
                            title: "Heaviest Lift",
                            subtitle: lift.exerciseName,
                            value: "\(unit.formattedLoad(lift.loggedWeightKg, isPerHandDumbbell: lift.isPerHandDumbbell)) × \(lift.reps)",
                            showChevron: true
                        )
                    }
                    .buttonStyle(.plain)
                    hairlineDivider
                }

                if let longest = stats.longestSession {
                    Button {
                        if let s = appState.sessions.first(where: { $0.id == longest.sessionID }) {
                            onInspectSession(s)
                        }
                    } label: {
                        highlightRow(
                            title: "Longest Workout",
                            subtitle: longest.title,
                            value: MotraTheme.formatDurationMinutes(longest.durationSeconds),
                            showChevron: true
                        )
                    }
                    .buttonStyle(.plain)
                    hairlineDivider
                }

                highlightRow(
                    title: "Exercises Logged",
                    subtitle: "Unique movements",
                    value: MotraTheme.formatCount(stats.uniqueExercisesCount)
                )
            }
        }
        .padding(18)
        .motraCard(radius: 22)
    }

 // MARK: - Personal Records Carousel
    private var personalRecordsCarousel: some View {
        let unit = appState.preferredUnit
        return VStack(alignment: .leading, spacing: 10) {
            Text("Personal Records")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)
                .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(prs.prefix(10)) { pr in
                        let def = appState.exerciseOrFallback(id: pr.exerciseID, name: pr.exerciseName)
                        let isDB = def.isPerHandDumbbell(mode: appState.preferences.dumbbellDisplayMode)
                        Button {
                            onInspectExercise(def)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Est. 1RM")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(MotraTheme.bronze)
                                Text(pr.exerciseName)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .lineLimit(1)
                                Text(unit.formattedLoad(pr.best1RMKg, isPerHandDumbbell: isDB))
                                    .font(.title3.bold().monospacedDigit())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                            }
                            .padding(14)
                            .frame(width: 176, alignment: .leading)
                            .motraCard(radius: 18)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

 // MARK: - Intensity & Heart Rate Zones
    private var intensityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Intensity")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

            HStack(spacing: 0) {
                if let rpe = stats.averageEffortRPE {
                    kpiCell(String(format: "%.1f / 10", rpe), "Avg Effort")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let hr = stats.averageHeartRateBPM {
                    kpiCell("\(Int(hr.rounded())) bpm", "Avg Heart Rate")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let ratio = stats.autoTrackedSetRatio {
                    kpiCell("\(Int((ratio * 100).rounded()))%", "Auto-Tracked")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let zones = stats.aggregateHeartRateZones, zones.hasData {
                hairlineDivider
                HeartRateZonesCard(zones: zones)
            }
        }
        .padding(18)
        .motraCard(radius: 22)
    }

 // MARK: - Helpers
    private func kpiCell(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(MotraTheme.secondaryLabel)
                .lineLimit(1)
        }
    }

    private func highlightRow(title: String, subtitle: String, value: String, showChevron: Bool = false) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MotraTheme.primaryLabel)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .lineLimit(1)
            }
            Spacer()
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MotraTheme.tertiaryLabel)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(MotraTheme.quaternaryLabel)
            .frame(height: 0.5)
    }

    private func selectedXAxisLabels(buckets: [VolumeTrendBucket]) -> [String] {
        guard buckets.count > 6 else { return buckets.map(\.id) }
        let strideStep = max(1, buckets.count / 5)
        var picked: [String] = []
        for idx in stride(from: 0, to: buckets.count, by: strideStep) {
            picked.append(buckets[idx].id)
        }
        if let last = buckets.last?.id, picked.last != last {
            picked.append(last)
        }
        return picked
    }
}
