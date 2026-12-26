import SwiftUI
import HealthKit
import WatchKit
import OpenMotraDomain

/// Kinetic Slate Apple Watch OLED Design Palette with synced user-selected Accent Color.
enum WatchMotraPalette {
    @MainActor
    static var accent: Color {
        switch WatchMotionWorkoutManager.shared.preferences.accentColor {
        case .amber: return Color(red: 0xF0 / 255.0, green: 0xB4 / 255.0, blue: 0x3C / 255.0)
        case .blue: return Color(red: 0x4D / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)
        case .emerald: return Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0)
        case .coral: return Color(red: 0xF8 / 255.0, green: 0x71 / 255.0, blue: 0x71 / 255.0)
        case .bronze: return Color(red: 0xC9 / 255.0, green: 0x97 / 255.0, blue: 0x6E / 255.0)
        case .graphite: return Color(red: 0xE2 / 255.0, green: 0xE8 / 255.0, blue: 0xF0 / 255.0)
        }
    }

    @MainActor
    static var accentInk: Color {
        Color(red: 0x10 / 255.0, green: 0x12 / 255.0, blue: 0x15 / 255.0)
    }

 /// Unified Kinetic Slate Watch accents (replaces legacy purple walls)
    @MainActor static var purple: Color { accent }
    @MainActor static var berry: Color { accent }
    static let waveBlue = Color(red: 0x4D / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)
    static let lilacText = Color(red: 0x4D / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)
    static let purpleCardTop = Color(red: 0x17 / 255.0, green: 0x1D / 255.0, blue: 0x26 / 255.0)
    static let purpleCardBottom = Color(red: 0x12 / 255.0, green: 0x16 / 255.0, blue: 0x1E / 255.0)
    static let purpleBadgeFill = Color(red: 0x17 / 255.0, green: 0x29 / 255.0, blue: 0x3E / 255.0)
    static let purpleCard = Color(red: 0x15 / 255.0, green: 0x1A / 255.0, blue: 0x22 / 255.0)
    static let purpleTintText = Color(red: 0x4D / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)

 /// Neutral Watch OLED surfaces
    static let darkSurface = Color(red: 0x15 / 255.0, green: 0x19 / 255.0, blue: 0x20 / 255.0)
    static let darkControlCircle = Color(red: 0x1E / 255.0, green: 0x24 / 255.0, blue: 0x2E / 255.0)
    static let subtleInk = Color(red: 0x9A / 255.0, green: 0xA4 / 255.0, blue: 0xB2 / 255.0)

 /// Rest & completion greens
    static let green = Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0)
    static let emeraldTop = Color(red: 0x07 / 255.0, green: 0x3D / 255.0, blue: 0x22 / 255.0)
    static let emeraldMid = Color(red: 0x05 / 255.0, green: 0x25 / 255.0, blue: 0x15 / 255.0)
    static let emeraldBottom = Color(red: 0x03 / 255.0, green: 0x10 / 255.0, blue: 0x09 / 255.0)

 /// Effort / RPE crimson
    static let crimsonTop = Color(red: 0x4A / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0)
    static let crimsonMid = Color(red: 0x2B / 255.0, green: 0x0B / 255.0, blue: 0x0B / 255.0)
    static let crimsonBottom = Color(red: 0x10 / 255.0, green: 0x05 / 255.0, blue: 0x05 / 255.0)

    static let red = Color(red: 0xF8 / 255.0, green: 0x71 / 255.0, blue: 0x71 / 255.0)
    static let amber = Color(red: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0)
    static let amberCardTop = Color(red: 0x2B / 255.0, green: 0x1C / 255.0, blue: 0x09 / 255.0)
    static let amberCardBottom = Color(red: 0x1A / 255.0, green: 0x11 / 255.0, blue: 0x05 / 255.0)
    static let amberTrack = Color(red: 0x3A / 255.0, green: 0x25 / 255.0, blue: 0x0A / 255.0)
    @MainActor static var bronze: Color { accent }
    static let templateBlueBg = Color(red: 0x0B / 255.0, green: 0x25 / 255.0, blue: 0x3D / 255.0)
    static let templateBlueFg = Color(red: 0x4D / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)
    static let neonLime = Color(red: 0xF0 / 255.0, green: 0xB4 / 255.0, blue: 0x3C / 255.0)

 /// Rich dark inactive HR zone segment colors (matching Motra Watch Metrics screen).
    static let zoneInactiveColors: [Color] = [
        Color(red: 0.06, green: 0.24, blue: 0.44), // Zone 1 Deep Blue
        Color(red: 0.01, green: 0.39, blue: 0.41), // Zone 2 Deep Teal
        Color(red: 0.30, green: 0.46, blue: 0.04), // Zone 3 Olive Lime
        Color(red: 0.42, green: 0.24, blue: 0.04), // Zone 4 Deep Amber
        Color(red: 0.40, green: 0.05, blue: 0.12), // Zone 5 Deep Burgundy
    ]

 /// Vivid active HR zone pill colors.
    static let zoneActiveColors: [Color] = [
        Color(red: 0.16, green: 0.56, blue: 0.96), // Zone 1 Bright Blue
        Color(red: 0.08, green: 0.78, blue: 0.80), // Zone 2 Bright Teal
        Color(red: 0.65, green: 1.00, blue: 0.02), // Zone 3 Neon Lime
        Color(red: 0.98, green: 0.55, blue: 0.09), // Zone 4 Vivid Orange
        Color(red: 0.95, green: 0.18, blue: 0.25), // Zone 5 Vivid Red
    ]

    static let plumCardGradient = LinearGradient(
        colors: [purpleCardTop, purpleCardBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static let amberCardGradient = LinearGradient(
        colors: [amberCardTop, amberCardBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static let emeraldGradient = LinearGradient(
        colors: [emeraldTop, emeraldMid, emeraldBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static let crimsonGradient = LinearGradient(
        colors: [crimsonTop, crimsonMid, crimsonBottom],
        startPoint: .top,
        endPoint: .bottom
    )
}

struct ZoneIndicatorTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Iconic Motra 5-bar motion waveform glyph.
struct WatchMotraWave: View {
    var color: Color = WatchMotraPalette.lilacText
    var height: CGFloat = 15
    var weights: [CGFloat] = [0.38, 0.74, 1.0, 0.74, 0.38]

    var body: some View {
        HStack(spacing: max(1.6, height * 0.13)) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(color)
                    .frame(width: max(2.0, height * 0.145), height: max(3.5, height * w))
            }
        }
        .frame(height: height)
    }
}

/// OpenMotra top-right circular auto-detection glyph:
/// - Freeform: blue tinted circle + waveform + magnifier
/// - Template: deep blue circle + vivid blue waveform
/// - Manual: muted dark circle + gray waveform
struct WatchAutoDetectBadgeGlyph: View {
    let mode: AutoDetectionMode

    var body: some View {
        switch mode {
        case .freeform:
            ZStack {
                Circle()
                    .fill(WatchMotraPalette.purpleBadgeFill)
                    .frame(width: 34, height: 34)
                WatchMotraWave(color: WatchMotraPalette.lilacText, height: 15, weights: [0.40, 0.78, 1.0, 0.70, 0.35])
                    .offset(x: -1.5, y: -0.5)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 8.5, weight: .black))
                    .foregroundStyle(WatchMotraPalette.lilacText)
                    .padding(1.5)
                    .background(WatchMotraPalette.purpleBadgeFill, in: Circle())
                    .offset(x: 6.5, y: 5.5)
            }
        case .template:
            ZStack {
                Circle()
                    .fill(WatchMotraPalette.templateBlueBg)
                    .frame(width: 34, height: 34)
                WatchMotraWave(color: WatchMotraPalette.templateBlueFg, height: 16, weights: [0.40, 0.78, 1.0, 0.78, 0.40])
            }
        case .manual:
            ZStack {
                Circle()
                    .fill(WatchMotraPalette.darkControlCircle)
                    .frame(width: 34, height: 34)
                WatchMotraWave(color: Color(white: 0.50), height: 15, weights: [0.38, 0.72, 1.0, 0.72, 0.38])
            }
        }
    }
}

/// OpenMotra top-left Metrics -> Exercises stacked-cards icon (matches Watch toolbar).
struct WatchStackedCardsGlyph: View {
    var body: some View {
        VStack(spacing: 1.5) {
            Capsule()
                .fill(Color.white.opacity(0.55))
                .frame(width: 9, height: 1.4)
            Capsule()
                .fill(Color.white.opacity(0.80))
                .frame(width: 12, height: 1.5)
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(Color.white, lineWidth: 1.7)
                .frame(width: 14, height: 10.5)
        }
    }
}

/// Handles `HKHealthStore.startWatchApp(with:)` launches triggered when the user starts a workout on iPhone.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            WatchMotionWorkoutManager.shared.handleRemoteWorkoutLaunch(configuration: workoutConfiguration)
        }
    }
}

