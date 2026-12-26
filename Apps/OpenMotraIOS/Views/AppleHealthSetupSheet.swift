import SwiftUI
import OpenMotraDomain

extension HealthConnectionState {
    var tintColor: Color {
        switch self {
        case .connected, .partial: return MotraTheme.green
        case .readOnly: return MotraTheme.amber
        case .notConnected, .unavailable: return MotraTheme.secondaryInk
        }
    }
}

/// Initial Apple Health setup sheet presented once when HealthKit is supported and not yet dismissed.
struct AppleHealthSetupSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var isConnecting = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(MotraTheme.red.opacity(0.14))
                        .frame(width: 72, height: 72)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(MotraTheme.red)
                }
                .padding(.top, 28)

                VStack(spacing: 8) {
                    Text("Apple Health")
                        .font(.title.bold())
                        .foregroundStyle(MotraTheme.primaryInk)
                    Text("Sync workouts, heart rate, and body metrics.")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 14) {
                    permissionGroup(
                        title: "Save to Health",
                        icon: "arrow.up.circle.fill",
                        tint: MotraTheme.purple,
                        items: ["Workouts", "Heart Rate", "Active Calories", "Body Weight"]
                    )
                    Divider()
                    permissionGroup(
                        title: "Read from Health",
                        icon: "arrow.down.circle.fill",
                        tint: MotraTheme.green,
                        items: ["Heart Rate", "Resting HR, HRV & Sleep", "Workouts", "Body Metrics"]
                    )
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .motraCard(radius: 20)

                actionButtons
                    .padding(.top, 12)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .background(MotraTheme.canvas.ignoresSafeArea())
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(spacing: 10) {
            switch appState.healthKit.connectionState {
            case .unavailable:
                Text("Unavailable on this device.")
                    .font(.caption)
                    .foregroundStyle(MotraTheme.secondaryInk)
                primaryButton("Continue") { finishSetup() }
            case .readOnly:
                Text("Manage access in Health › Profile › Apps › OpenMotra.")
                    .font(.caption)
                    .foregroundStyle(MotraTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                primaryButton("Open Health App") {
                    if let url = URL(string: "x-apple-health://") { openURL(url) }
                }
                secondaryButton("Done") { finishSetup() }
            case .connected, .partial:
                primaryButton("Done") { finishSetup() }
            case .notConnected:
                primaryButton("Connect Apple Health", loading: isConnecting) {
                    isConnecting = true
                    Task {
                        _ = await appState.connectAppleHealth()
                        isConnecting = false
                        let st = appState.healthKit.connectionState
                        if st == .connected || st == .partial {
                            dismiss()
                        }
                    }
                }
                secondaryButton("Not Now") { finishSetup() }
            }
        }
    }

    private func primaryButton(_ title: String, loading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading { ProgressView().tint(MotraTheme.ctaInk) }
                Text(title).font(.headline.bold())
            }
            .foregroundStyle(MotraTheme.ctaInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(MotraTheme.ctaFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(loading)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(MotraTheme.secondaryInk)
            .padding(.top, 2)
    }

    private func finishSetup() {
        Task {
            await appState.dismissHealthSetup()
            dismiss()
        }
    }

    private func permissionGroup(title: String, icon: String, tint: Color, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.primaryInk)
            }
            Text(items.joined(separator: " • "))
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Apple Health sync configuration view pushed from Settings → Data → Apple Health.
struct AppleHealthSettingsView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.openURL) private var openURL

    var body: some View {
        let state = appState.healthKit.connectionState
        let useImperial = appState.preferredUnit == .lbs || appState.preferences.distanceUnit == .mi

        List {
            Section {
                HStack {
                    Label {
                        Text("Status")
                    } icon: {
                        Image(systemName: "heart.fill").foregroundStyle(MotraTheme.red)
                    }
                    Spacer()
                    Text(state.statusText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state.tintColor)
                }

                switch state {
                case .unavailable:
                    Text("Unavailable on this device.")
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryInk)
                case .notConnected:
                    Button {
                        Task { _ = await appState.connectAppleHealth() }
                    } label: {
                        Text("Connect Apple Health")
                    }
                case .connected, .partial, .readOnly:
                    Button {
                        Task { await appState.syncAppleHealth(force: true) }
                    } label: {
                        HStack {
                            Text("Sync Now")
                            Spacer()
                            if appState.healthKit.isSyncing {
                                ProgressView()
                            } else if let feedback = appState.lastHealthSyncFeedback {
                                Text(feedback)
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryInk)
                            }
                        }
                    }
                    .disabled(appState.healthKit.isSyncing)

                    if appState.healthKit.needsAuthorizationRequest {
                        Button("Grant Permissions") {
                            Task { _ = await appState.connectAppleHealth() }
                        }
                    }

                    if state != .connected {
                        Button("Open Health App") {
                            if let url = URL(string: "x-apple-health://") { openURL(url) }
                        }
                    }
                }
            } footer: {
                if state == .readOnly || state == .partial {
                    Text("Health › Profile › Apps › OpenMotra")
                }
            }

            Section("Sync") {
                Toggle("Save Workouts", isOn: appState.preferenceBinding(\.writeHealthWorkouts))
                    .tint(MotraTheme.green)
                Toggle("Import External Workouts", isOn: syncTriggerBinding(\.syncHealthWorkouts))
                    .tint(MotraTheme.green)
                Toggle("Sync Body Metrics", isOn: syncTriggerBinding(\.syncBodyMetricsWithHealth))
                    .tint(MotraTheme.green)
            }
            .disabled(state == .unavailable)

            let bio = appState.healthKit.biometrics
            if bio.hasAnyValue {
                Section("Biometrics") {
                    if let rhr = bio.restingHeartRateBPM {
                        LabeledContent("Resting HR", value: "\(Int(rhr.rounded())) bpm")
                    }
                    if let hrv = bio.hrvSDNNMs {
                        LabeledContent("HRV", value: "\(Int(hrv.rounded())) ms")
                    }
                    if let sleep = bio.lastNightSleepHours {
                        LabeledContent("Sleep", value: String(format: "%.1f h", sleep))
                    }
                    if let weight = bio.bodyWeightKg {
                        LabeledContent("Body Weight", value: appState.preferredUnit.formatted(weight))
                    }
                    if let height = bio.heightCm {
                        LabeledContent("Height", value: UserProfile.formattedHeight(cm: height, imperial: useImperial))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(MotraTheme.canvas.ignoresSafeArea())
        .navigationTitle("Apple Health")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await appState.healthKit.refreshAuthorizationStatus()
        }
    }

    private func syncTriggerBinding(_ keyPath: WritableKeyPath<WorkoutPreferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { appState.preferences[keyPath: keyPath] },
            set: { val in
                appState.preferences[keyPath: keyPath] = val
                Task {
                    await appState.persist()
                    if val && appState.healthKit.isAuthorized {
                        await appState.syncAppleHealth(force: true)
                    }
                }
            }
        )
    }
}
