import SwiftUI
import OpenMotraDomain

/// Compact horizontal Saved Template row with preview tap, readiness badge, and 1-tap play button.
struct SavedTemplateRow: View {
    @Environment(OpenMotraAppState.self) private var appState
    let template: WorkoutTemplate
    let readinessPercent: Int
    let onStart: () -> Void
    let onEdit: () -> Void
    var onPreview: (() -> Void)? = nil
    @State private var showDeleteConfirm = false

    var body: some View {
        let coverDef = template.exercises.first.flatMap { appState.catalog.exercise(id: $0.exerciseID) }
        let totalSets = template.exercises.reduce(0) { $0 + $1.targetSets }
        let exCount = template.exercises.count
        let exWord = exCount == 1 ? "Exercise" : "Exercises"
        let setWord = totalSets == 1 ? "Set" : "Sets"

        HStack(spacing: 10) {
            Button(action: onPreview ?? onStart) {
                HStack(spacing: 10) {
                    ExerciseThumbnail(exercise: coverDef, size: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(template.name)
                            .font(.subheadline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)

                        HStack(spacing: 6) {
                            Text("\(exCount) \(exWord) • \(totalSets) \(setWord)")
                                .font(.caption)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                                .lineLimit(1)
                            Text("\(readinessPercent)%")
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.readinessColor(Double(readinessPercent)))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MotraTheme.readinessColor(Double(readinessPercent)).opacity(0.15), in: Capsule())
                        }
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onStart) {
                Image(systemName: "play.fill")
                    .font(.caption.bold())
                    .foregroundStyle(MotraTheme.accentInk)
                    .frame(width: 34, height: 34)
                    .background(MotraTheme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start \(template.name)")

            Menu {
                Button {
                    onStart()
                } label: {
                    Label("Start Workout", systemImage: "play.fill")
                }
                Button {
                    onEdit()
                } label: {
                    Label("Edit Template", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .frame(width: 24, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .motraCard(radius: 18)
        .alert("Delete Template?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { await appState.deleteTemplate(id: template.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\"\(template.name)\" will be permanently removed.")
        }
    }
}

/// Quick preview modal for inspecting a template's exercises before starting or editing.
struct TemplatePreviewSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let template: WorkoutTemplate
    let readinessPercent: Int
    let onStart: () -> Void
    let onEdit: () -> Void
    @State private var inspectingExercise: ExerciseDefinition?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        if !template.focusSummary.isEmpty {
                            Text(template.focusSummary)
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        Spacer()
                        MotraReadinessPill(percent: readinessPercent)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(template.exercises.enumerated()), id: \.element.id) { idx, item in
                            let def = appState.catalog.exercise(id: item.exerciseID)
                            if idx > 0 {
                                Rectangle()
                                    .fill(MotraTheme.quaternaryLabel)
                                    .frame(height: 0.5)
                                    .padding(.leading, 68)
                            }
                            Button {
                                inspectingExercise = appState.exerciseOrFallback(id: item.exerciseID, name: item.exerciseName)
                            } label: {
                                HStack(spacing: 12) {
                                    ExerciseThumbnail(exercise: def, size: 42)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.exerciseName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(MotraTheme.primaryLabel)
                                            .lineLimit(1)
                                        let weightText = (item.suggestedWeightKg ?? 0) > 0
                                            ? " • \(appState.preferredUnit.formatted(item.suggestedWeightKg ?? 0))"
                                            : ""
                                        Text("\(item.targetSets) × \(item.targetRepMin)-\(item.targetRepMax)\(weightText)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(MotraTheme.secondaryLabel)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .motraCard(radius: 18)
                }
                .padding(16)
                .padding(.bottom, 96)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle(template.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit", action: onEdit)
                        .fontWeight(.semibold)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: onStart) {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.caption.bold())
                        Text("Start Workout").font(.headline.bold())
                    }
                    .foregroundStyle(MotraTheme.accentInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MotraTheme.primaryBackground.opacity(0.95))
            }
            .sheet(item: $inspectingExercise) { ex in
                ExerciseDetailSheet(exercise: ex)
                    .environment(appState)
            }
        }
    }
}

/// Full searchable & filterable `Saved Templates` destination.
struct SavedTemplatesView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @State private var searchText = ""
    @State private var selectedMuscle: MuscleGroup?
    @State private var sortByReadiness = false
    @State private var editingTemplate: WorkoutTemplate?
    @State private var didPersonalize = false

    var body: some View {
        let recoveryMap = appState.recoveryMap
        let readinessByID = Dictionary(uniqueKeysWithValues: appState.templates.map {
            ($0.id, AdaptiveWorkoutPlanner.templateReadinessPercent(for: $0, recovery: recoveryMap, catalog: appState.catalog))
        })
        let filtered = filteredTemplates(readinessByID: readinessByID)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
 // Search field
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MotraTheme.primaryLabel.opacity(0.65))
                    TextField("Search", text: $searchText)
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.primaryLabel)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.tertiaryLabel)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(MotraTheme.groupedPrimary, in: Capsule())

 // Filter & Sort pills (edge-to-edge scroll so trailing pill never clips hard)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Button("All Muscle Groups") { selectedMuscle = nil }
                            ForEach(MuscleGroup.allCases) { muscle in
                                Button(muscle.displayName) { selectedMuscle = muscle }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "figure.strengthtraining.traditional")
                                    .font(.caption2.weight(.semibold))
                                Text(selectedMuscle?.displayName ?? "All Muscle Groups")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(selectedMuscle != nil ? MotraTheme.primaryLabelInverted : MotraTheme.primaryLabel)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selectedMuscle != nil ? MotraTheme.primaryBackgroundInverted : MotraTheme.groupedPrimary, in: Capsule())
                        }

                        Button {
                            sortByReadiness.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.caption2.weight(.semibold))
                                Text(sortByReadiness ? "Readiness" : "Recent")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(sortByReadiness ? MotraTheme.primaryLabelInverted : MotraTheme.primaryLabel)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(sortByReadiness ? MotraTheme.primaryBackgroundInverted : MotraTheme.groupedPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task {
                                await appState.personalizeTemplateWeights()
                                didPersonalize = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: didPersonalize ? "checkmark" : "waveform")
                                    .font(.caption2.weight(.bold))
                                Text(didPersonalize ? "Updated" : "Smart Weights")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(didPersonalize ? MotraTheme.green : MotraTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(didPersonalize ? MotraTheme.greenSoft : MotraTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)

                if filtered.isEmpty {
                    VStack(spacing: 12) {
                        Text(appState.templates.isEmpty ? "No Templates Yet" : "No Matching Templates")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("Your templates will appear here.")
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        Button {
                            editingTemplate = WorkoutTemplate(name: "New Template", focusSummary: "", exercises: [])
                        } label: {
                            Label("Create New", systemImage: "plus")
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.primaryLabelInverted)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else {
                    VStack(spacing: 10) {
                        ForEach(filtered) { tpl in
                            SavedTemplateRow(
                                template: tpl,
                                readinessPercent: readinessByID[tpl.id] ?? 100,
                                onStart: { appState.requestStartWorkout(from: tpl) },
                                onEdit: { editingTemplate = tpl }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 96)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Saved Templates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editingTemplate = WorkoutTemplate(name: "New Template", focusSummary: "", exercises: [])
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .sheet(item: $editingTemplate) { tpl in
            TemplateEditorSheet(template: tpl)
                .environment(appState)
        }
    }

    private func filteredTemplates(readinessByID: [UUID: Int]) -> [WorkoutTemplate] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = appState.templates.filter { tpl in
            if !query.isEmpty {
                let inName = tpl.name.lowercased().contains(query)
                let inFocus = tpl.focusSummary.lowercased().contains(query)
                let inEx = tpl.exercises.contains { $0.exerciseName.lowercased().contains(query) }
                if !(inName || inFocus || inEx) { return false }
            }
            if let muscle = selectedMuscle {
                let matches = tpl.exercises.contains { item in
                    appState.catalog.exercise(id: item.exerciseID)?.primaryMuscles.contains(muscle) ?? false
                }
                if !matches { return false }
            }
            return true
        }
        if sortByReadiness {
            return base.sorted { (readinessByID[$0.id] ?? 100) > (readinessByID[$1.id] ?? 100) }
        }
        return base
    }
}
