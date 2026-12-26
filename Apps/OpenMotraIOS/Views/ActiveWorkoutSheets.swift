import SwiftUI
import OpenMotraDomain

struct SwapExerciseSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let current: ExerciseDefinition

    var body: some View {
        let activeIDs = Set((appState.activeWorkout?.exercises ?? []).map(\.exerciseID))
        let alts = AdaptiveWorkoutPlanner.swapAlternatives(for: current, gym: appState.activeGym, catalog: appState.catalog)
            .filter { !activeIDs.contains($0.id) }
        NavigationStack {
            Group {
                if alts.isEmpty {
                    ContentUnavailableView(
                        "No Alternatives",
                        systemImage: "arrow.triangle.2.circlepath",
                        description: Text("All matching alternatives are already in this workout.")
                    )
                } else {
                    List(alts) { alt in
                        Button {
                            appState.swapExercise(oldID: current.id, with: alt)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ExerciseThumbnail(exercise: alt, size: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(alt.name).font(.subheadline.bold()).foregroundStyle(MotraTheme.primaryLabel)
                                    Text("\(alt.equipment.displayName) • \(alt.primaryMuscles.map(\.displayName).joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
            .navigationTitle("Swap Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
        }
    }
}

/// Multi-select Exercise Library picker:
/// Top search field (zero list overlap), 3 filter pills (Muscles / Equipment / Auto-Detected),
/// multi-select check circles, and sticky inverted `Add Exercise (N)` capsule.
struct ExercisePickerSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedMuscle: MuscleGroup?
    @State private var selectedEquipment: EquipmentType?
    @State private var onlyAutoDetected = false
    @State private var selectedIDs: Set<String> = []
    @State private var showCustomExercise = false

    var singleSelect: Bool = false
    let onPick: ([ExerciseDefinition]) -> Void

    private var filteredExercises: [ExerciseDefinition] {
        appState.catalog.search(query: query, equipment: selectedEquipment).filter { ex in
            if let m = selectedMuscle, !ex.primaryMuscles.contains(m) { return false }
            if onlyAutoDetected && !ex.supportsAutoDetect { return false }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
 // Top search bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                    TextField("Search", text: $query)
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.primaryLabel)
                    if !query.isEmpty {
                        Button { query = "" } label: {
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
                .padding(.horizontal, 16)
                .padding(.top, 6)

 // 3 filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Button("All Muscle Groups") { selectedMuscle = nil }
                            ForEach(MuscleGroup.allCases) { m in
                                Button(m.displayName) { selectedMuscle = m }
                            }
                        } label: {
                            filterChip(selectedMuscle?.displayName ?? "All Muscle Groups", active: selectedMuscle != nil)
                        }

                        Menu {
                            Button("All Equipment") { selectedEquipment = nil }
                            ForEach(EquipmentType.allCases) { eq in
                                Button(eq.displayName) { selectedEquipment = eq }
                            }
                        } label: {
                            filterChip(selectedEquipment?.displayName ?? "All Equipment", active: selectedEquipment != nil)
                        }

                        Button {
                            onlyAutoDetected.toggle()
                        } label: {
                            filterChip(onlyAutoDetected ? "Auto-Detected" : "All Types", active: onlyAutoDetected)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                }

 // Multi-select exercise list
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredExercises) { ex in
                            let isSelected = selectedIDs.contains(ex.id)
                            Button {
                                if singleSelect {
                                    onPick([ex])
                                    dismiss()
                                } else if isSelected {
                                    selectedIDs.remove(ex.id)
                                } else {
                                    selectedIDs.insert(ex.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ExerciseThumbnail(exercise: ex, size: 46)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ex.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(MotraTheme.primaryLabel)
                                            .lineLimit(1)
                                        Text(ex.primaryMuscles.map(\.displayName).joined(separator: " | "))
                                            .font(.caption)
                                            .foregroundStyle(MotraTheme.secondaryLabel)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if !singleSelect {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(isSelected ? MotraTheme.primaryLabel : MotraTheme.tertiaryLabel)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Rectangle()
                                .fill(MotraTheme.quaternaryLabel)
                                .frame(height: 0.5)
                                .padding(.leading, 74)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .safeAreaInset(edge: .bottom) {
                    if !singleSelect && !selectedIDs.isEmpty {
                        Button {
                            let filtered = filteredExercises
                            let filteredIDs = Set(filtered.map(\.id))
                            let picked = filtered.filter { selectedIDs.contains($0.id) }
                                + appState.catalog.allExercises.filter { selectedIDs.contains($0.id) && !filteredIDs.contains($0.id) }
                            onPick(picked)
                            dismiss()
                        } label: {
                            Text("Add Exercise (\(selectedIDs.count))")
                                .font(.headline.bold())
                                .foregroundStyle(MotraTheme.primaryLabelInverted)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(MotraTheme.primaryBackground.opacity(0.95))
                    }
                }
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Exercise Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !selectedIDs.isEmpty {
                        Button("Clear") { selectedIDs.removeAll() }
                    } else {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showCustomExercise = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                    }
                }
            }
            .sheet(isPresented: $showCustomExercise) {
                CustomExerciseCreatorSheet()
                    .environment(appState)
            }
        }
    }

    private func filterChip(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? MotraTheme.primaryLabelInverted : MotraTheme.primaryLabel)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? MotraTheme.primaryBackgroundInverted : MotraTheme.groupedPrimary, in: Capsule())
    }
}

#if DEBUG
struct SimulateWearableSetSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var chosenExerciseID = "machine_chest_press"
    @State private var repCount = 8

    var body: some View {
        NavigationStack {
            Form {
                Section("Movement") {
                    Picker("Exercise", selection: $chosenExerciseID) {
                        Text("Machine Chest Press").tag("machine_chest_press")
                        Text("Pec Deck Fly").tag("pec_deck")
                        Text("Lat Pulldown").tag("lat_pulldown")
                        Text("Barbell Bench Press").tag("barbell_bench_press")
                        Text("Dumbbell Bicep Curl").tag("dumbbell_bicep_curl")
                    }
                    Stepper("Reps: \(repCount)", value: $repCount, in: 3...20)
                }
                Section {
                    Button("Run Simulation") {
                        appState.simulateWearableSet(exerciseID: chosenExerciseID, reps: repCount, speedMultiplier: 2.5)
                        dismiss()
                    }
                    .foregroundStyle(MotraTheme.berry)
                }
            }
            .navigationTitle("Simulate Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
#endif
