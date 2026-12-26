import SwiftUI
import OpenMotraDomain

/// Dedicated Tab 4 (`You` / `Account`) OpenMotra:
/// Large `Account` title + gear button, clean local Profile card (`Workouts | Streak | Volume`, zero paywall/Pro/followers),
/// `Dashboard` grouped list (`Workouts`, `Calendar`, `Templates`, `Custom Exercises`, `Gyms`, `Recovery`),
/// and `More Settings` (`Fitness Profile`, `Apple Watch`, `Apple Health`, `OpenMotra AI`, `Local Data & Backup`).
struct YouAccountTabView: View {
    @Environment(OpenMotraAppState.self) private var appState
    let onOpenFeed: () -> Void

    @State private var showFitnessProfile = false
    @State private var showCalendar = false
    @State private var showTemplates = false
    @State private var showCustomExercises = false
    @State private var showGyms = false
    @State private var showRecovery = false
    @State private var showWatchAndSensors = false
    @State private var showAppleHealth = false
    @State private var showOpenMotraAI = false
    @State private var showDataPortability = false

    var body: some View {
        @Bindable var state = appState
        let streak = PREngine.weeklyStreak(sessions: appState.sessions)
        let dbMode = appState.preferences.dumbbellDisplayMode
        let totalVolKg = appState.sessions.reduce(0.0) {
            $0 + $1.completedEffectiveVolumeKg(dumbbellMode: dbMode, catalog: appState.catalog)
        }
        let initial = String(appState.userProfile.displayName.prefix(1)).uppercased()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
 // Clean Local Profile Card
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 14) {
                            ZStack {
                                Circle()
                                    .fill(MotraTheme.groupedSecondary)
                                    .frame(width: 64, height: 64)
                                Text(initial.isEmpty ? "A" : initial)
                                    .font(.title.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(appState.userProfile.displayName)
                                    .font(.title3.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Text("\(appState.userProfile.trainingGoal.displayName) • \(appState.userProfile.weeklyWorkoutTarget)×/wk")
                                    .font(.subheadline)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            Spacer()
                        }

 // Real Local 3-Col Stats (Workouts | Streak | Volume)
                        HStack(spacing: 0) {
                            profileStat(label: "Workouts", value: MotraTheme.formatCount(appState.sessions.count))
                            profileStat(label: "Streak", value: "\(streak)w")
                            profileStat(label: "Volume", value: MotraTheme.compactVolume(totalVolKg, unit: appState.preferredUnit))
                        }

 // Action Row: Edit Profile pill + Export icon
                        HStack(spacing: 10) {
                            Button {
                                showFitnessProfile = true
                            } label: {
                                Text("Edit Profile")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(MotraTheme.groupedSecondary, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                showDataPortability = true
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .frame(width: 40, height: 40)
                                    .background(MotraTheme.groupedSecondary, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(18)
                    .motraCard(radius: 22)

 // Dashboard Section
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Dashboard")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.secondaryLabel)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            dashboardRow(icon: "dumbbell.fill", title: "Workouts", badge: MotraTheme.formatCount(appState.sessions.count)) {
                                onOpenFeed()
                            }
                            rowDivider
                            dashboardRow(icon: "calendar", title: "Calendar") {
                                showCalendar = true
                            }
                            rowDivider
                            dashboardRow(icon: "list.clipboard", title: "Templates", badge: "\(appState.templates.count)") {
                                showTemplates = true
                            }
                            rowDivider
                            dashboardRow(icon: "slider.horizontal.3", title: "Custom Exercises", badge: appState.customExercises.isEmpty ? nil : "\(appState.customExercises.count)") {
                                showCustomExercises = true
                            }
                            rowDivider
                            dashboardRow(icon: "building.2", title: "Gyms", badge: appState.activeGym.name) {
                                showGyms = true
                            }
                            rowDivider
                            dashboardRow(icon: "waveform.path.ecg", title: "Recovery", badge: "\(appState.overallReadinessPercent)%") {
                                showRecovery = true
                            }
                        }
                        .motraCard(radius: 20)
                    }

 // More Settings Section
                    VStack(alignment: .leading, spacing: 10) {
                        Text("More Settings")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.secondaryLabel)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            dashboardRow(icon: "person.text.rectangle", title: "Fitness Profile") {
                                showFitnessProfile = true
                            }
                            rowDivider
                            dashboardRow(icon: "applewatch", title: "Apple Watch & Sensors", badge: appState.watchSync.linkState.isConnected ? "Connected" : nil) {
                                showWatchAndSensors = true
                            }
                            rowDivider
                            dashboardRow(icon: "heart.fill", title: "Apple Health", badge: appState.healthKit.connectionState.statusText) {
                                showAppleHealth = true
                            }
                            rowDivider
                            dashboardRow(icon: "waveform", title: "OpenMotra AI") {
                                showOpenMotraAI = true
                            }
                            rowDivider
                            dashboardRow(icon: "externaldrive", title: "Local Data & Backup") {
                                showDataPortability = true
                            }
                        }
                        .motraCard(radius: 20)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        appState.showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.body.weight(.semibold))
                    }
                }
            }
            .navigationDestination(isPresented: $showCalendar) { CalendarHistoryView() }
            .navigationDestination(isPresented: $showTemplates) { SavedTemplatesView() }
            .navigationDestination(isPresented: $showCustomExercises) { CustomExercisesListView() }
            .navigationDestination(isPresented: $showGyms) { GymsListView() }
            .navigationDestination(isPresented: $showRecovery) { RecoveryReadinessView() }
            .navigationDestination(isPresented: $showWatchAndSensors) { DevicesAndSensorsSettingsView() }
            .navigationDestination(isPresented: $showAppleHealth) { AppleHealthSettingsView() }
            .navigationDestination(isPresented: $showOpenMotraAI) { OpenMotraAISettingsView() }
            .navigationDestination(isPresented: $showDataPortability) { DataPortabilitySettingsView() }
            .sheet(isPresented: $state.showSettingsSheet) {
                SettingsRootSheet()
                    .environment(appState)
            }
            .sheet(isPresented: $showFitnessProfile) {
                FitnessProfileSheet()
                    .environment(appState)
            }
            #if DEBUG
            .task {
                await appState.waitUntilLoaded()
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--open-gyms") {
                    showGyms = true
                } else if args.contains("--open-ai-settings") {
                    showOpenMotraAI = true
                }
            }
            #endif
        }
    }

    private func profileStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryLabel)
            Text(value)
                .font(.headline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dashboardRow(icon: String, title: String, badge: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .frame(width: 22)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MotraTheme.tertiaryLabel)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(MotraTheme.quaternaryLabel)
            .frame(height: 0.5)
            .padding(.leading, 52)
    }
}
