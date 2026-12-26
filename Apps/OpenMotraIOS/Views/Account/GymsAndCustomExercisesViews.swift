import SwiftUI
import OpenMotraDomain

/// Dedicated Gyms management screen (`Account -> Dashboard -> Gyms` & `Settings -> Gyms`).
struct GymsListView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @State private var editingGym: GymProfile?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(appState.gyms) { gym in
                    let isActive = gym.id == appState.activeGymID
                    HStack(spacing: 12) {
                        Button {
                            Task { await appState.selectGym(gym) }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(MotraTheme.groupedSecondary)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: "building.2.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(gym.name)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(MotraTheme.primaryLabel)
                                        if isActive {
                                            Text("Active")
                                                .font(.caption2.bold())
                                                .foregroundStyle(MotraTheme.green)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(MotraTheme.greenSoft, in: Capsule())
                                        }
                                    }
                                    let barSummary = gym.barbellWeightKg > 0
                                        ? " • Bar \(appState.preferredUnit.formatted(gym.barbellWeightKg))"
                                        : ""
                                    Text("\(gym.availableEquipment.count) equipment\(barSummary)")
                                        .font(.caption)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            editingGym = gym
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(width: 34, height: 34)
                                .background(MotraTheme.groupedSecondary, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                    .motraCard(radius: 18)
                }

                Button {
                    editingGym = GymProfile(
                        name: "New Gym",
                        availableEquipment: [.dumbbell, .bodyweight],
                        barbellWeightKg: 20.0
                    )
                } label: {
                    Label("Create Gym", systemImage: "plus")
                        .font(.headline.bold())
                        .foregroundStyle(MotraTheme.primaryLabelInverted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(16)
            .padding(.bottom, 40)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Gyms")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingGym) { gym in
            GymEditorSheet(gym: gym)
                .environment(appState)
        }
    }
}

/// Dedicated Custom Exercises screen (`Account -> Dashboard -> Custom Exercises`).
struct CustomExercisesListView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @State private var showCreator = false
    @State private var editingExercise: ExerciseDefinition?
    @State private var inspectingExercise: ExerciseDefinition?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if appState.customExercises.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.title)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        Text("No Custom Exercises")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("Create custom movements for specialized machines or gym variations.")
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                            .multilineTextAlignment(.center)
                        Button {
                            showCreator = true
                        } label: {
                            Label("New Exercise", systemImage: "plus")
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
                    .padding(.horizontal, 24)
                    .motraCard(radius: 22)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(appState.customExercises.enumerated()), id: \.element.id) { idx, ex in
                            if idx > 0 {
                                Rectangle()
                                    .fill(MotraTheme.quaternaryLabel)
                                    .frame(height: 0.5)
                                    .padding(.leading, 72)
                            }
                            HStack(spacing: 8) {
                                Button {
                                    inspectingExercise = ex
                                } label: {
                                    HStack(spacing: 12) {
                                        ExerciseThumbnail(exercise: ex, size: 46)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ex.name)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(MotraTheme.primaryLabel)
                                            Text("\(ex.primaryMuscles.map(\.displayName).joined(separator: ", ")) • \(ex.equipment.displayName)")
                                                .font(.caption)
                                                .foregroundStyle(MotraTheme.secondaryLabel)
                                        }
                                        Spacer()
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    editingExercise = ex
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.caption.bold())
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                        .frame(width: 34, height: 34)
                                        .background(MotraTheme.groupedSecondary, in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                    .motraCard(radius: 20)
                }
            }
            .padding(16)
            .padding(.bottom, 40)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Custom Exercises")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showCreator = true
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .sheet(isPresented: $showCreator) {
            CustomExerciseCreatorSheet()
                .environment(appState)
        }
        .sheet(item: $editingExercise) { ex in
            CustomExerciseCreatorSheet(existing: ex)
                .environment(appState)
        }
        .sheet(item: $inspectingExercise) { ex in
            ExerciseDetailSheet(exercise: ex)
                .environment(appState)
        }
    }
}
