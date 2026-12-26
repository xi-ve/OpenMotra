import SwiftUI
import OpenMotraDomain

/// Exercise Detail sheet with About / Muscles / Calibrations segments,
/// metadata card, Equipment & Instructions, and sticky Trends CTA.
struct ExerciseDetailSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let exercise: ExerciseDefinition

    private enum DetailSegment: String, CaseIterable, Identifiable {
        case about = "About"
        case muscles = "Muscles"
        case calibrations = "Calibrations"
        var id: String { rawValue }
    }

    @State private var selectedSegment: DetailSegment = .about
    @State private var showTrendsSheet = false

    var body: some View {
        let _ = appState.calibrationRevision
        let isBookmarked = appState.bookmarkedExerciseIDs.contains(exercise.id)
        let calCount = appState.kineticProfile.calibrationCount(for: exercise.id)
        let cues = appState.catalog.instructions(for: exercise)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(exercise.name)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)

                    MotraCapsuleSegmentedControl(
                        options: DetailSegment.allCases,
                        selection: $selectedSegment,
                        label: \.rawValue
                    )

                    switch selectedSegment {
                    case .about:
                        aboutContent(cues: cues, calCount: calCount)
                    case .muscles:
                        MuscleDetailsCard(summary: WorkoutMuscleSummary(exercise: exercise))
                    case .calibrations:
                        calibrationsContent(calCount: calCount)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    showTrendsSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chart.bar.fill")
                            .font(.subheadline.bold())
                        Text("Trends")
                            .font(.headline.bold())
                    }
                    .foregroundStyle(MotraTheme.primaryLabelInverted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)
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
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await appState.toggleBookmark(exerciseID: exercise.id) }
                    } label: {
                        Image(systemName: isBookmarked ? "star.fill" : "star")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isBookmarked ? MotraTheme.accent : MotraTheme.primaryLabel)
                    }
                }
            }
            .sheet(isPresented: $showTrendsSheet) {
                ExerciseTrendsSheet(exercise: exercise)
                    .environment(appState)
            }
            #if DEBUG
            .task {
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--open-exercise-trends") && !showTrendsSheet {
                    showTrendsSheet = true
                }
                if args.contains("--open-exercise-muscles") {
                    selectedSegment = .muscles
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func aboutContent(cues: [String], calCount: Int) -> some View {
        let muscleSummary = WorkoutMuscleSummary(exercise: exercise)
        let pr1RM = appState.allExercisePRs.first(where: { $0.exerciseID == exercise.id })?.best1RMKg

 // Compact Front/Rear Exact Anatomical Diagram + Primary Muscles + Est. 1RM
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 8) {
                AnatomicalFigureCanvas(
                    isFront: true,
                    mode: .highlight(primary: muscleSummary.primary, secondary: muscleSummary.secondary)
                )
                .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
                .frame(height: 152)

                AnatomicalFigureCanvas(
                    isFront: false,
                    mode: .highlight(primary: muscleSummary.primary, secondary: muscleSummary.secondary)
                )
                .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
                .frame(height: 152)
            }

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Primary")
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                    Text(muscleSummary.primaryLabels.joined(separator: ", "))
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let pr1RM, pr1RM > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Est. 1RM")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        Text(appState.preferredUnit.formatted(pr1RM))
                            .font(.title3.bold().monospacedDigit())
                            .foregroundStyle(MotraTheme.accent)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .motraCard(radius: 18)

 // 2-Column Metadata Card: Auto-Detected (motraBlue) | Calibrated (accent)
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                MotraWaveIcon(
                    color: exercise.supportsAutoDetect ? MotraTheme.motraBlue : MotraTheme.secondaryLabel,
                    height: 22
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise.supportsAutoDetect ? "Auto-Detected" : "Manual")
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Text("Exercise Type")
                        .font(.caption2)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(MotraTheme.quaternaryLabel)
                .frame(width: 0.75, height: 34)

            HStack(spacing: 10) {
                Image(systemName: calCount > 0 ? "checkmark.seal.fill" : "gauge.with.dots.needle.33percent")
                    .font(.title3)
                    .foregroundStyle(MotraTheme.bronze)
                VStack(alignment: .leading, spacing: 2) {
                    Text(calCount > 0 ? "Calibrated" : "Calibration")
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Text(calCount == 1 ? "1 Set" : "\(calCount) Sets")
                        .font(.caption2)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .motraCard(radius: 18)

 // Equipment row
        VStack(alignment: .leading, spacing: 8) {
            Text("Equipment")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)
            HStack(spacing: 10) {
                ExerciseThumbnail(exercise: exercise, size: 38)
                Text(exercise.equipment.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
            }
            .padding(12)
            .motraCard(radius: 16)
        }

 // Instructions
        VStack(alignment: .leading, spacing: 8) {
            Text("Instructions")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(cues.enumerated()), id: \.offset) { idx, cue in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(idx + 1).")
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(MotraTheme.accent)
                        Text(cue)
                            .font(.subheadline)
                            .foregroundStyle(MotraTheme.primaryLabel.opacity(0.9))
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .motraCard(radius: 18)
        }
    }

    private func calibrationsContent(calCount: Int) -> some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                HStack {
                    Text("Sets Recorded")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Spacer()
                    Text("\(calCount)")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
                .padding(16)

                Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)

                HStack {
                    Text("Equipment")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Spacer()
                    Text(exercise.equipment.displayName)
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
                .padding(16)
            }
            .motraCard(radius: 20)

            if calCount > 0 {
                Button(role: .destructive) {
                    appState.resetCalibration(for: exercise.id)
                } label: {
                    Text("Reset Calibration")
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.heartRed)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(MotraTheme.heartRed.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
