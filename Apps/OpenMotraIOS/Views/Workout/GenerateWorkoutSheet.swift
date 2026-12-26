import SwiftUI
import OpenMotraDomain

/// OpenMotra `Generate Workout` sheet:
/// Optional calibration banner, grouped Equipment/Duration/Split/Progression card,
/// expandable Advanced Settings, live generated exercise preview, and sticky Berry CTA.
struct GenerateWorkoutSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var showAdvanced = false
    @State private var hasGenerated = false
    @State private var savedAsTemplate = false
    @State private var inspectingExercise: ExerciseDefinition?

    private let durationChoices = [20, 30, 45, 60, 75]

    var body: some View {
        let suggested = appState.suggestedWorkout

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if appState.sessions.count < 5 {
                        calibrationBanner(completed: appState.sessions.count)
                    }

 // Primary grouped parameters card
                    VStack(spacing: 0) {
                        parameterRow(title: "Available Equipment") {
                            Menu {
                                ForEach(appState.gyms) { gym in
                                    Button {
                                        savedAsTemplate = false
                                        Task { await appState.selectGym(gym) }
                                    } label: {
                                        Label(gym.name, systemImage: gym.id == appState.activeGymID ? "checkmark" : "building.2")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(appState.activeGym.name)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                                .font(.subheadline)
                            }
                        }

                        rowDivider

                        parameterRow(title: "Duration") {
                            Menu {
                                ForEach(durationChoices, id: \.self) { mins in
                                    Button("\(mins) min") {
                                        appState.targetDurationMinutes = mins
                                        savedAsTemplate = false
                                    }
                                }
                            } label: {
                                Text("\(appState.targetDurationMinutes)m")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(MotraTheme.groupedSecondary, in: Capsule())
                            }
                        }

                        rowDivider

                        parameterRow(title: "Focus") {
                            Menu {
                                ForEach(TrainingSplitGoal.allCases) { goal in
                                    Button {
                                        appState.selectedGoal = goal
                                        savedAsTemplate = false
                                    } label: {
                                        Label(goal.displayName, systemImage: goal == appState.selectedGoal ? "checkmark" : "scope")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(appState.selectedGoal.displayName)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                                .font(.subheadline)
                            }
                        }

                        rowDivider

                        parameterRow(title: "Progression") {
                            Menu {
                                ForEach(ProgressionStyle.allCases) { style in
                                    Button {
                                        appState.preferences.progressionStyle = style
                                        savedAsTemplate = false
                                        Task { await appState.persist() }
                                    } label: {
                                        Label(style.displayName, systemImage: style == appState.preferences.progressionStyle ? "checkmark" : "chart.line.uptrend.xyaxis")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(appState.preferences.progressionStyle.displayName)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                    .motraCard(radius: 20)

 // Advanced Settings disclosure card
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                showAdvanced.toggle()
                            }
                        } label: {
                            HStack {
                                Text("Advanced Settings")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MotraTheme.tertiaryLabel)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if showAdvanced {
                            rowDivider
                            Toggle("Include Warm-Up Sets", isOn: appState.preferenceBinding(\.autoWarmupSets))
                                .tint(MotraTheme.green)
                                .font(.subheadline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            rowDivider
                            Toggle("Smart Weights", isOn: appState.preferenceBinding(\.smartWeightsEnabled))
                                .tint(MotraTheme.green)
                                .font(.subheadline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                        }
                    }
                    .motraCard(radius: 20)

 // Generated Preview Plan
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggested.name)
                                    .font(.headline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Text(suggested.focusSummary)
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            Spacer()
                            Button {
                                withAnimation(.spring(duration: 0.25)) {
                                    appState.regenerateAdaptiveSeed()
                                    savedAsTemplate = false
                                }
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .frame(width: 34, height: 34)
                                    .background(MotraTheme.groupedSecondary, in: Circle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard !savedAsTemplate else { return }
                                let snapshot = suggested
                                Task {
                                    await appState.saveTemplate(snapshot)
                                    savedAsTemplate = true
                                }
                            } label: {
                                Image(systemName: savedAsTemplate ? "checkmark" : "bookmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(savedAsTemplate ? MotraTheme.green : MotraTheme.primaryLabel)
                                    .frame(width: 34, height: 34)
                                    .background(MotraTheme.groupedSecondary, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(savedAsTemplate)
                        }
                        .padding(.horizontal, 2)

                        VStack(spacing: 0) {
                            ForEach(Array(suggested.exercises.enumerated()), id: \.element.exerciseID) { idx, item in
                                let def = appState.catalog.exercise(id: item.exerciseID)
                                if idx > 0 { rowDivider }
                                Button {
                                    inspectingExercise = appState.exerciseOrFallback(id: item.exerciseID, name: item.exerciseName)
                                } label: {
                                    HStack(spacing: 12) {
                                        ExerciseThumbnail(exercise: def, size: 44)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.exerciseName)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(MotraTheme.primaryLabel)
                                                .lineLimit(1)
                                            let wt = formatWeight(item.suggestedWeightKg ?? 0, def: def)
                                            Text("\(item.targetSets) Sets • \(item.targetRepMin)–\(item.targetRepMax) Reps • \(wt)")
                                                .font(.caption)
                                                .foregroundStyle(MotraTheme.secondaryLabel)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(MotraTheme.tertiaryLabel)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .motraCard(radius: 20)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 124)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Generate Workout")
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
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        Button {
                            withAnimation(.spring(duration: 0.25)) {
                                appState.regenerateAdaptiveSeed()
                                hasGenerated = true
                                savedAsTemplate = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.bold))
                                Text(hasGenerated ? "Regenerate" : "Generate")
                                    .font(.headline.bold())
                            }
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            let plan = appState.suggestedWorkout
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                appState.requestStartWorkout(from: plan)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.caption.bold())
                                Text("Start")
                                    .font(.headline.bold())
                            }
                            .foregroundStyle(MotraTheme.accentInk)
                            .padding(.horizontal, 26)
                            .frame(height: 50)
                            .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)
                .background(MotraTheme.primaryBackground.opacity(0.94))
            }
            .sheet(item: $inspectingExercise) { ex in
                ExerciseDetailSheet(exercise: ex)
                    .environment(appState)
            }
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(MotraTheme.quaternaryLabel)
            .frame(height: 0.5)
            .padding(.leading, 16)
    }

    private func parameterRow<Trailing: View>(title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MotraTheme.primaryLabel)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func calibrationBanner(completed: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Using Default Weights")
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.berry)
                Text("Log 5 workouts to calibrate smart weights.")
                    .font(.caption)
                    .foregroundStyle(MotraTheme.secondaryLabel)
            }
            Spacer()
            ZStack {
                Circle()
                    .stroke(MotraTheme.berry.opacity(0.22), lineWidth: 4)
                    .frame(width: 40, height: 40)
                Circle()
                    .trim(from: 0, to: min(1.0, Double(completed) / 5.0))
                    .stroke(MotraTheme.berry, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 40, height: 40)
                Text("\(completed)/5")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(MotraTheme.berry)
            }
        }
        .padding(14)
        .background(MotraTheme.berrySoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func formatWeight(_ kg: Double, def: ExerciseDefinition?) -> String {
        guard kg > 0.001 else { return "BW" }
        let formatted = appState.preferredUnit.formatted(kg)
        if def?.equipment == .dumbbell && appState.preferences.dumbbellDisplayMode == .perHand {
            return "\(formatted) ×2"
        }
        return formatted
    }
}
