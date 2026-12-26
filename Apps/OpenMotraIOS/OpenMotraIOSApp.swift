import SwiftUI
import OpenMotraDomain

enum AppTab: String, CaseIterable, Hashable, Identifiable {
    case workout
    case feed
    case trends
    case library

    var id: String { rawValue }
}

@main
struct OpenMotraIOSApp: App {
    @State private var appState = OpenMotraAppState.shared

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(appState)
                .preferredColorScheme(appState.preferredColorScheme)
                .tint(MotraTheme.accent)
        }
    }
}

struct RootTabView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .workout
    @State private var showGenerateSheet = false
    #if DEBUG
    @State private var didApplyDebugArgs = false
    #endif

    var body: some View {
        @Bindable var state = appState

        rootTabContainer
            .onAppear {
                appState.syncWindowUserInterfaceStyle()
            }
            .onChange(of: appState.appearanceMode) { _, _ in
                appState.syncWindowUserInterfaceStyle()
            }
            .fullScreenCover(isPresented: $state.isWorkoutSheetPresented) {
                ActiveWorkoutView()
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
            }
            .sheet(isPresented: $state.showSettingsSheet) {
                SettingsRootSheet()
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .tint(MotraTheme.accent)
            }
            .sheet(isPresented: $showGenerateSheet) {
                GenerateWorkoutSheet()
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .tint(MotraTheme.accent)
            }
            .sheet(isPresented: $state.showPerceivedExertionSheet, onDismiss: {
                if appState.pendingFinishWorkout != nil {
                    Task { await appState.completeFinishWithExertion(rpe: nil, notes: nil) }
                }
            }) {
                PerceivedExertionSheet()
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .presentationDetents([.height(360)])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: Binding(
                get: { appState.showWorkoutSummarySheet ? appState.lastCompletedWorkoutSummary : nil },
                set: { if $0 == nil { appState.showWorkoutSummarySheet = false } }
            )) { summary in
                WorkoutSummarySheet(session: summary)
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
            }
            .sheet(item: $state.selectedHistorySession) { session in
                WorkoutDetailSheet(session: session)
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
            }
            .sheet(isPresented: $state.showHealthSetupSheet, onDismiss: {
                Task { await appState.dismissHealthSetup() }
            }) {
                AppleHealthSetupSheet()
                    .environment(appState)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .alert("Workout in Progress", isPresented: $state.showReplaceActiveWorkoutAlert) {
                Button("Resume Current") {
                    appState.cancelReplaceActiveWorkout()
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        appState.resumeActiveWorkout()
                    }
                }
                Button("Replace", role: .destructive) {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        appState.confirmReplaceActiveWorkout()
                    }
                }
                Button("Cancel", role: .cancel) {
                    appState.cancelReplaceActiveWorkout()
                }
            } message: {
                Text("Start a new workout and discard the current one?")
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    appState.watchSync.refreshAndSyncNow()
                    Task { await appState.syncAppleHealth(force: false) }
                }
            }
            #if DEBUG
            .task {
                guard !didApplyDebugArgs else { return }
                didApplyDebugArgs = true
                await IOSDebugHarness.runIfRequested(
                    appState: appState,
                    selectedTab: $selectedTab,
                    showGenerateSheet: $showGenerateSheet
                )
            }
            #endif
    }

    @ViewBuilder
    private var rootTabContainer: some View {
        if #available(iOS 26.1, *) {
            TabView(selection: $selectedTab) {
                Tab("Workout", systemImage: "dumbbell.fill", value: AppTab.workout) {
                    WorkoutTabView(showGenerateSheet: $showGenerateSheet)
                }
                Tab("History", systemImage: "list.bullet.rectangle.portrait", value: AppTab.feed) {
                    FeedTabView()
                }
                Tab("Trends", systemImage: "chart.bar.fill", value: AppTab.trends) {
                    TrendsTabView()
                }
                Tab("Library", systemImage: "square.grid.2x2.fill", value: AppTab.library) {
                    ExerciseBrowserView(isRootTab: true)
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: appState.activeWorkout != nil && !appState.isWorkoutSheetPresented) {
                if let active = appState.activeWorkout {
                    MinimizedWorkoutBanner(title: active.title) {
                        appState.resumeActiveWorkout()
                    }
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                WorkoutTabView(showGenerateSheet: $showGenerateSheet)
                    .tabItem { Label("Workout", systemImage: "dumbbell.fill") }
                    .tag(AppTab.workout)

                FeedTabView()
                    .tabItem { Label("History", systemImage: "list.bullet.rectangle.portrait") }
                    .tag(AppTab.feed)

                TrendsTabView()
                    .tabItem { Label("Trends", systemImage: "chart.bar.fill") }
                    .tag(AppTab.trends)

                ExerciseBrowserView(isRootTab: true)
                    .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                    .tag(AppTab.library)
            }
            .overlay(alignment: .bottom) {
                if let active = appState.activeWorkout, !appState.isWorkoutSheetPresented {
                    MinimizedWorkoutBanner(title: active.title) {
                        appState.resumeActiveWorkout()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 58)
                }
            }
        }
    }
}

private struct MinimizedWorkoutBanner: View {
    @Environment(OpenMotraAppState.self) private var appState
    let title: String
    let onResume: () -> Void

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 10) {
                Circle()
                    .fill(MotraTheme.green)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .lineLimit(1)
                Spacer()
                Text(MotraTheme.formatClockSmart(appState.activeWorkoutElapsedSeconds))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(MotraTheme.secondaryLabel)
                Text("Resume")
                    .font(.caption.bold())
                    .foregroundStyle(MotraTheme.accentInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MotraTheme.accent, in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(MotraTheme.elevatedSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
