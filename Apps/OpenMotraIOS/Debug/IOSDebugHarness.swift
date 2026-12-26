#if DEBUG
import Foundation
import SwiftUI
import OpenMotraDomain

@MainActor
enum IOSDebugHarness {
    static var suppressesAutoHealthSetup: Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--show-health-setup") { return false }
        return args.contains { $0.hasPrefix("--") }
    }

    static func runIfRequested(
        appState: OpenMotraAppState,
        selectedTab: Binding<AppTab>,
        showGenerateSheet: Binding<Bool>
    ) async {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--verify-deep-sync") {
            await runHardwareDeepSyncVerification(appState: appState, selectedTab: selectedTab)
            return
        }
        if args.contains("--show-health-setup") {
            await appState.waitUntilLoaded()
            appState.showHealthSetupSheet = true
            return
        }
        if args.contains("--verify-health-sim") {
            await appState.waitUntilLoaded()
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            let authorized = await appState.connectAppleHealth()
            let report: [String: Any] = [
                "ok": true,
                "isSupported": appState.healthKit.isSupported,
                "connectionState": appState.healthKit.connectionState.rawValue,
                "authorized": authorized,
                "canWriteWorkouts": appState.healthKit.writeCapabilities.workouts,
                "canWriteEnergy": appState.healthKit.writeCapabilities.energy,
                "canWriteHeartRate": appState.healthKit.writeCapabilities.heartRate,
                "canWriteBodyMass": appState.healthKit.writeCapabilities.bodyMass,
                "timestamp": ISO8601DateFormatter().string(from: Date()),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
                try? data.write(to: docs.appendingPathComponent("sim_health_report.json"), options: .atomic)
            }
            return
        }

        await appState.waitUntilLoaded()

        if args.contains("--dark") {
            appState.appearanceMode = .dark
        } else if args.contains("--light") {
            appState.appearanceMode = .light
        }
        if let idx = args.firstIndex(of: "--accent"), idx + 1 < args.count,
           let preset = AppAccentColor(rawValue: args[idx + 1].lowercased()) {
            appState.preferences.accentColor = preset
            MotraTheme.selectedAccent = preset
        }
        if args.contains("--lbs") {
            appState.preferredUnit = .lbs
        }
        if args.contains("--db-combined") {
            appState.preferences.dumbbellDisplayMode = .combined
        }
        if args.contains("--demo-seed") && appState.sessions.count < 5 {
            await appState.loadSampleHistory()
        }
        if args.contains("--open-health-settings") || args.contains("--open-settings") {
            selectedTab.wrappedValue = .workout
            try? await Task.sleep(nanoseconds: 250_000_000)
            appState.showSettingsSheet = true
            return
        }
        if args.contains("--open-generate") {
            selectedTab.wrappedValue = .workout
            try? await Task.sleep(nanoseconds: 200_000_000)
            showGenerateSheet.wrappedValue = true
            return
        }
        if args.contains("--open-active-workout") {
            let tpl = appState.templates.first ?? appState.suggestedWorkout
            appState.requestStartWorkout(from: tpl)
            if args.contains("--with-rest") {
                appState.startRestTimer(seconds: 95)
            }
            return
        }
        if args.contains("--open-latest-workout") {
            selectedTab.wrappedValue = .feed
            try? await Task.sleep(nanoseconds: 250_000_000)
            appState.selectedHistorySession = appState.sessions.first(where: { !$0.isCardioOnly }) ?? appState.sessions.first
            return
        }
        if args.contains("--open-exercise-search") {
            selectedTab.wrappedValue = .library
            return
        }
        if args.contains("--open-exercise-detail") || args.contains("--open-exercise-trends") {
            selectedTab.wrappedValue = .trends
            return
        }
        if args.contains("--open-gyms") || args.contains("--open-ai-settings") {
            selectedTab.wrappedValue = .workout
            try? await Task.sleep(nanoseconds: 250_000_000)
            appState.showSettingsSheet = true
            return
        }
        if let idx = args.firstIndex(of: "--tab"), idx + 1 < args.count {
            switch args[idx + 1] {
            case "train", "workout": selectedTab.wrappedValue = .workout
            case "feed", "history": selectedTab.wrappedValue = .feed
            case "trends", "stats", "explore", "recovery": selectedTab.wrappedValue = .trends
            case "library", "exercises", "you", "account": selectedTab.wrappedValue = .library
            default: break
            }
        }
    }

    private static func runHardwareDeepSyncVerification(
        appState: OpenMotraAppState,
        selectedTab: Binding<AppTab>
    ) async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let initialSessionCount = appState.sessions.count
        appState.pushSyncContextToWatch()

        var receivedWatchLiveActive = false
        var receivedWatchLiveSets = 0
        let watchDeadline = Date().addingTimeInterval(24.0)
        while Date() < watchDeadline {
            if let live = appState.watchSync.watchLiveState {
                if live.isActive { receivedWatchLiveActive = true }
                if live.totalCompletedSets >= 1 {
                    receivedWatchLiveSets = live.totalCompletedSets
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        if receivedWatchLiveSets >= 1 {
            appState.attachToLiveWatchWorkout()
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let exID = appState.activeWorkout?.exercises.first?.exerciseID ?? "machine_chest_press"
            appState.addEmptySet(to: exID)
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            await appState.finishActiveWorkout(save: false)
        }

        selectedTab.wrappedValue = .workout
        try? await Task.sleep(nanoseconds: 400_000_000)
        appState.showSettingsSheet = true
        let selfTestDeadline = Date().addingTimeInterval(10.0)
        while Date() < selfTestDeadline {
            if appState.watchSync.lastSelfTestCompletedSessionTitle == "__openmotra_sync_selftest__" {
                break
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        let report: [String: Any] = [
            "ok": true,
            "initialRealSessionCount": initialSessionCount,
            "finalRealSessionCount": appState.sessions.count,
            "templatesPushed": appState.templates.count,
            "isPaired": appState.watchSync.isPaired,
            "isWatchAppInstalled": appState.watchSync.linkState.isAppInstalled,
            "isReachable": appState.watchSync.isReachable,
            "linkState": appState.watchSync.linkState.statusText,
            "receivedWatchLiveActive": receivedWatchLiveActive,
            "receivedWatchLiveSets": receivedWatchLiveSets,
            "pushedIPhoneEditBack": receivedWatchLiveSets >= 1,
            "receivedTransferUserInfoSelfTest": appState.watchSync.lastSelfTestCompletedSessionTitle == "__openmotra_sync_selftest__",
            "selfTestSets": appState.watchSync.lastSelfTestCompletedSets,
            "lastPingLatencyMs": appState.watchSync.lastPingLatencyMs ?? -1,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: docs.appendingPathComponent("ios_deep_sync_report.json"), options: .atomic)
        }
        appState.showSettingsSheet = false
    }
}
#endif
