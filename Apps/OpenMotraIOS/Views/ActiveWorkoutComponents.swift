import SwiftUI
import OpenKineticCore
import OpenMotraDomain

/// Bottom-pinned Countdown Rest Timer bar synced with Apple Watch (counts down to 00:00).
struct ActiveRestProgressBar: View {
    let remainingSeconds: Int
    let totalSeconds: Int
    let onAdjust: (Int) -> Void
    let onSkip: () -> Void

    var body: some View {
        let total = max(1, max(totalSeconds, remainingSeconds))
        let rem = max(0, remainingSeconds)
        let progress = min(1.0, max(0.02, Double(rem) / Double(total)))

        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(String(format: "%02d:%02d", rem / 60, rem % 60))
                    .font(.headline.bold().monospacedDigit())
                    .foregroundStyle(MotraTheme.restOrange)

                Spacer()

                Button {
                    onAdjust(15)
                } label: {
                    Text("+15s")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(MotraTheme.groupedSecondary, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    onSkip()
                } label: {
                    Text("Skip")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(MotraTheme.groupedSecondary, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(MotraTheme.restOrangeSoft)
                    Capsule()
                        .fill(MotraTheme.restOrange)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .motraCard(radius: 18)
    }
}

/// Compact, clean auto-detected set confirmation card (no heavy purple wall).
struct ActiveDetectedSetBanner: View {
    @Environment(OpenMotraAppState.self) private var appState
    let detection: CompletedSetDetection
    @Binding var confirmExerciseID: String
    @Binding var confirmWeightKg: Double
    @Binding var confirmReps: Int
    let onSelectExercise: (String) -> Void
    @State private var showExercisePicker = false

    var body: some View {
        let unit = appState.preferredUnit
        let selectedDef = appState.catalog.exercise(id: confirmExerciseID)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                MotraWaveIcon(color: MotraTheme.motraBlue, height: 12)
                Text("Detected Set")
                    .font(.caption.bold())
                    .foregroundStyle(MotraTheme.motraBlue)
                Spacer()
                if let vbt = detection.velocityMetrics {
                    Text(vbt.compactBadgeText)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .lineLimit(1)
                }
                Button {
                    appState.dismissDetectedSet()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .frame(width: 24, height: 24)
                        .background(MotraTheme.groupedSecondary, in: Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    showExercisePicker = true
                } label: {
                    HStack(spacing: 4) {
                        Text(selectedDef?.name ?? confirmExerciseID)
                            .font(.subheadline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MotraTheme.tertiaryLabel)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        confirmReps = max(1, confirmReps - 1)
                    } label: {
                        Image(systemName: "minus").font(.caption2.bold()).frame(width: 24, height: 24).background(MotraTheme.groupedSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text("\(confirmReps)r")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Button {
                        confirmReps = min(100, confirmReps + 1)
                    } label: {
                        Image(systemName: "plus").font(.caption2.bold()).frame(width: 24, height: 24).background(MotraTheme.groupedSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    Button {
                        confirmWeightKg = unit.stepWeightKg(from: confirmWeightKg, deltaSteps: -1, equipment: selectedDef?.equipment)
                    } label: {
                        Image(systemName: "minus").font(.caption2.bold()).frame(width: 24, height: 24).background(MotraTheme.groupedSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text(unit.formatted(confirmWeightKg))
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Button {
                        confirmWeightKg = unit.stepWeightKg(from: confirmWeightKg, deltaSteps: 1, equipment: selectedDef?.equipment)
                    } label: {
                        Image(systemName: "plus").font(.caption2.bold()).frame(width: 24, height: 24).background(MotraTheme.groupedSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if detection.topPredictions.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(detection.topPredictions.prefix(3))) { pred in
                            let label = appState.catalog.exercise(id: pred.exerciseID)?.name ?? pred.exerciseID
                            let isSelected = confirmExerciseID == pred.exerciseID
                            Button {
                                onSelectExercise(pred.exerciseID)
                            } label: {
                                Text(label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(isSelected ? MotraTheme.motraBlue : MotraTheme.groupedSecondary, in: Capsule())
                                    .foregroundStyle(isSelected ? .white : MotraTheme.primaryLabel)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Button {
                appState.confirmDetectedSet(
                    exerciseID: confirmExerciseID,
                    weightKg: confirmWeightKg,
                    reps: confirmReps
                )
            } label: {
                Text("Log Set")
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.primaryLabelInverted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .motraCard(radius: 18)
        .sheet(isPresented: $showExercisePicker) {
            ExercisePickerSheet(singleSelect: true) { picked in
                if let first = picked.first {
                    onSelectExercise(first.id)
                }
            }
            .environment(appState)
        }
    }
}

/// Bottom dock with Suggest and Add Exercise controls.
struct ActiveWorkoutBottomDock: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Binding var showSuggestCard: Bool
    @Binding var suggestOffset: Int
    let onAddExercise: () -> Void

    var body: some View {
        let activeSuggestion: ExerciseSuggestion? = {
            guard showSuggestCard else { return nil }
            let excluded = Set((appState.activeWorkout?.exercises ?? []).map(\.exerciseID))
            return AdaptiveWorkoutPlanner.suggestNextExercise(
                excluding: excluded,
                recovery: appState.recoveryMap,
                gym: appState.activeGym,
                history: appState.sessions,
                catalog: appState.catalog,
                offset: suggestOffset
            )
        }()

        VStack(spacing: 10) {
            if let sug = activeSuggestion {
                HStack(spacing: 10) {
                        MotraKineticMark(color: .white, lineWidth: 2.0)
                            .frame(width: 28, height: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(sug.exercise.name)
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.accentInk)
                                .lineLimit(1)
                            Text(sug.reason)
                                .font(.caption2)
                                .foregroundStyle(MotraTheme.accentInk.opacity(0.80))
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            withAnimation(.spring(duration: 0.22)) { suggestOffset += 1 }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption.bold())
                                .foregroundStyle(MotraTheme.accentInk)
                                .frame(width: 28, height: 28)
                                .background(MotraTheme.accentInk.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            appState.addExerciseToActiveWorkout(sug.exercise)
                            withAnimation { showSuggestCard = false }
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.bold())
                                .foregroundStyle(MotraTheme.accent)
                                .frame(width: 32, height: 32)
                                .background(MotraTheme.accentInk, in: Circle())
                        }
                        .buttonStyle(.plain)

                    Button {
                        withAnimation { showSuggestCard = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundStyle(MotraTheme.accentInk.opacity(0.8))
                            .frame(width: 28, height: 28)
                            .background(MotraTheme.accentInk.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.spring(duration: 0.25)) { showSuggestCard = true }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.caption.bold())
                            Text("Suggest")
                                .font(.subheadline.bold())
                        }
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .padding(.horizontal, 22)
                        .frame(height: 46)
                        .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(MotraTheme.cardHairline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: onAddExercise) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                            Text("Add Exercise")
                                .font(.subheadline.bold())
                        }
                        .foregroundStyle(MotraTheme.accentInk)
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                        .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if appState.restTimerRemaining > 0 {
                ActiveRestProgressBar(
                    remainingSeconds: appState.restTimerRemaining,
                    totalSeconds: appState.restTimerTotalSeconds,
                    onAdjust: { appState.adjustRestTimer(by: $0) },
                    onSkip: { appState.stopRestTimer() }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(
            MotraTheme.primaryBackground
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(MotraTheme.quaternaryLabel)
                        .frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .bottom)
        )
    }
}
