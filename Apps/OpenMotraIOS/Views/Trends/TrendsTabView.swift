import SwiftUI
import OpenMotraDomain

/// Dedicated Tab 3 (`Trends`) OpenMotra:
/// Native nav bar with Share (left) & Search (right -> pushes `ExerciseBrowserView`),
/// Hero Volume KPI, signature 6-axis warm-bronze `MuscleRadarCard`, `Exercise Stats` list,
/// compact `Muscle Recovery` link card, and full local `TrendsInsightsSection`.
struct TrendsTabView: View {
    @Environment(OpenMotraAppState.self) private var appState

    @State private var selectedRange: StatsTimeRange = .allTime
    @State private var showExerciseBrowser = false
    @State private var showAllExerciseStats = false
    @State private var showRecoveryDestination = false
    @State private var trendsExercise: ExerciseDefinition?
    @State private var detailExercise: ExerciseDefinition?

    var body: some View {
        let now = Date()
        let stats = TrainingStatsEngine.compute(
            sessions: appState.sessions,
            range: selectedRange,
            dumbbellMode: appState.preferences.dumbbellDisplayMode,
            catalog: appState.catalog,
            now: now
        )
        let prs: [ExercisePRSummary] = {
            if selectedRange == .allTime { return appState.allExercisePRs }
            guard let cutoff = selectedRange.startDate(relativeTo: now) else { return appState.allExercisePRs }
            return PREngine.allExercisePRs(sessions: appState.sessions.filter { $0.startedAt >= cutoff })
        }()
        let shareSummary = buildShareSummary(stats: stats)
        let heroVolumeText: String = {
            let display = appState.preferredUnit.fromKilograms(stats.totalVolumeKg)
            if display >= 1000, let rounded = MotraTheme.formatRoundedCount(display) {
                return "\(rounded) \(appState.preferredUnit.label)"
            }
            return appState.preferredUnit.formatted(stats.totalVolumeKg)
        }()

        let prsByID = Dictionary(uniqueKeysWithValues: prs.map { ($0.exerciseID, $0) })

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
 // Persistent Top-Level 5-Range Time Filter (scopes every card below)
                    MotraCapsuleSegmentedControl(
                        options: StatsTimeRange.allCases,
                        selection: $selectedRange,
                        label: \.label
                    )

 // Hero KPI header
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Total Volume Lifted")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        Text(heroVolumeText)
                            .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 4)

 // Signature 6-axis Radar Card
                    MuscleRadarCard(
                        buckets: stats.muscleRadar,
                        unit: appState.preferredUnit,
                        selectedRange: $selectedRange
                    )

 // Exercise Stats grouped card (with Est. 1RM)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Exercise Stats")
                                .font(.title3.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            if stats.allExerciseStats.count > 5 {
                                Button("View All") {
                                    showAllExerciseStats = true
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MotraTheme.accent)
                            }
                        }

                        if stats.allExerciseStats.isEmpty {
                            Text("Complete a strength workout to see per-exercise trends.")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .motraCard(radius: 18)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(stats.allExerciseStats.prefix(6).enumerated()), id: \.element.id) { idx, stat in
                                    let def = appState.exerciseOrFallback(id: stat.exerciseID, name: stat.exerciseName)
                                    let pr1RM = prsByID[stat.exerciseID]?.best1RMKg
                                    if idx > 0 {
                                        Rectangle()
                                            .fill(MotraTheme.quaternaryLabel)
                                            .frame(height: 0.5)
                                            .padding(.leading, 64)
                                    }
                                    Button {
                                        trendsExercise = def
                                    } label: {
                                        HStack(spacing: 12) {
                                            ExerciseThumbnail(exercise: def, size: 38)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(stat.exerciseName)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(MotraTheme.primaryLabel)
                                                    .lineLimit(1)
                                                Text(stat.sessionsCount == 1 ? "1 session" : "\(stat.sessionsCount) sessions")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(MotraTheme.secondaryLabel)
                                            }
                                            Spacer()
                                            if let pr1RM, pr1RM > 0 {
                                                Text(appState.preferredUnit.formatted(pr1RM))
                                                    .font(.subheadline.bold().monospacedDigit())
                                                    .foregroundStyle(MotraTheme.accent)
                                            }
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(MotraTheme.tertiaryLabel)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .motraCard(radius: 18)
                        }
                    }

