import SwiftUI
import PhotosUI
import OpenMotraDomain

/// Modal wrapper for `WorkoutDetailContent` (used when opening a session globally via `appState.selectedHistorySession`).
struct WorkoutDetailSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let session: WorkoutSession

    var body: some View {
        NavigationStack {
            WorkoutDetailContent(session: session, isModal: true) {
                dismiss()
            }
        }
    }
}

/// OpenMotra Workout Detail:
/// Native nav bar (`Workout` title, `...` menu), hairline-divided 3-col metrics (label above value),
/// clickable `Workout Log` exercise cards, monochrome `Details` muscle map, Teal `Rest Time` chart,
/// and Red `Average Heart Rate` bar chart + Heart Rate Zones.
struct WorkoutDetailContent: View {
    @Environment(OpenMotraAppState.self) private var appState
    let session: WorkoutSession
    var isModal: Bool = false
    let onClose: () -> Void

    @State private var savedTemplateBanner = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var expandedExerciseIDs: Set<UUID> = []
    @State private var inspectingExercise: ExerciseDefinition?
    @State private var showDeleteConfirm = false

    var body: some View {
        let liveSession = appState.sessions.first(where: { $0.id == session.id }) ?? session
        let totalVol = liveSession.completedEffectiveVolumeKg(
            dumbbellMode: appState.preferences.dumbbellDisplayMode,
            catalog: appState.catalog
        )
        let muscleSummary = WorkoutMuscleSummary(session: liveSession, catalog: appState.catalog)
        let hasAnyCompleted = liveSession.completedSetsCount > 0
        let loggedExercises: [(exercise: WorkoutExerciseLog, sets: [WorkoutSetLog])] = liveSession.exercises.compactMap { ex in
            let visibleSets = hasAnyCompleted ? ex.sets.filter(\.isCompleted) : ex.sets
            guard !visibleSets.isEmpty else { return nil }
            return (ex, visibleSets)
        }

        ScrollView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 18) {
 // Header: Title & Date
                    VStack(alignment: .leading, spacing: 4) {
                        Text(liveSession.title)
                            .font(.title2.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text(liveSession.startedAt.formatted(date: .long, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }

 // Hairline-divided 3-column metrics strip (Label ABOVE Value)
                    HStack(spacing: 0) {
                        detailMetric("Total Time", liveSession.completedDurationSeconds.map(MotraTheme.formatDurationDetailed) ?? "-")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Rectangle().fill(MotraTheme.quaternaryLabel).frame(width: 0.75, height: 32)
                        detailMetric("Total Volume", liveSession.isCardioOnly ? "-" : appState.preferredUnit.formatted(totalVol))
                            .padding(.leading, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Rectangle().fill(MotraTheme.quaternaryLabel).frame(width: 0.75, height: 32)
                        detailMetric("Calories", liveSession.activeCalories.flatMap(MotraTheme.formatRoundedCount).map { "\($0) kcal" } ?? "-")
                            .padding(.leading, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)

                    if let notes = liveSession.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(notes)
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }

 // Attached Photos strip
                    if !liveSession.photoFilenames.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(liveSession.photoFilenames, id: \.self) { name in
                                    WorkoutPhotoThumbnail(filename: name, size: 96, cornerRadius: 14)
                                }
                            }
                        }
                    }

 // Repeat / Save / Add Photo action pills
                    HStack(spacing: 10) {
                        if !liveSession.isCardioOnly {
                            Button {
                                let copy = liveSession
                                onClose()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    appState.repeatWorkout(copy)
                                }
                            } label: {
                                Label("Repeat", systemImage: "arrow.counterclockwise")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabelInverted)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard !savedTemplateBanner else { return }
                                Task {
                                    await appState.saveSessionAsTemplate(liveSession)
                                    savedTemplateBanner = true
                                }
                            } label: {
                                Label(savedTemplateBanner ? "Saved" : "Save", systemImage: savedTemplateBanner ? "checkmark" : "bookmark")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(savedTemplateBanner ? MotraTheme.green : MotraTheme.primaryLabel)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(MotraTheme.groupedPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(savedTemplateBanner)
                        }

                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Image(systemName: "photo.badge.plus")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(width: 44, height: 44)
                                .background(MotraTheme.groupedPrimary, in: Circle())
                        }
                    }

 // Workout Log
                    if !loggedExercises.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Workout Log")
                                .font(.title3.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)

                            ForEach(loggedExercises, id: \.exercise.id) { entry in
                                workoutLogCard(exercise: entry.exercise, sets: entry.sets)
                            }
                        }
                    }

 // Details Monochrome Muscle Map
                    if !muscleSummary.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Details")
                                .font(.title3.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            MuscleDetailsCard(summary: muscleSummary)
                        }
                        .id("workout-details-section")
                    }

 // Teal Rest Time Chart
                    WorkoutRestTimeChartCard(session: liveSession)

 // Red Average Heart Rate Chart
                    WorkoutHeartRateCard(session: liveSession)

 // Heart Rate Zones
                    if let zones = liveSession.heartRateZones, zones.hasData {
                        HeartRateZonesCard(zones: zones)
                            .padding(18)
                            .motraCard(radius: 22)
                    }

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Text("Delete Workout")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.heartRed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
                .padding(.bottom, 40)
                #if DEBUG
                .task {
                    if ProcessInfo.processInfo.arguments.contains("--scroll-details") {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        proxy.scrollTo("workout-details-section", anchor: .top)
                    }
                }
                #endif
            }
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Workout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MotraTheme.primaryBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !liveSession.isCardioOnly {
                        Button {
                            let copy = liveSession
                            onClose()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                appState.repeatWorkout(copy)
                            }
                        } label: {
                            Label("Repeat Workout", systemImage: "arrow.counterclockwise")
                        }
                        Button {
                            guard !savedTemplateBanner else { return }
                            Task {
                                await appState.saveSessionAsTemplate(liveSession)
                                savedTemplateBanner = true
                            }
                        } label: {
                            Label(savedTemplateBanner ? "Saved as Template" : "Save as Template", systemImage: savedTemplateBanner ? "checkmark" : "bookmark")
                        }
                        .disabled(savedTemplateBanner)
                    }
                    Divider()
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete Workout", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .alert("Delete Workout?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task {
                    await appState.deleteSession(id: liveSession.id)
                    onClose()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This workout will be permanently removed.")
        }
        .sheet(item: $inspectingExercise) { ex in
            ExerciseDetailSheet(exercise: ex)
                .environment(appState)
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    _ = await appState.saveWorkoutPhoto(data: data, for: liveSession.id)
                }
            }
        }
    }

    private func workoutLogCard(exercise: WorkoutExerciseLog, sets: [WorkoutSetLog]) -> some View {
        let def = appState.catalog.exercise(id: exercise.exerciseID)
        let isDBPerHand = def?.isPerHandDumbbell(mode: appState.preferences.dumbbellDisplayMode) ?? false
        let isExpanded = expandedExerciseIDs.contains(exercise.id)
        let setCountText = sets.count == 1 ? "1 Set" : "\(MotraTheme.formatCount(sets.count)) Sets"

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
                    ExerciseThumbnail(exercise: def, size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.exerciseName)
                            .font(.subheadline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                        Text(setCountText)
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.tertiaryLabel)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle()
                        .fill(MotraTheme.quaternaryLabel)
                        .frame(height: 0.5)

                    ForEach(sets) { set in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(set.setType == .working ? "Set \(set.setIndex)" : set.setType.shortLabel)
                                    .font(.subheadline)
                                    .foregroundStyle(set.setType == .warmup ? MotraTheme.restOrange : MotraTheme.secondaryLabel)
                                Spacer()
                                if let dist = set.distanceMeters, dist.isFinite, dist > 0 {
                                    Text(formatDistance(dist))
                                        .font(.caption)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                                if let dur = set.durationSeconds, dur.isFinite, dur > 0 && set.reps == 0 {
                                    Text(HeartRateZones.formatDuration(dur))
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                } else {
                                    Text("\(appState.preferredUnit.formattedLoad(set.weightKg, isPerHandDumbbell: isDBPerHand)) × \(MotraTheme.formatCount(set.reps))")
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                }
                                if set.detectedAutomatically {
                                    MotraWaveIcon(color: MotraTheme.motraBlue, height: 11)
                                }
                            }
                            if let vbt = set.velocityMetrics {
                                Text(vbt.compactBadgeText)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(MotraTheme.secondaryLabel)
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
                        .padding(.bottom, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .motraCard(radius: 18)
    }

    private func detailMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryLabel)
            Text(value)
                .font(.headline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func formatDistance(_ meters: Double) -> String {
        if appState.preferences.distanceUnit == .mi {
            return String(format: "%.2f mi", meters / 1609.344)
        }
        return String(format: "%.2f km", meters / 1000.0)
    }
}