@main
struct OpenMotraWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate
    @State private var manager = WatchMotionWorkoutManager.shared

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(manager)
                .tint(WatchMotraPalette.accent)
        }
    }
}

struct WatchRootView: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.scenePhase) private var scenePhase
 /// Motra's 3-tab active workout pager always lands on the center page (Tab 1 of 3).
    @State private var selectedPage = 1
    @State private var showMetricsPreview = false
    #if DEBUG
    @State private var didApplyDebugArgs = false
    #endif

    var body: some View {
        Group {
            if manager.isWorkoutActive {
                WatchActiveWorkoutPager(
                    selectedPage: $selectedPage,
                    initialShowMetrics: showMetricsPreview
                )
            } else {
                WatchLauncherView()
            }
        }
        .sheet(item: Binding(
            get: { manager.lastWorkoutSummary },
            set: { manager.lastWorkoutSummary = $0 }
        )) { summary in
            WatchWorkoutSummarySheet(summary: summary)
                .environment(manager)
        }
        .onChange(of: manager.isWorkoutActive) { _, active in
            #if DEBUG
            let isPreviewLaunch = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--preview-") }
            if active && !isPreviewLaunch {
                selectedPage = 1
            }
            #else
            if active {
                selectedPage = 1
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                manager.requestImmediatePhoneSync()
            }
        }
        .task {
            manager.requestImmediatePhoneSync()
            #if DEBUG
            let isPreviewLaunch = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--preview-") }
            if !isPreviewLaunch {
                await manager.requestHealthAuthorizationIfNeeded()
            }
            guard !didApplyDebugArgs else { return }
            didApplyDebugArgs = true
            await WatchDebugHarness.runIfRequested(
                manager: manager,
                selectedPage: $selectedPage,
                showMetrics: $showMetricsPreview
            )
            #else
            await manager.requestHealthAuthorizationIfNeeded()
            #endif
        }
    }
}