 // Compact Muscle Recovery destination card
                    recoveryEntryCard

 // Local Insights (Volume Trend, Consistency, Highlights, PRs, HR Zones)
                    if stats.totalWorkouts > 0 {
                        TrendsInsightsSection(
                            stats: stats,
                            prs: prs,
                            onInspectExercise: { def in detailExercise = def },
                            onInspectSession: { session in appState.selectedHistorySession = session }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 96)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Trends")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: shareSummary) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showExerciseBrowser = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                    }
                    Button {
                        appState.showSettingsSheet = true
                    } label: {
                        Image(systemName: "person.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .navigationDestination(isPresented: $showExerciseBrowser) {
                ExerciseBrowserView()
            }
            .navigationDestination(isPresented: $showAllExerciseStats) {
                AllExerciseStatsView(stats: stats.allExerciseStats) { def in
                    trendsExercise = def
                }
            }
            .navigationDestination(isPresented: $showRecoveryDestination) {
                RecoveryReadinessView()
            }
            .sheet(item: $trendsExercise) { def in
                ExerciseTrendsSheet(exercise: def)
                    .environment(appState)
            }
            .sheet(item: $detailExercise) { def in
                ExerciseDetailSheet(exercise: def)
                    .environment(appState)
            }
            #if DEBUG
            .task {
                await appState.waitUntilLoaded()
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "--stats-range"), idx + 1 < args.count {
                    switch args[idx + 1].lowercased() {
                    case "7d": selectedRange = .sevenDays
                    case "30d": selectedRange = .thirtyDays
                    case "90d": selectedRange = .ninetyDays
                    case "1y": selectedRange = .oneYear
                    case "all": selectedRange = .allTime
                    default: break
                    }
                }
                if args.contains("--open-exercise-search") {
                    showExerciseBrowser = true
                } else if args.contains("--open-exercise-detail") {
                    detailExercise = appState.catalog.exercise(id: "barbell_bench_press")
                } else if args.contains("--open-exercise-trends") {
                    trendsExercise = appState.catalog.exercise(id: "machine_chest_press")
                }
            }
            #endif
        }
    }

    private var recoveryEntryCard: some View {
        let pct = appState.overallReadinessPercent
        let stage: RecoveryStage = pct >= 80 ? .recovered : (pct >= 45 ? .moderate : .fatigued)

        return Button {
            showRecoveryDestination = true
        } label: {
            HStack(spacing: 14) {
                MotraReadinessPill(percent: pct)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Muscle Recovery")
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Text(stage == .recovered ? "All major muscle groups ready" : "View body map & muscle readiness")
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MotraTheme.tertiaryLabel)
            }
            .padding(16)
            .motraCard(radius: 20)
        }
        .buttonStyle(.plain)
    }

    private func buildShareSummary(stats: TrainingStatistics) -> String {
        let vol = appState.preferredUnit.formatted(stats.totalVolumeKg)
        return "OpenMotra Trends (\(selectedRange.dropdownTitle)): \(stats.totalWorkouts) workouts • \(stats.totalSets) sets • \(vol) lifted"
    }
}

private struct AllExerciseStatsView: View {
    @Environment(OpenMotraAppState.self) private var appState
    let stats: [ExerciseVolumeStat]
    let onSelect: (ExerciseDefinition) -> Void
    @State private var searchText = ""

    var body: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? stats : stats.filter { $0.exerciseName.lowercased().contains(q) }

        List(filtered) { stat in
            Button {
                onSelect(appState.exerciseOrFallback(id: stat.exerciseID, name: stat.exerciseName))
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stat.exerciseName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("\(stat.sessionsCount) sessions • \(MotraTheme.formatCount(stat.totalSets)) sets")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                    Text(appState.preferredUnit.formatted(stat.bestWeightKg))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(MotraTheme.bronze)
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search exercises")
        .navigationTitle("Exercise Stats")
        .navigationBarTitleDisplayMode(.inline)
    }
}
