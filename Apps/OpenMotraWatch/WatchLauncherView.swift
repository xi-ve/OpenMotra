import SwiftUI
import OpenMotraDomain

/// OpenMotra Watch Home / Launcher combining:
/// - Weekly Bronze Bar Chart
/// - Synced Total Weight / Volume summary (This Week & Lifetime)
/// - Quick Start (`Empty Workout`), synced Templates with preview, and Watch Settings
struct WatchLauncherView: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @State private var previewTemplate: WorkoutTemplate?
    @State private var showWatchSettings = false

    private let dayLetters = ["M", "T", "W", "T", "F", "S", "S"]

    private var todayMonIndex: Int {
        let weekday = Calendar(identifier: .iso8601).component(.weekday, from: Date())
        return (weekday + 5) % 7
    }

    var body: some View {
        let stats = manager.weeklyStats

        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
 // Action-First Primary Quick Start (Top Synced Template or Empty Workout)
                    if let firstTemplate = manager.syncedTemplates.first {
                        Button {
                            manager.startWorkout(template: firstTemplate)
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(WatchMotraPalette.accent)
                                        .frame(width: 34, height: 34)
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(WatchMotraPalette.accentInk)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(firstTemplate.name)
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text("\(firstTemplate.exercises.count) exercises")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(WatchMotraPalette.subtleInk)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                WatchMotraPalette.plumCardGradient,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            manager.startWorkout(template: nil)
                        } label: {
                            Text("Empty Workout")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    WatchMotraPalette.darkSurface,
                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            manager.startWorkout(template: nil)
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(WatchMotraPalette.accent)
                                        .frame(width: 34, height: 34)
                                    WatchMotraWave(color: WatchMotraPalette.accentInk, height: 15)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Empty Workout")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(.white)
                                    Text(manager.autoDetectionMode.displayName)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(WatchMotraPalette.subtleInk)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                WatchMotraPalette.plumCardGradient,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }

 // Weekly Progress & Total Weight Card
                    weeklyProgressAndTotalWeightCard(stats: stats)

 // Synced Templates Section
                    HStack {
                        Text("Templates")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(WatchMotraPalette.subtleInk)
                        Spacer()
                        Button {
                            manager.requestImmediatePhoneSync(forceTemplates: true)
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(manager.isPhoneReachable ? WatchMotraPalette.green : WatchMotraPalette.subtleInk)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 2)

                    if manager.syncedTemplates.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("No Templates")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("View templates on OpenMotra iPhone")
                                .font(.system(size: 11))
                                .foregroundStyle(WatchMotraPalette.subtleInk)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            WatchMotraPalette.darkSurface,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    } else {
                        ForEach(manager.syncedTemplates) { template in
                            Button {
                                previewTemplate = template
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(template.name)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        let n = template.exercises.count
                                        Text(n == 1 ? "1 exercise" : "\(n) exercises")
                                            .font(.system(size: 11))
                                            .foregroundStyle(WatchMotraPalette.subtleInk)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(WatchMotraPalette.subtleInk)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    WatchMotraPalette.darkSurface,
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

 // Compact Settings Pill
                    Button {
                        showWatchSettings = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Settings")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            WatchMotraPalette.darkSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 10)
            }
            .navigationTitle("OpenMotra")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $previewTemplate) { template in
                WatchTemplatePreviewSheet(template: template)
                    .environment(manager)
            }
            .sheet(isPresented: $showWatchSettings) {
                WatchInWorkoutSettingsSheet(showWaterLock: false)
                    .environment(manager)
            }
        }
    }

    private func weeklyProgressAndTotalWeightCard(stats: WatchWeeklyStatsSnapshot) -> some View {
        let maxDaily = max(1.0, stats.dailyVolumeKg.max() ?? 1.0)
        let todayIdx = todayMonIndex
        let wkLabel = stats.workoutsThisWeek == 1 ? "1 WORKOUT" : "\(stats.workoutsThisWeek) WORKOUTS"

        return VStack(alignment: .leading, spacing: 7) {
 // Header: `4 WORKOUTS THIS WEEK`
            HStack(spacing: 4) {
                Text(wkLabel)
                    .foregroundStyle(WatchMotraPalette.bronze)
                Text("THIS WEEK")
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)

 // 7-day bronze bar chart with subtle vertical column dividers
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<7, id: \.self) { idx in
                    let vol = idx < stats.dailyVolumeKg.count ? stats.dailyVolumeKg[idx] : 0
                    let hasBar = vol > 0
                    let frac = hasBar ? max(0.32, min(1.0, vol / maxDaily)) : 0

                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            Color.clear.frame(height: 36)
                            if hasBar {
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .fill(WatchMotraPalette.bronze)
                                    .frame(width: 12, height: max(12, CGFloat(frac) * 34))
                            } else {
                                Capsule()
                                    .fill(Color.white.opacity(0.24))
                                    .frame(width: 10, height: 2)
                            }
                        }
                        Text(dayLetters[idx])
                            .font(.system(size: 9.5, weight: idx == todayIdx ? .bold : .medium))
                            .foregroundStyle(idx == todayIdx ? .white : WatchMotraPalette.subtleInk)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) {
                        if idx < 6 {
                            Rectangle()
                                .fill(Color.white.opacity(0.14))
                                .frame(width: 0.6)
                                .padding(.bottom, 12)
                        }
                    }
                }
            }

 // Total Weight Lifted readout (This Week & Lifetime)
            if stats.weeklyVolumeKg > 0 || stats.lifetimeVolumeKg > 0 {
                Divider().overlay(Color.white.opacity(0.12))
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("WEEK WEIGHT")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(WatchMotraPalette.subtleInk)
                        Text(formatCompactWeight(stats.weeklyVolumeKg))
                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("TOTAL WEIGHT")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(WatchMotraPalette.subtleInk)
                        Text(formatCompactWeight(stats.lifetimeVolumeKg))
                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(WatchMotraPalette.bronze)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WatchMotraPalette.darkSurface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func formatCompactWeight(_ kg: Double) -> String {
        let converted = manager.weightUnit.fromKilograms(max(0, kg))
        let suffix = manager.weightUnit.label
        if converted >= 1_000_000 {
            return String(format: "%.1fM %@", converted / 1_000_000, suffix)
        }
        if converted >= 10_000 {
            return String(format: "%.1fk %@", converted / 1_000, suffix)
        }
        return "\(Int(converted.rounded()).formatted(.number.locale(Locale(identifier: "en_US")))) \(suffix)"
    }
}

private struct WatchTemplatePreviewSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    let template: WorkoutTemplate

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        dismiss()
                        manager.startWorkout(template: template)
                    } label: {
                        Label("Start Workout", systemImage: "play.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(WatchMotraPalette.accentInk)
                            .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(WatchMotraPalette.accent)
                    )
                }

                Section("Exercises (\(template.exercises.count))") {
                    ForEach(template.exercises) { ex in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ex.exerciseName)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(2)
                            Text("\(ex.targetSets) × \(ex.targetRepMin)–\(ex.targetRepMax) reps")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(template.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
