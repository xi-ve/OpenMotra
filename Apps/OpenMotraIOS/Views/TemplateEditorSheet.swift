import SwiftUI
import OpenMotraDomain

struct TemplateEditorSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State var template: WorkoutTemplate
    @State private var showExercisePicker = false

    private var existsInStore: Bool {
        appState.templates.contains(where: { $0.id == template.id })
    }

    var body: some View {
        let unit = appState.preferredUnit

        NavigationStack {
            Form {
                Section("Template") {
                    TextField("Name", text: $template.name)
                    TextField("Focus", text: $template.focusSummary)
                    Stepper("Duration: \(template.estimatedMinutes) min", value: $template.estimatedMinutes, in: 15...120, step: 5)
                }

                Section("Exercises") {
                    if template.exercises.isEmpty {
                        Text("No exercises")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($template.exercises) { $item in
                            let def = appState.catalog.exercise(id: item.exerciseID)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.exerciseName)
                                    .font(.subheadline.bold())
                                Stepper("\(item.targetSets) sets", value: $item.targetSets, in: 1...10)
                                    .font(.caption)
                                Stepper("Min reps: \(item.targetRepMin)", value: $item.targetRepMin, in: 1...max(1, item.targetRepMax))
                                    .font(.caption)
                                Stepper("Max reps: \(item.targetRepMax)", value: $item.targetRepMax, in: min(30, max(1, item.targetRepMin))...max(30, item.targetRepMax))
                                    .font(.caption)
                                Stepper(
                                    "Weight: \(unit.formatted(item.suggestedWeightKg ?? 0))",
                                    value: Binding(
                                        get: { item.suggestedWeightKg ?? 0 },
                                        set: { item.suggestedWeightKg = $0 }
                                    ),
                                    in: 0...300,
                                    step: unit.toKilograms(unit.displayStep(for: def?.equipment))
                                )
                                .font(.caption)
                                Stepper(
                                    "Rest: \(Int(item.restSeconds))s",
                                    value: $item.restSeconds,
                                    in: 15...300,
                                    step: 15
                                )
                                .font(.caption)
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { offsets in
                            template.exercises.remove(atOffsets: offsets)
                        }
                        .onMove { from, to in
                            template.exercises.move(fromOffsets: from, toOffset: to)
                        }
                    }

                    Button {
                        showExercisePicker = true
                    } label: {
                        Label("Add Exercise", systemImage: "plus.circle.fill")
                    }
                }

                if existsInStore {
                    Section {
                        Button("Delete Template", role: .destructive) {
                            Task {
                                await appState.deleteTemplate(id: template.id)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let cleaned = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        template.name = cleaned.isEmpty ? "Custom Workout" : cleaned
                        Task {
                            await appState.saveTemplate(template)
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(MotraTheme.motraBlue, in: Circle())
                    }
                }
            }
            .sheet(isPresented: $showExercisePicker) {
                TemplateExercisePickerSheet(excludedIDs: Set(template.exercises.map(\.exerciseID))) { def in
                    guard !template.exercises.contains(where: { $0.exerciseID == def.id }) else { return }
                    let smart = AdaptiveWorkoutPlanner.suggestSmartWeight(
                        for: def,
                        history: appState.sessions,
                        gym: appState.activeGym,
                        progressionStyle: appState.preferences.progressionStyle,
                        enabled: appState.preferences.smartWeightsEnabled
                    )
                    template.exercises.append(
                        TemplateExercise(
                            exerciseID: def.id,
                            exerciseName: def.name,
                            targetSets: 3,
                            targetRepMin: 8,
                            targetRepMax: 12,
                            suggestedWeightKg: smart.recommendedWeightKg,
                            restSeconds: TimeInterval(appState.preferredRestSeconds(for: def.id))
                        )
                    )
                }
                .environment(appState)
            }
        }
    }
}

private struct TemplateExercisePickerSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var equipmentFilter: EquipmentType?
    let excludedIDs: Set<String>
    let onSelect: (ExerciseDefinition) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(appState.catalog.search(query: query, equipment: equipmentFilter).filter { !excludedIDs.contains($0.id) }) { ex in
                    Button {
                        onSelect(ex)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ex.name).foregroundStyle(.primary)
                            Text("\(ex.equipment.displayName) • \(ex.primaryMuscles.map(\.displayName).joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search exercises")
            .navigationTitle("Add to Template")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("All Equipment") { equipmentFilter = nil }
                        ForEach(EquipmentType.allCases) { eq in
                            Button(eq.displayName) { equipmentFilter = eq }
                        }
                    } label: {
                        Label(equipmentFilter?.displayName ?? "Filter", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
    }
}
