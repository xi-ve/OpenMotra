import SwiftUI
import OpenMotraDomain

/// OpenMotra Feed workout card:
/// Optional warm bronze PR strip, clean workout header + `...` menu, bold wrapping title,
/// hairline-divided 3-col (`Duration | Volume | Calories`, label ABOVE value), and
/// generous inset monochrome front+rear muscle map with `Primary`/`Secondary` pills.
struct WorkoutFeedCard: View {
    @Environment(OpenMotraAppState.self) private var appState
    let session: WorkoutSession
    var prBannerText: String? = nil
    var compact: Bool = false
    let onTap: () -> Void
    @State private var showDeleteConfirm = false
    @State private var savedAsTemplate = false

    var body: some View {
        let dbMode = appState.preferences.dumbbellDisplayMode
        let vol = session.completedEffectiveVolumeKg(dumbbellMode: dbMode, catalog: appState.catalog)
        let muscleSummary = WorkoutMuscleSummary(session: session, catalog: appState.catalog)

        VStack(alignment: .leading, spacing: 14) {
            if let prBannerText {
                Button(action: onTap) {
                    HStack(spacing: 8) {
                        Image(systemName: "trophy.fill")
                            .font(.caption.bold())
                            .foregroundStyle(MotraTheme.bronze)
                        Text(prBannerText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MotraTheme.bronze)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MotraTheme.bronzeSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

 // Clean local history header: date/time + RPE badge + trailing `...` menu (no fake social author header)
            HStack(alignment: .center, spacing: 8) {
                Button(action: onTap) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(formattedDateLine(for: session))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(MotraTheme.secondaryLabel)

                        Spacer(minLength: 4)

                        if let rpe = session.perceivedExertion {
                            Text("RPE \(rpe)")
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(MotraTheme.groupedSecondary, in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    if !session.isCardioOnly {
                        Button {
                            appState.repeatWorkout(session)
                        } label: {
                            Label("Repeat Workout", systemImage: "arrow.counterclockwise")
                        }
                        Button {
                            guard !savedAsTemplate else { return }
                            Task {
                                await appState.saveSessionAsTemplate(session)
                                savedAsTemplate = true
                            }
                        } label: {
                            Label(savedAsTemplate ? "Saved as Template" : "Save as Template", systemImage: savedAsTemplate ? "checkmark" : "bookmark")
                        }
                        .disabled(savedAsTemplate)
                        Divider()
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete Workout", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
            }

 // Tap-through main content
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(session.title)
                        .font(.title3.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)

 // Hairline-divided 3-col metrics (Label above value)
                    HStack(spacing: 0) {
                        feedMetric("Duration", formattedDuration(session))
                            .frame(maxWidth: .infinity, alignment: .leading)

                        verticalDivider

                        if session.isCardioOnly {
                            let hrText = session.averageHeartRateBPM
                                .flatMap { $0.isFinite && $0 > 0 ? MotraTheme.formatRoundedCount($0) : nil }
                                .map { "\($0) bpm" } ?? "-"
                            feedMetric("Avg HR", hrText)
                                .padding(.leading, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            feedMetric("Volume", appState.preferredUnit.formatted(vol))
                                .padding(.leading, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        verticalDivider

                        let calText = session.activeCalories
                            .flatMap(MotraTheme.formatRoundedCount)
                            .map { "\($0) kcal" } ?? "-"
                        feedMetric("Calories", calText)
                            .padding(.leading, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

 // Generous inset monochrome muscle map card
                    if !muscleSummary.isEmpty {
                        MuscleDetailsCard(
                            summary: muscleSummary,
                            isInset: true,
                            figureHeight: compact ? 158 : 204
                        )
                    } else if let zones = session.heartRateZones, zones.hasData {
                        HeartRateZoneMiniBar(zones: zones)
                    }

                    if !compact && !session.photoFilenames.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(session.photoFilenames.prefix(4), id: \.self) { name in
                                WorkoutPhotoThumbnail(filename: name, size: 72, cornerRadius: 12)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .motraCard(radius: 22)
        .alert("Delete Workout?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { await appState.deleteSession(id: session.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This workout will be permanently removed.")
        }
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(MotraTheme.quaternaryLabel)
            .frame(width: 0.75, height: 30)
    }

    private func feedMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryLabel)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func formattedDateLine(for session: WorkoutSession) -> String {
        let cal = Calendar.current
        let timeStr = session.startedAt.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(session.startedAt) {
            return "Today at \(timeStr)"
        } else if cal.isDateInYesterday(session.startedAt) {
            return "Yesterday at \(timeStr)"
        }
        let datePart = session.startedAt.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(datePart) at \(timeStr)"
    }

    private func formattedDuration(_ session: WorkoutSession) -> String {
        guard let secs = session.completedDurationSeconds else { return "-" }
        return MotraTheme.formatDurationDetailed(secs)
    }
}
