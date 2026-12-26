import SwiftUI
import WearableBridge
import OpenMotraDomain

/// Focused `Apple Watch & Sensors` sub-page.
struct DevicesAndSensorsSettingsView: View {
    @Environment(OpenMotraAppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "applewatch")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(MotraTheme.primaryLabel)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.watchSync.linkState.isConnected ? MotraTheme.green : MotraTheme.tertiaryLabel)
                            .frame(width: 8, height: 8)
                        Text("Apple Watch")
                            .font(.headline.bold())
                    }
                    Text(appState.watchSync.linkState.statusText)
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section("Watch Sync") {
                Button {
                    appState.pushSyncContextToWatch()
                    appState.watchSync.refreshAndSyncNow()
                } label: {
                    Label("Sync Apple Watch Now", systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Section("Bluetooth Sensors") {
                Picker("Sensor Placement", selection: $state.selectedPlacement) {
                    ForEach(SensorPlacement.allCases) { place in
                        Text(place.displayName).tag(place)
                    }
                }

                HStack {
                    Label("Heart Rate & IMU Straps", systemImage: "antenna.radiowaves.left.and.right")
                    Spacer()
                    if appState.bleScanner.state == .scanning {
                        Button("Stop") { appState.bleScanner.stopScanning() }
                            .buttonStyle(.bordered)
                    } else {
                        Button("Scan") { appState.bleScanner.startScanning() }
                            .buttonStyle(.bordered)
                    }
                }

                if let connected = appState.bleScanner.connectedDevice {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(connected.name)
                                .font(.subheadline.bold())
                            HStack(spacing: 6) {
                                Text("Connected")
                                    .font(.caption2.bold())
                                    .foregroundStyle(MotraTheme.green)
                                if let hr = appState.bleScanner.liveHeartRateBPM, hr > 0 {
                                    Text("• \(Int(hr.rounded())) bpm")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                            }
                        }
                        Spacer()
                        Button("Disconnect", role: .destructive) {
                            appState.bleScanner.disconnect()
                        }
                        .font(.caption.bold())
                    }
                }

                ForEach(appState.bleScanner.discoveredDevices.filter { $0.id != appState.bleScanner.connectedDevice?.id }) { dev in
                    Button {
                        appState.bleScanner.connect(to: dev, placement: appState.selectedPlacement)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.name).font(.subheadline)
                                if dev.supportsPolarPMD {
                                    Text("Polar PMD IMU + HRV")
                                        .font(.caption2)
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                            }
                            Spacer()
                            Text("Connect").font(.caption.bold())
                        }
                    }
                }

                if let rmssd = appState.bleScanner.liveRMSSDMs {
                    HStack {
                        Label("Live Strap HRV", systemImage: "waveform.path.ecg")
                        Spacer()
                        Text("\(Int(rmssd.rounded())) ms RMSSD")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MotraTheme.green)
                    }
                }
            }

            Section("Auxiliary Motion Fusion") {
                Toggle("AirPods Head Motion", isOn: appState.preferenceBinding(\.headphoneMotionEnabled))
                    .tint(MotraTheme.green)
                Toggle("Pocket iPhone Motion", isOn: appState.preferenceBinding(\.pocketMotionEnabled))
                    .tint(MotraTheme.green)
            }
        }
        .scrollContentBackground(.hidden)
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Apple Watch")
        .navigationBarTitleDisplayMode(.inline)
    }
}
