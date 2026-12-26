import SwiftUI
import OpenMotraDomain

/// OpenMotra Post-Workout Summary & Quick Edit:
/// Native inline nav bar with circular `✓` save, editable Private Notes, hairline-divided metrics,
/// Effort badge, PR banner, Exercise summary, and monochrome `Details` card.
struct WorkoutSummarySheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let session: WorkoutSession

    @State private var notesDraft = ""
    @State private var didSaveNotes = false
    @State private var expandedExerciseIDs: Set<UUID> = []
    @State private var inspectingExercise: ExerciseDefinition?

    var body: some View {
        let volKg = session.completedEffectiveVolumeKg(dumbbellMode: appState.preferences.dumbbellDisplayMode, catalog: appState.catalog)
        let muscleSummary = WorkoutMuscleSummary(session: session, catalog: appState.catalog)
        let hasAnyCompleted = session.completedSetsCount > 0
        let displayedExercises: [(exercise: WorkoutExerciseLog, sets: [WorkoutSetLog])] = session.exercises.compactMap { ex in
            let visible = hasAnyCompleted ? ex.sets.filter(\.isCompleted) : ex.sets
            guard !visible.isEmpty else { return nil }
            return (ex, visible)
        }
        let durationLabel = session.completedDurationSeconds.map(MotraTheme.formatDurationDetailed)
            ?? MotraTheme.formatDurationDetailed(max(60, session.durationSeconds))
        let caloriesLabel = session.activeCalories.flatMap(MotraTheme.formatRoundedCount).map { "\($0) kcal" } ?? "-"

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
 // Completion header
                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(MotraTheme.greenSoft)
                                .frame(width: 64, height: 64)
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(MotraTheme.green)
                        }
                        Text("Workout Complete")
                            .font(.title2.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text(session.title)
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)

 // Hairline-divided 3-col metrics
                    HStack(spacing: 0) {
                        summaryMetric("Total Time", durationLabel)
                        Rectangle().fill(MotraTheme.quaternaryLabel).frame(width: 0.75, height: 32)
                        summaryMetric("Total Volume", session.isCardioOnly ? "-" : appState.preferredUnit.formatted(volKg))
                        Rectangle().fill(MotraTheme.quaternaryLabel).frame(width: 0.75, height: 32)
                        summaryMetric("Calories", caloriesLabel)
                    }
                    .padding(.vertical, 12)
                    .motraCard(radius: 18)

 // Editable Private Notes card
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Private Notes")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        TextField("Add notes about how this session felt...", text: $notesDraft, axis: .vertical)
                            .lineLimit(2...4)
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.primaryLabel)
                    }
                    .padding(14)
                    .motraCard(radius: 18)

                    if let rpe = session.perceivedExertion {
                        HStack {
                            Label("Perceived Effort", systemImage: "sparkle")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            Text("\(rpe) / 10")
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        .padding(14)
                        .motraCard(radius: 16)
                    }

                    if !appState.lastCompletedWorkoutPRs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("New Personal Records", systemImage: "trophy.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.bronze)
                            ForEach(appState.lastCompletedWorkoutPRs) { pr in
                                let def = appState.catalog.exercise(id: pr.exerciseID)
                                let isDBPerHand = def?.isPerHandDumbbell(mode: appState.preferences.dumbbellDisplayMode) ?? false
                                HStack {
                                    Text(pr.exerciseName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                    Spacer()
                                    Text(appState.preferredUnit.formattedLoad(pr.valueKg, isPerHandDumbbell: isDBPerHand))
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(MotraTheme.bronze)
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MotraTheme.bronzeSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }

                    if !displayedExercises.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Workout Log")
                                .font(.headline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            ForEach(displayedExercises, id: \.exercise.id) { entry in
                                summaryWorkoutLogCard(exercise: entry.exercise, sets: entry.sets)
                            }
                        }
                    }

                    if !muscleSummary.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Details")
                                .font(.headline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            MuscleDetailsCard(summary: muscleSummary)
                        }
                    }

                    if let zones = session.heartRateZones, zones.hasData {
                        HeartRateZonesCard(zones: zones)
                            .padding(16)
                            .motraCard(radius: 20)
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle(session.startedAt.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveNotesAndDismiss()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(MotraTheme.motraBlue, in: Circle())
                    }
                }
            }
            .onAppear {
                notesDraft = session.notes ?? ""
            }
            .onDisappear {
                persistNotesIfNeeded()
            }
            .sheet(item: $inspectingExercise) { ex in
                ExerciseDetailSheet(exercise: ex)
                    .environment(appState)
            }
        }
    }

    private func summaryWorkoutLogCard(exercise: WorkoutExerciseLog, sets: [WorkoutSetLog]) -> some View {
        let def = appState.catalog.exercise(id: exercise.exerciseID)
        let isDBPerHand = def?.isPerHandDumbbell(mode: appState.preferences.dumbbellDisplayMode) ?? false
        let exVol = exercise.completedEffectiveVolumeKg(dumbbellMode: appState.preferences.dumbbellDisplayMode, catalog: appState.catalog)
        let shownCount = sets.count
        let setText = shownCount == 1 ? "1 Set" : "\(MotraTheme.formatCount(shownCount)) Sets"
        let isExpanded = expandedExerciseIDs.contains(exercise.id)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(duration: 0.22)) {
                    if isExpanded {
                        expandedExerciseIDs.remove(exercise.id)
                    } else {
                        expandedExerciseIDs.insert(exercise.id)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    ExerciseThumbnail(exercise: def, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.exerciseName)
                            .font(.subheadline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                        Text("\(setText) • \(appState.preferredUnit.formatted(exVol))")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.tertiaryLabel)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5)
                    ForEach(sets) { set in
                        HStack {
                            Text(set.setType == .working ? "Set \(set.setIndex)" : set.setType.shortLabel)
                                .font(.caption)
                                .foregroundStyle(set.setType == .warmup ? MotraTheme.restOrange : MotraTheme.secondaryLabel)
                            Spacer()
                            if let dur = set.durationSeconds, dur.isFinite, dur > 0 && set.reps == 0 {
                                Text(HeartRateZones.formatDuration(dur))
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                            } else {
                                Text("\(appState.preferredUnit.formattedLoad(set.weightKg, isPerHandDumbbell: isDBPerHand)) × \(MotraTheme.formatCount(set.reps))")
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                            }
                        }
                    }
                    Button {
                        inspectingExercise = appState.exerciseOrFallback(id: exercise.exerciseID, name: exercise.exerciseName)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chart.bar.fill")
                            Text("Exercise Info & Trends")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MotraTheme.tertiaryLabel)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .motraCard(radius: 16)
    }

    private func saveNotesAndDismiss() {
        persistNotesIfNeeded()
        dismiss()
    }

    private func persistNotesIfNeeded() {
        guard !didSaveNotes else { return }
        didSaveNotes = true
        let trimmed = notesDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = appState.sessions.firstIndex(where: { $0.id == session.id }),
           (appState.sessions[idx].notes ?? "") != trimmed {
            appState.sessions[idx].notes = trimmed.isEmpty ? nil : trimmed
            Task { await appState.persist(pushToWatch: false) }
        }
    }

    private func summaryMetric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryLabel)
            Text(value)
                .font(.headline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }
}
