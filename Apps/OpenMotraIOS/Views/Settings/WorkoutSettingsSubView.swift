import SwiftUI
import OpenMotraDomain

/// Focused `Workout Settings` sub-page with native green toggles.
struct WorkoutSettingsSubView: View {
    @Environment(OpenMotraAppState.self) private var appState

    var body: some View {
        List {
            Section("Auto-Progression & Weights") {
                Toggle("Smart Weights", isOn: appState.preferenceBinding(\.smartWeightsEnabled))
                    .tint(MotraTheme.green)
                Picker("Progression Style", selection: appState.preferenceBinding(\.progressionStyle)) {
                    ForEach(ProgressionStyle.allCases) { st in
                        Text(st.displayName).tag(st)
                    }
                }
                Toggle("Auto Warm-Up Sets", isOn: appState.preferenceBinding(\.autoWarmupSets))
                    .tint(MotraTheme.green)
            }

            Section("Auto-Detection") {
                Toggle("Automatic Exercise Detection", isOn: appState.preferenceBinding(\.autoDetectEnabled))
                    .tint(MotraTheme.green)
            }

            Section("Rest Timer & Alarm") {
                Toggle("Auto-Start Rest Timer", isOn: appState.preferenceBinding(\.autoStartRestTimer))
                    .tint(MotraTheme.green)
                Picker("Compound Rest", selection: appState.preferenceBinding(\.compoundRestSeconds)) {
                    Text("90s").tag(90)
                    Text("120s").tag(120)
                    Text("150s").tag(150)
                    Text("180s").tag(180)
                }
                Picker("Isolation Rest", selection: appState.preferenceBinding(\.isolationRestSeconds)) {
                    Text("45s").tag(45)
                    Text("60s").tag(60)
                    Text("90s").tag(90)
                    Text("120s").tag(120)
                }
                Toggle("Rest Sound & Haptics", isOn: appState.preferenceBinding(\.restSoundAndHaptics))
                    .tint(MotraTheme.green)
            }

            Section("Session & Display") {
                Toggle("Ask Perceived Effort (RPE)", isOn: appState.preferenceBinding(\.promptPerceivedExertion))
                    .tint(MotraTheme.green)
                Toggle("Keep Screen Awake", isOn: appState.preferenceBinding(\.keepScreenAwake))
                    .tint(MotraTheme.green)
            }
        }
        .scrollContentBackground(.hidden)
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Workout Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
