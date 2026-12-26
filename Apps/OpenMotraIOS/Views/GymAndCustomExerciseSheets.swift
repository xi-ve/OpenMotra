import SwiftUI
import OpenMotraDomain

struct CustomExerciseCreatorSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var existing: ExerciseDefinition? = nil
    @State private var name = ""
    @State private var primaryMuscle: MuscleGroup = .chest
    @State private var equipment: EquipmentType = .machine
    @State private var isUnilateral = false
    @State private var showDeleteConfirm = false

    private static func inferredPattern(for muscle: MuscleGroup, equipment: EquipmentType) -> MovementPattern {
        switch muscle {
        case .chest: return .horizontalPush
        case .frontDelts: return .verticalPush
        case .sideDelts, .rearDelts: return .lateralRaise
        case .lats: return .verticalPull
        case .upperBack: return .horizontalPull
        case .biceps, .forearms: return .isolationCurl
        case .triceps, .calves: return .isolationExtension
        case .quads: return .squat
        case .hamstrings, .glutes: return .hinge
        case .core: return .core
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    Picker("Primary Muscle", selection: $primaryMuscle) {
                        ForEach(MuscleGroup.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Picker("Equipment", selection: $equipment) {
                        ForEach(EquipmentType.allCases) { eq in
                            Text(eq.displayName).tag(eq)
                        }
                    }
                    Toggle("Unilateral", isOn: $isUnilateral)
                        .tint(MotraTheme.green)
                }

                if existing != nil {
                    Section {
                        Button("Delete Exercise", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Exercise" : "Edit Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return }
                        let def = ExerciseDefinition(
                            id: existing?.id ?? ExerciseCatalog.slugify(cleaned),
                            name: cleaned,
                            primaryMuscles: [primaryMuscle],
                            equipment: equipment,
                            movementPattern: Self.inferredPattern(for: primaryMuscle, equipment: equipment),
                            isUnilateral: isUnilateral,
                            isBodyweight: equipment == .bodyweight,
                            supportsAutoDetect: true
                        )
                        Task {
                            await appState.createCustomExercise(def)
                            dismiss()
                        }
                    }
                    .fontWeight(.bold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    primaryMuscle = existing.primaryMuscles.first ?? .chest
                    equipment = existing.equipment
                    isUnilateral = existing.isUnilateral
                }
            }
            .alert("Delete Exercise?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) {
                    if let existing {
                        Task {
                            await appState.deleteCustomExercise(id: existing.id)
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This custom exercise will be removed from your library.")
            }
        }
    }
}

struct GymEditorSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State var gym: GymProfile
    @State private var showDeleteConfirm = false

    private var existsInStore: Bool {
        appState.gyms.contains(where: { $0.id == gym.id })
    }

    var body: some View {
        let unit = appState.preferredUnit
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Name", text: $gym.name)
                    Stepper(
                        "Barbell: \(unit.formatted(gym.barbellWeightKg))",
                        value: $gym.barbellWeightKg,
                        in: 0...30,
                        step: unit == .kg ? 2.5 : unit.toKilograms(5.0)
                    )
                }

                Section("Increments") {
                    ForEach([EquipmentType.barbell, .dumbbell, .machine, .cable, .smithMachine]) { eq in
                        let val = Binding<Double>(
                            get: { gym.customIncrementsKg[eq] ?? eq.defaultIncrementKg },
                            set: { gym.customIncrementsKg[eq] = $0 }
                        )
                        Stepper(
                            "\(eq.displayName): +\(unit.formatted(val.wrappedValue))",
                            value: val,
                            in: 0.5...10.0,
                            step: 0.5
                        )
                        .font(.subheadline)
                    }
                }

                Section("Equipment") {
                    ForEach(EquipmentType.allCases) { eq in
                        Toggle(
                            eq.displayName,
                            isOn: Binding(
                                get: { gym.availableEquipment.contains(eq) },
                                set: { enabled in
                                    if enabled {
                                        gym.availableEquipment.insert(eq)
                                    } else {
                                        gym.availableEquipment.remove(eq)
                                    }
                                }
                            )
                        )
                        .tint(MotraTheme.green)
                    }
                }

                if existsInStore && appState.gyms.count > 1 {
                    Section {
                        Button("Delete Gym", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    }
                }
            }
            .navigationTitle(existsInStore ? "Edit Gym" : "New Gym")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleaned = gym.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return }
                        var updated = gym
                        updated.name = cleaned
                        Task {
                            await appState.saveGym(updated)
                            dismiss()
                        }
                    }
                    .fontWeight(.bold)
                    .disabled(gym.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Delete Gym?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) {
                    Task {
                        await appState.deleteGym(id: gym.id)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("“\(gym.name)” will be removed.")
            }
        }
    }
}
