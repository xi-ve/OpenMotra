import SwiftUI
import OpenMotraDomain

/// Tab 1 (`Workout`) in Kinetic Slate Near-40 Craft:
/// Action-first highest-readiness split hero card, secondary Empty Workout + Generate row,
/// My Week card, Muscle Recovery summary, and My Templates with preview + 1-tap play.
struct WorkoutTabView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Binding var showGenerateSheet: Bool

    @State private var editingTemplate: WorkoutTemplate?
    @State private var previewingTemplate: WorkoutTemplate?
    @State private var showCalendarDestination = false
    @State private var showTemplatesDestination = false
    @State private var showRecoveryDestination = false

    var body: some View {
        let recoveryMap = appState.recoveryMap
        let readinessByID = Dictionary(uniqueKeysWithValues: appState.templates.map {
            ($0.id, AdaptiveWorkoutPlanner.templateReadinessPercent(for: $0, recovery: recoveryMap, catalog: appState.catalog))
        })
        let topReadyTemplate = appState.templates.max {
            (readinessByID[$0.id] ?? 0) < (readinessByID[$1.id] ?? 0)
        }

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
 // Action-first Highest-Readiness Hero Card
                    if let best = topReadyTemplate {
                        let bestPct = readinessByID[best.id] ?? 100
                        readyHeroCard(template: best, readinessPercent: bestPct)
                    }

 // Secondary 2-Col Actions: Empty Workout + Generate
                    HStack(spacing: 10) {
                        Button {
                            appState.requestStartWorkout(from: nil)
                        } label: {
                            Text("Empty Workout")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(MotraTheme.cardHairline, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            showGenerateSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.subheadline.weight(.semibold))
                                Text("Generate")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(MotraTheme.cardHairline, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }

 // Live Apple Watch Session Card
                    if case .liveWorkout(let liveWatch) = appState.watchSync.linkState,
                       appState.activeWorkout == nil {
                        Button {
                            appState.attachToLiveWatchWorkout()
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(MotraTheme.motraBlueSoft)
                                        .frame(width: 40, height: 40)
                                    MotraWaveIcon(color: MotraTheme.motraBlue, height: 16)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Apple Watch Active")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(MotraTheme.motraBlue)
                                    let count = liveWatch.totalCompletedSets
                                    Text("\(liveWatch.workoutTitle) • \(count == 1 ? "1 set" : "\(count) sets")")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text("Resume")
                                    .font(.caption.bold())
                                    .foregroundStyle(MotraTheme.accentInk)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(MotraTheme.accent, in: Capsule())
                            }
                            .padding(14)
                            .motraCard(radius: 18)
                        }
                        .buttonStyle(.plain)
                    }

 // My Week Card
                    Button {
                        showCalendarDestination = true
                    } label: {
                        MyWeekCard(
                            sessions: appState.sessions,
                            weeklyWorkoutTarget: appState.userProfile.weeklyWorkoutTarget
                        )
                    }
                    .buttonStyle(.plain)

 // Learning Phase (< 5 workouts) OR Compact Muscle Readiness Card
                    if appState.sessions.count < 5 {
                        learningPhaseCard(count: appState.sessions.count)
                    } else {
                        muscleReadinessCompactCard(recoveryMap: recoveryMap)
                    }

 // My Templates Section
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("My Templates")
                                .font(.title3.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            if !appState.templates.isEmpty {
                                Button("See All") {
                                    showTemplatesDestination = true
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MotraTheme.accent)
                            }
                        }
                        .padding(.top, 4)

                        if appState.templates.isEmpty {
                            VStack(spacing: 12) {
                                Text("No Templates Yet")
                                    .font(.headline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Button {
                                    editingTemplate = WorkoutTemplate(name: "New Template", focusSummary: "", exercises: [])
                                } label: {
                                    Label("Create New", systemImage: "plus")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(MotraTheme.accentInk)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 12)
                                        .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 4)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .motraCard(radius: 18)
                        } else {
                            VStack(spacing: 10) {
                                ForEach(appState.templates) { tpl in
                                    SavedTemplateRow(
                                        template: tpl,
                                        readinessPercent: readinessByID[tpl.id] ?? 100,
                                        onStart: { appState.requestStartWorkout(from: tpl) },
                                        onEdit: { editingTemplate = tpl },
                                        onPreview: { previewingTemplate = tpl }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Workout")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showCalendarDestination = true
                    } label: {
                        Image(systemName: "calendar")
                            .font(.body.weight(.medium))
                    }
                    Button {
                        appState.showSettingsSheet = true
                    } label: {
                        Image(systemName: "person.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .navigationDestination(isPresented: $showCalendarDestination) {
                CalendarHistoryView()
            }
            .navigationDestination(isPresented: $showTemplatesDestination) {
                SavedTemplatesView()
            }
            .navigationDestination(isPresented: $showRecoveryDestination) {
                RecoveryReadinessView()
            }
            .sheet(item: $editingTemplate) { tpl in
                TemplateEditorSheet(template: tpl)
                    .environment(appState)
            }
            .sheet(item: $previewingTemplate) { tpl in
                TemplatePreviewSheet(
                    template: tpl,
                    readinessPercent: readinessByID[tpl.id] ?? 100,
                    onStart: {
                        previewingTemplate = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            appState.requestStartWorkout(from: tpl)
                        }
                    },
                    onEdit: {
                        previewingTemplate = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            editingTemplate = tpl
                        }
                    }
                )
                .environment(appState)
            }
            #if DEBUG
            .task {
                await appState.waitUntilLoaded()
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--open-template-editor") && editingTemplate == nil {
                    editingTemplate = appState.templates.first ?? WorkoutTemplate(name: "Push Foundations", focusSummary: "Chest & Delts", exercises: [])
                } else if args.contains("--open-templates") {
                    showTemplatesDestination = true
                } else if args.contains("--open-calendar") {
                    showCalendarDestination = true
                } else if args.contains("--open-recovery") {
                    showRecoveryDestination = true
                }
            }
            #endif
        }
    }

    private func readyHeroCard(template: WorkoutTemplate, readinessPercent: Int) -> some View {
        let estMins = max(20, template.exercises.reduce(0) { $0 + $1.targetSets } * 3)
        let readinessTint = MotraTheme.readinessColor(Double(readinessPercent))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(readinessPercent)% Ready")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(readinessTint)
                Spacer()
                Text("\(estMins) min")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(MotraTheme.secondaryLabel)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(.title2.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .lineLimit(1)
                if !template.focusSummary.isEmpty {
                    Text(template.focusSummary)
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .lineLimit(1)
                }
            }

            Button {
                appState.requestStartWorkout(from: template)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill")
                        .font(.caption.bold())
                    Text("Start \(template.name)")
                        .font(.subheadline.bold())
                        .lineLimit(1)
                }
                .foregroundStyle(MotraTheme.accentInk)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .motraCard(radius: 18, stroke: MotraTheme.accent.opacity(0.32))
    }

    private func learningPhaseCard(count: Int) -> some View {
        ZStack(alignment: .leading) {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.14, blue: 0.16), Color(red: 0.10, green: 0.10, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Learning Phase")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                    Text("Log 5 workouts to personalize detection and smart weights.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.24), lineWidth: 5)
                        .frame(width: 64, height: 64)
                    Circle()
                        .trim(from: 0, to: min(1.0, Double(count) / 5.0))
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 64, height: 64)
                    Text("\(count)/5")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
            .padding(18)
        }
        .frame(height: 112)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func muscleReadinessCompactCard(recoveryMap: [MuscleGroup: MuscleRecoveryStatus]) -> some View {
        let pct = appState.overallReadinessPercent
        let stage: RecoveryStage = pct >= 80 ? .recovered : (pct >= 45 ? .moderate : .fatigued)
        let freshest = MuscleGroup.allCases
            .sorted { (recoveryMap[$0]?.readinessPercent ?? 100) > (recoveryMap[$1]?.readinessPercent ?? 100) }
            .prefix(3)
            .map(\.displayName)
            .joined(separator: ", ")

        return Button {
            showRecoveryDestination = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(MotraTheme.groupedSecondary, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(135))
                        .frame(width: 48, height: 48)
                    Circle()
                        .trim(from: 0, to: 0.75 * max(0.05, min(1.0, Double(pct) / 100.0)))
                        .stroke(MotraTheme.stageColor(stage), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(135))
                        .frame(width: 48, height: 48)
                    Text("\(pct)%")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(MotraTheme.primaryLabel)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Muscle Recovery")
                        .font(.subheadline.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                    Text("Ready: \(freshest)")
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MotraTheme.tertiaryLabel)
            }
            .padding(14)
            .motraCard(radius: 18)
        }
        .buttonStyle(.plain)
    }
}
