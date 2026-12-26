import SwiftUI
import OpenMotraDomain

/// Focused `Fitness Profile` sheet.
struct FitnessProfileSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft = UserProfile.default
    @State private var weightInputKg: Double = 78.0
    @State private var isSaving = false

    var body: some View {
        let unit = appState.preferredUnit
        let useImperial = unit == .lbs || appState.preferences.distanceUnit == .mi

        NavigationStack {
            Form {
                if appState.healthKit.isAuthorized {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(MotraTheme.heartRed)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Apple Health")
                                    .font(.subheadline.bold())
                                Text("Connected")
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(MotraTheme.green)
                        }
                    }
                }

                Section("Personal Details") {
                    TextField("Name", text: $draft.displayName)
                    Stepper(
                        "Weight: \(unit.formatted(weightInputKg))",
                        value: $weightInputKg,
                        in: 30...220,
                        step: unit.bodyWeightStepKg()
                    )
                    Stepper(
                        "Height: \(UserProfile.formattedHeight(cm: draft.heightCm, imperial: useImperial))",
                        value: $draft.heightCm,
                        in: 120...230,
                        step: useImperial ? 2.54 : 1.0
                    )
                    Stepper(
                        "Birth Year: \(String(draft.birthYear))",
                        value: Binding(
                            get: { draft.birthYear },
                            set: { year in
                                draft.birthYear = year
                                draft.maxHeartRateBPM = UserProfile.defaultMaxHeartRate(birthYear: year)
                            }
                        ),
                        in: 1940...2012,
                        step: 1
                    )
                    Stepper("Max Heart Rate: \(draft.maxHeartRateBPM) bpm", value: $draft.maxHeartRateBPM, in: 140...220, step: 1)
                    if appState.userProfile.bodyWeightHistory.count > 1,
                       let first = appState.userProfile.bodyWeightHistory.first?.weightKg {
                        let delta = weightInputKg - first
                        let sign = delta >= 0 ? "+" : ""
                        LabeledContent("Logged Entries", value: "\(appState.userProfile.bodyWeightHistory.count) (\(sign)\(unit.formatted(delta)))")
                            .font(.caption)
                    }
                }

                Section("Training Goals") {
                    Picker("Fitness Goal", selection: $draft.trainingGoal) {
                        ForEach(UserTrainingGoal.allCases) { g in
                            Text(g.displayName).tag(g)
                        }
                    }
                    Picker("Gym Experience", selection: $draft.experienceLevel) {
                        ForEach(UserExperienceLevel.allCases) { l in
                            Text(l.displayName).tag(l)
                        }
                    }
                    Stepper("Weekly Streak Goal: \(draft.weeklyWorkoutTarget)", value: $draft.weeklyWorkoutTarget, in: 1...7)
                }
            }
            .scrollContentBackground(.hidden)
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Fitness Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard !isSaving else { return }
                        isSaving = true
                        let cleaned = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.displayName = cleaned.isEmpty ? appState.userProfile.displayName : cleaned
                        appState.userProfile = draft
                        Task {
                            await appState.logBodyWeight(weightInputKg)
                            isSaving = false
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(MotraTheme.motraBlue, in: Circle())
                    }
                    .disabled(isSaving)
                }
            }
            .onAppear {
                draft = appState.userProfile
                weightInputKg = appState.userProfile.bodyWeightKg
            }
        }
    }
}
