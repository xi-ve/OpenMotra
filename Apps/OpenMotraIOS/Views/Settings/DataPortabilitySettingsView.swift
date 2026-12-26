import SwiftUI
import UniformTypeIdentifiers
import UIKit
import OpenMotraDomain

/// Shared export/share helpers for Settings sub-pages.
struct ShareURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Focused `Local Data & Backup` sub-page keeping CSV/XLSX/JSON portability clean and out of Settings root.
struct DataPortabilitySettingsView: View {
    @Environment(OpenMotraAppState.self) private var appState

    @State private var showFileImporter = false
    @State private var showPasteCSVSheet = false
    @State private var showClearAlert = false
    @State private var importFeedback: String?
    @State private var exportErrorMessage: String?
    @State private var shareURLItem: ShareURLItem?

    private var allowedImportTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .plainText, .json]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.append(xlsx)
        }
        return types
    }

    var body: some View {
        List {
            Section("Import") {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Import Workout Data (XLSX / CSV / JSON)", systemImage: "square.and.arrow.down")
                }

                Button {
                    showPasteCSVSheet = true
                } label: {
                    Label("Paste CSV", systemImage: "doc.on.clipboard")
                }

                if let feedback = importFeedback ?? appState.lastImportFeedback {
                    Text(feedback)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.green)
                }
            }

            Section("Export") {
                if !appState.sessions.isEmpty {
                    Menu {
                        ForEach(OpenMotraDomain.ExportFormat.allCases) { format in
                            Button("Export \(format.label)") {
                                let snapshotSessions = appState.sessions
                                let snapshotUnit = appState.preferredUnit
                                let snapshotDBMode = appState.preferences.dumbbellDisplayMode
                                Task {
                                    do {
                                        let url = try await Task.detached(priority: .userInitiated) {
                                            try OpenMotraExporter.writeExportFile(
                                                sessions: snapshotSessions,
                                                unit: snapshotUnit,
                                                dumbbellMode: snapshotDBMode,
                                                format: format
                                            )
                                        }.value
                                        shareURLItem = ShareURLItem(url: url)
                                    } catch {
                                        exportErrorMessage = "Export failed"
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("Export Workout Data", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }

                if !appState.templates.isEmpty {
                    Button {
                        let pack = appState.makeProgramSharePackSnapshot()
                        Task {
                            do {
                                let url = try await Task.detached(priority: .userInitiated) {
                                    try pack.writeShareFile()
                                }.value
                                shareURLItem = ShareURLItem(url: url)
                            } catch {
                                exportErrorMessage = "Program export failed"
                            }
                        }
                    } label: {
                        Label("Export Programs JSON", systemImage: "doc.badge.arrow.up")
                    }
                }
            }

            Section("Storage") {
                LabeledContent("Saved Workouts", value: MotraTheme.formatCount(appState.sessions.count))
                LabeledContent("Templates", value: MotraTheme.formatCount(appState.templates.count))
                Button("Delete Workout History", role: .destructive) {
                    showClearAlert = true
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(
            MotraTheme.primaryBackground
                .ignoresSafeArea()
                .fileImporter(isPresented: $showFileImporter, allowedContentTypes: allowedImportTypes) { result in
                    switch result {
                    case .success(let url):
                        Task { importFeedback = await appState.importFile(url: url) }
                    case .failure(let error):
                        importFeedback = error.localizedDescription
                    }
                }
        )
        .navigationTitle("Local Data & Backup")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareURLItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showPasteCSVSheet) {
            PasteMotraCSVSheet { feedback in importFeedback = feedback }
                .environment(appState)
        }
        .alert("Delete all workouts?", isPresented: $showClearAlert) {
            Button("Delete", role: .destructive) {
                importFeedback = nil
                Task { await appState.clearAllLocalData() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
        .alert("Export Failed", isPresented: Binding(
            get: { exportErrorMessage != nil },
            set: { if !$0 { exportErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportErrorMessage ?? "Could not export workout data.")
        }
    }
}

struct PasteMotraCSVSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var csvText = ""
    let onImported: (String) -> Void

    var body: some View {
        let isEmpty = csvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $csvText)
                        .scrollContentBackground(.hidden)
                        .font(.caption.monospaced())
                        .padding(8)
                        .background(MotraTheme.groupedPrimary, in: RoundedRectangle(cornerRadius: 14))
                    if csvText.isEmpty {
                        Text("Paste CSV")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }

                Button {
                    Task {
                        let count = await appState.importMotraCSV(csvText)
                        onImported(count == 1 ? "Imported 1 workout" : "Imported \(count) workouts")
                        dismiss()
                    }
                } label: {
                    Text("Import")
                        .font(.headline.bold())
                        .foregroundStyle(isEmpty ? MotraTheme.secondaryLabel : MotraTheme.primaryLabelInverted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(isEmpty ? MotraTheme.groupedSecondary : MotraTheme.primaryBackgroundInverted, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
            }
            .padding()
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("Paste CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
