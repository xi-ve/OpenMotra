import SwiftUI
import OpenMotraDomain

/// Focused `Motion & Detection` settings sub-page:
/// Exercise Tracking Model picker, Personal Calibrations manager, and Labeled IMU export.
struct OpenMotraAISettingsView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @State private var shareItem: ShareURLItem?
    @State private var exportError: String?

    var body: some View {
        let _ = appState.calibrationRevision
        let adapted = appState.catalog.allExercises.filter { appState.kineticProfile.calibrationCount(for: $0.id) > 0 }

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
 // Clean Motion & Detection Header Card (no purple sparkles)
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(MotraTheme.motraBlueSoft)
                            .frame(width: 48, height: 48)
                        MotraWaveIcon(color: MotraTheme.motraBlue, height: 20)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Motion & Detection")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text(appState.preferences.detectionEngineMode.displayName)
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                }
                .padding(16)
                .motraCard(radius: 18)

 // Exercise Detection Card
                VStack(alignment: .leading, spacing: 10) {
                    Text("Exercise Detection")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        Menu {
                            ForEach(DetectionEngineMode.allCases) { mode in
                                Button {
                                    appState.preferences.detectionEngineMode = mode
                                    Task { await appState.persist() }
                                } label: {
                                    Label(mode.displayName, systemImage: appState.preferences.detectionEngineMode == mode ? "checkmark" : "cpu")
                                }
                            }
                        } label: {
                            HStack {
                                Text("Exercise Tracking Model")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                HStack(spacing: 4) {
                                    Text(appState.preferences.detectionEngineMode.displayName)
                                        .font(.subheadline)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }

                        Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)

                        Toggle("Auto-Detection", isOn: appState.preferenceBinding(\.autoDetectEnabled))
                            .tint(MotraTheme.green)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                    .motraCard(radius: 20)
                }

 // Exercise Detection Cache / Calibrations
                VStack(alignment: .leading, spacing: 10) {
                    Text("Personal Calibrations")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        if adapted.isEmpty {
                            Text("No personal exercise calibrations yet")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        } else {
                            ForEach(Array(adapted.enumerated()), id: \.element.id) { idx, ex in
                                let cnt = appState.kineticProfile.calibrationCount(for: ex.id)
                                if idx > 0 {
                                    Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)
                                }
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ex.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(MotraTheme.primaryLabel)
                                        Text(cnt == 1 ? "1 calibrated set" : "\(cnt) calibrated sets")
                                            .font(.caption)
                                            .foregroundStyle(MotraTheme.secondaryLabel)
                                    }
                                    Spacer()
                                    Button("Reset", role: .destructive) {
                                        appState.resetCalibration(for: ex.id)
                                    }
                                    .font(.caption.bold())
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                            }

                            Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)

                            Button(role: .destructive) {
                                appState.resetAllCalibrations()
                            } label: {
                                Label("Reset Detection Cache", systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.heartRed)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .motraCard(radius: 20)
                }

 // Training Data Capture (On-Device ML Samples)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Training Data")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        Toggle("Capture Training Samples", isOn: appState.preferenceBinding(\.captureLabeledIMU))
                            .tint(MotraTheme.green)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)

                        if appState.labeledIMUTraceCount > 0 {
                            Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)
                            Button {
                                let store = appState.labeledIMUStore
                                Task {
                                    do {
                                        let url = try await Task.detached(priority: .userInitiated) {
                                            try store.exportBundleURL()
                                        }.value
                                        shareItem = ShareURLItem(url: url)
                                    } catch {
                                        exportError = "Failed to export training samples"
                                    }
                                }
                            } label: {
                                HStack {
                                    Text("Export Samples")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(MotraTheme.primaryLabel)
                                    Spacer()
                                    Text("\(appState.labeledIMUTraceCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                                .padding(16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Rectangle().fill(MotraTheme.quaternaryLabel).frame(height: 0.5).padding(.leading, 16)

                            Button(role: .destructive) {
                                appState.clearLabeledIMUTraces()
                            } label: {
                                Text("Clear Samples")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MotraTheme.heartRed)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .motraCard(radius: 20)
                }
            }
            .padding(16)
            .padding(.bottom, 40)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Motion & Detection")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }
}
