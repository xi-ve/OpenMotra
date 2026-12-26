import SwiftUI
import OpenMotraDomain

/// Unified Profile & Settings modal (V2 Near-40 Craft):
/// Compact Profile summary header, Personalize (including live Accent Color swatches & Theme),
/// Workout Settings (inline kg|lb & Km|Mi capsules), and Data & Privacy.
struct SettingsRootSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var showProfileSheet = false

    var body: some View {
        let streak = PREngine.weeklyStreak(sessions: appState.sessions)
        let dbMode = appState.preferences.dumbbellDisplayMode
        let totalVolKg = appState.sessions.reduce(0.0) {
            $0 + $1.completedEffectiveVolumeKg(dumbbellMode: dbMode, catalog: appState.catalog)
        }
        let initial = String(appState.userProfile.displayName.prefix(1)).uppercased()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
 // Compact Unified Profile Summary Card
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(MotraTheme.groupedSecondary)
                                    .frame(width: 48, height: 48)
                                Text(initial.isEmpty ? "A" : initial)
                                    .font(.title3.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appState.userProfile.displayName)
                                    .font(.headline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Text("\(appState.userProfile.trainingGoal.displayName) • \(appState.userProfile.weeklyWorkoutTarget)×/wk")
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            Spacer()
                            Button("Edit") {
                                showProfileSheet = true
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.accent)
                        }

                        Rectangle()
                            .fill(MotraTheme.quaternaryLabel)
                            .frame(height: 0.5)

                        HStack(spacing: 0) {
                            profileStat("Workouts", MotraTheme.formatCount(appState.sessions.count))
                            profileStat("Streak", "\(streak)w")
                            profileStat("Volume", MotraTheme.compactVolume(totalVolKg, unit: appState.preferredUnit))
                        }
                    }
                    .padding(16)
                    .motraCard(radius: 18)

 // Section 1: Personalize
                    settingsGroup("Personalize") {
                        settingsActionRow(icon: "person.text.rectangle", title: "Your Fitness Profile") {
                            showProfileSheet = true
                        }
                        rowDivider
                        NavigationLink {
                            GymsListView()
                        } label: {
                            settingsNavLabel(icon: "building.2", title: "Gyms", trailing: appState.activeGym.name)
                        }
                        .buttonStyle(.plain)
                        rowDivider
                        NavigationLink {
                            SavedTemplatesView()
                        } label: {
                            settingsNavLabel(icon: "list.clipboard", title: "Templates", trailing: "\(appState.templates.count)")
                        }
                        .buttonStyle(.plain)
                        rowDivider
                        NavigationLink {
                            CustomExercisesListView()
                        } label: {
                            settingsNavLabel(
                                icon: "slider.horizontal.3",
                                title: "Custom Exercises",
                                trailing: appState.customExercises.isEmpty ? nil : "\(appState.customExercises.count)"
                            )
                        }
                        .buttonStyle(.plain)
                        rowDivider
 // Live Selectable Accent Color Picker
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 14) {
                                Image(systemName: "paintpalette.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.accent)
                                    .frame(width: 22)
                                Text("Accent Color")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                Text(appState.preferences.accentColor.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            HStack(spacing: 0) {
                                ForEach(AppAccentColor.allCases) { preset in
                                    let isSelected = appState.preferences.accentColor == preset
                                    let swatch = MotraTheme.accentColor(for: preset)
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            MotraTheme.selectedAccent = preset
                                        }
                                        Task { await appState.setAccentColor(preset) }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(swatch)
                                                .frame(width: 28, height: 28)
                                            if isSelected {
                                                Circle()
                                                    .stroke(MotraTheme.primaryLabel, lineWidth: 2)
                                                    .frame(width: 36, height: 36)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(preset.displayName)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        rowDivider
                        Menu {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Button {
                                    appState.appearanceMode = mode
                                    Task { await appState.persist() }
                                } label: {
                                    Label(mode.displayName, systemImage: appState.appearanceMode == mode ? "checkmark" : "circle")
                                }
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "circle.lefthalf.filled")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .frame(width: 22)
                                Text("Theme")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                HStack(spacing: 4) {
                                    Text(appState.appearanceMode.displayName)
                                        .font(.subheadline)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }

 // Section 2: Workout Settings (with inline kg|lb and Km|Mi capsule pills!)
                    settingsGroup("Workout Settings") {
                        NavigationLink {
                            WorkoutSettingsSubView()
                        } label: {
                            settingsNavLabel(icon: "dumbbell.fill", title: "Workout Settings")
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        HStack(spacing: 14) {
                            Image(systemName: "scalemass.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(width: 22)
                            Text("Weight Units")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            inlineUnitToggle(
                                left: "kg",
                                right: "lb",
                                isLeftSelected: appState.preferredUnit == .kg,
                                onSelectLeft: {
                                    appState.preferredUnit = .kg
                                    Task { await appState.persist() }
                                },
                                onSelectRight: {
                                    appState.preferredUnit = .lbs
                                    Task { await appState.persist() }
                                }
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        rowDivider

                        HStack(spacing: 14) {
                            Image(systemName: "ruler.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(width: 22)
                            Text("Distance Units")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Spacer()
                            inlineUnitToggle(
                                left: "Km",
                                right: "Mi",
                                isLeftSelected: appState.preferences.distanceUnit == .km,
                                onSelectLeft: {
                                    appState.preferences.distanceUnit = .km
                                    Task { await appState.persist() }
                                },
                                onSelectRight: {
                                    appState.preferences.distanceUnit = .mi
                                    Task { await appState.persist() }
                                }
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        rowDivider

                        Menu {
                            ForEach(DumbbellWeightMode.allCases) { mode in
                                Button {
                                    appState.preferences.dumbbellDisplayMode = mode
                                    Task { await appState.persist() }
                                } label: {
                                    Label(mode.displayName, systemImage: appState.preferences.dumbbellDisplayMode == mode ? "checkmark" : "circle")
                                }
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "dumbbell")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .frame(width: 22)
                                Text("Dumbbell Weights")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                HStack(spacing: 4) {
                                    Text(appState.preferences.dumbbellDisplayMode.displayName)
                                        .font(.subheadline)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }

 // Section 3: Data & Privacy
                    settingsGroup("Data & Privacy") {
                        NavigationLink {
                            AppleHealthSettingsView()
                        } label: {
                            settingsNavLabel(
                                icon: "heart.fill",
                                title: "Apple Health Sync",
                                trailing: appState.healthKit.connectionState.statusText
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            DevicesAndSensorsSettingsView()
                        } label: {
                            settingsNavLabel(
                                icon: "applewatch",
                                title: "Apple Watch & Sensors",
                                trailing: appState.watchSync.linkState.isConnected ? "Connected" : nil
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            OpenMotraAISettingsView()
                        } label: {
                            settingsNavLabel(
                                icon: "waveform",
                                title: "Motion & Detection",
                                trailing: appState.preferences.detectionEngineMode.displayName
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            DataPortabilitySettingsView()
                        } label: {
                            settingsNavLabel(icon: "externaldrive", title: "Local Data & Backup")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Profile & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                }
            }
            .sheet(isPresented: $showProfileSheet) {
                FitnessProfileSheet()
                    .environment(appState)
            }
            .onChange(of: appState.preferences.keepScreenAwake) { _, enabled in
                UIApplication.shared.isIdleTimerDisabled = appState.activeWorkout != nil && enabled
            }
            .onChange(of: appState.preferences.headphoneMotionEnabled) { _, _ in
                appState.syncAuxiliaryMotionSensors()
            }
            .onChange(of: appState.preferences.pocketMotionEnabled) { _, _ in
                appState.syncAuxiliaryMotionSensors()
            }
        }
    }

    private func profileStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(MotraTheme.secondaryLabel)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(MotraTheme.primaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MotraTheme.secondaryLabel)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                content()
            }
            .motraCard(radius: 20)
        }
    }

    private func settingsActionRow(icon: String, title: String, trailing: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            settingsNavLabel(icon: icon, title: title, trailing: trailing)
        }
        .buttonStyle(.plain)
    }

    private func settingsNavLabel(icon: String, title: String, trailing: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MotraTheme.primaryLabel)
                .frame(width: 22)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MotraTheme.primaryLabel)
            Spacer()
            if let trailing {
                Text(trailing)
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

    private func inlineUnitToggle(
        left: String,
        right: String,
        isLeftSelected: Bool,
        onSelectLeft: @escaping () -> Void,
        onSelectRight: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 2) {
            Button(action: onSelectLeft) {
                Text(left)
                    .font(.caption.weight(isLeftSelected ? .bold : .medium))
                    .foregroundStyle(isLeftSelected ? MotraTheme.primaryLabel : MotraTheme.secondaryLabel)
                    .frame(width: 44, height: 28)
                    .background(isLeftSelected ? MotraTheme.elevatedSurface : Color.clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button(action: onSelectRight) {
                Text(right)
                    .font(.caption.weight(!isLeftSelected ? .bold : .medium))
                    .foregroundStyle(!isLeftSelected ? MotraTheme.primaryLabel : MotraTheme.secondaryLabel)
                    .frame(width: 44, height: 28)
                    .background(!isLeftSelected ? MotraTheme.elevatedSurface : Color.clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(3)
        .background(MotraTheme.groupedSecondary, in: Capsule())
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(MotraTheme.quaternaryLabel)
            .frame(height: 0.5)
            .padding(.leading, 52)
    }
}
