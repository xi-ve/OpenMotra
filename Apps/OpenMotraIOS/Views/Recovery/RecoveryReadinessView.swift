import SwiftUI
import OpenMotraDomain

/// OpenMotra Muscle Recovery & Systemic Readiness view (`Workout`, `Trends`, `You`).
/// Native inline navigation bar eliminates scrolled status-bar overlap while preserving 100% of
/// Body Map, 270° Arc Gauges, HRV/RHR/Sleep metrics, deload guidance, and manual muscle override.
struct RecoveryReadinessView: View {
    @Environment(OpenMotraAppState.self) private var appState

    private enum RecoveryViewMode: String, CaseIterable, Identifiable {
        case bodyMap = "Body Map"
        case gauges = "Gauges"
        var id: String { rawValue }
    }

    private enum RecoverySortMode: String, CaseIterable, Identifiable {
        case fatigued = "Fatigued First"
        case ready = "Ready First"
        var id: String { rawValue }
    }

    @State private var mode: RecoveryViewMode = .bodyMap
    @State private var sortMode: RecoverySortMode = .fatigued
    @State private var editingMuscle: MuscleGroup?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        let map = appState.recoveryMap
        let systemic = appState.systemicReadiness(using: map)
        let bio = appState.healthKit.biometrics
        let hasBiometrics = bio.restingHeartRateBPM != nil || bio.hrvSDNNMs != nil || bio.lastNightSleepHours != nil
        let sortedMuscles = MuscleGroup.allCases.sorted {
            let a = map[$0]?.readinessPercent ?? 100
            let b = map[$1]?.readinessPercent ?? 100
            return sortMode == .fatigued ? a < b : a > b
        }

        ScrollView {
            VStack(spacing: 16) {
 // Overall Readiness card
                HStack(spacing: 16) {
                    MotraRecoveryArcGauge(
                        muscleName: "Overall",
                        percent: systemic.combinedReadinessPercent,
                        stage: systemic.stage,
                        size: 108
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Text(hasBiometrics ? "Overall Readiness" : "Muscle Readiness")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        HStack(spacing: 10) {
                            legendDot(color: MotraTheme.recoveryGreen, label: "Ready")
                            legendDot(color: MotraTheme.recoveryOrange, label: "Moderate")
                            legendDot(color: MotraTheme.recoveryRed, label: "Fatigued")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)

                        if hasBiometrics {
                            let items: [String] = [
                                bio.restingHeartRateBPM.map { "\(Int($0.rounded())) bpm RHR" },
                                bio.hrvSDNNMs.map { "\(Int($0.rounded())) ms HRV" },
                                bio.lastNightSleepHours.map { String(format: "%.1fh sleep", $0) },
                            ].compactMap { $0 }
                            Text(items.joined(separator: " • "))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .motraCard(radius: 22)

                if systemic.deloadSeverity != .none, let guidance = systemic.deloadGuidance {
                    let color = systemic.deloadSeverity == .recommended ? MotraTheme.recoveryRed : MotraTheme.recoveryOrange
                    HStack(spacing: 10) {
                        Image(systemName: systemic.deloadSeverity == .recommended ? "exclamationmark.triangle.fill" : "heart.text.square.fill")
                            .foregroundStyle(color)
                        Text(guidance)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .motraCard(radius: 18, stroke: color.opacity(0.45))
                }

                MotraCapsuleSegmentedControl(
                    options: RecoveryViewMode.allCases,
                    selection: $mode,
                    label: \.rawValue
                )

                if mode == .bodyMap {
                    AnatomicalBodyView(recovery: map) { muscle in
                        editingMuscle = muscle
                    }

                    MotraCapsuleSegmentedControl(
                        options: RecoverySortMode.allCases,
                        selection: $sortMode,
                        label: \.rawValue
                    )

                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(sortedMuscles) { muscle in
                            if let st = map[muscle] {
                                Button {
                                    editingMuscle = muscle
                                } label: {
                                    MuscleRecoveryCompactCard(status: st)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(sortedMuscles) { muscle in
                            if let st = map[muscle] {
                                Button {
                                    editingMuscle = muscle
                                } label: {
                                    MotraRecoveryArcGauge(
                                        muscleName: muscle.displayName,
                                        percent: Int(st.readinessPercent),
                                        stage: st.stage,
                                        subtitle: lastHitLabel(for: st),
                                        size: 138
                                    )
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity)
                                    .motraCard(radius: 20)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 96)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Recovery")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingMuscle) { muscle in
            MuscleOverrideSheet(muscle: muscle, current: map[muscle])
                .environment(appState)
                .presentationDetents([.height(300)])
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

private func lastHitLabel(for status: MuscleRecoveryStatus) -> String {
    guard let date = status.lastTrainedAt else { return "Fresh" }
    let cal = Calendar.current
    let startA = cal.startOfDay(for: date)
    let startB = cal.startOfDay(for: Date())
    let days = max(0, cal.dateComponents([.day], from: startA, to: startB).day ?? 0)
    if days == 0 { return "Last hit today" }
    if days == 1 { return "Last hit 1 day ago" }
    return "Last hit \(days) days ago"
}

private struct MuscleRecoveryCompactCard: View {
    let status: MuscleRecoveryStatus
    private var tint: Color { MotraTheme.stageColor(status.stage) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(status.muscle.displayName)
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .lineLimit(1)
                Spacer()
                if status.isManuallyOverridden {
                    Text("Edited")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(MotraTheme.bronze)
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("\(Int(status.readinessPercent))%")
                    .font(.title3.bold().monospacedDigit())
                    .foregroundStyle(tint)
                Spacer()
                Text(status.stage == .recovered ? "Ready" : (status.stage == .moderate ? "Moderate" : "Fatigued"))
                    .font(.caption2.bold())
                    .foregroundStyle(tint)
            }

            ProgressView(value: status.readinessPercent / 100.0)
                .tint(tint)

            Text(lastHitLabel(for: status))
                .font(.caption2)
                .foregroundStyle(MotraTheme.secondaryLabel)
                .lineLimit(1)
        }
        .padding(14)
        .motraCard(radius: 16)
    }
}

private struct MuscleOverrideSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let muscle: MuscleGroup
    let current: MuscleRecoveryStatus?

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                overrideButton(title: "Ready", color: MotraTheme.recoveryGreen, value: 100)
                overrideButton(title: "Moderate", color: MotraTheme.recoveryOrange, value: 65)
                overrideButton(title: "Fatigued", color: MotraTheme.recoveryRed, value: 25)
                if current?.isManuallyOverridden == true {
                    Button("Reset") {
                        Task {
                            await appState.setRecoveryOverride(muscle: muscle, readinessPercent: nil)
                            dismiss()
                        }
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .padding(.top, 4)
                }
                Spacer()
            }
            .padding()
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle(muscle.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func overrideButton(title: String, color: Color, value: Double) -> some View {
        Button {
            Task {
                await appState.setRecoveryOverride(muscle: muscle, readinessPercent: value)
                dismiss()
            }
        } label: {
            Text(title)
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(color.opacity(0.15), in: Capsule())
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }
}
