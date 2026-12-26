import SwiftUI
import UIKit
import OpenMotraDomain

/// Reactive accent palette store so choosing an accent color in Settings re-themes every view live.
@MainActor
@Observable
final class MotraAccentStore {
    static let shared = MotraAccentStore()
    var accent: AppAccentColor = .amber
}

/// OpenMotra Kinetic Slate Design System (Near-40 Craft):
/// Deep graphite dark canvas (#0D1014), crisp hairline cards (#151920 / #FFFFFF),
/// user-selectable primary accent (default Amber #F0B43C), and dedicated Ice Blue auto-detect wave.
enum MotraTheme {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    private static func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1.0) -> UIColor {
        UIColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: a)
    }

 // MARK: - Selectable Accent Palette
    @MainActor
    static var selectedAccent: AppAccentColor {
        get { MotraAccentStore.shared.accent }
        set { MotraAccentStore.shared.accent = newValue }
    }

    static func accentColor(for preset: AppAccentColor) -> Color {
        switch preset {
        case .amber:
            return adaptive(light: rgb(0xB8, 0x79, 0x14), dark: rgb(0xF0, 0xB4, 0x3C))
        case .blue:
            return adaptive(light: rgb(0x02, 0x84, 0xC7), dark: rgb(0x4D, 0xA8, 0xFF))
        case .emerald:
            return adaptive(light: rgb(0x15, 0x80, 0x3D), dark: rgb(0x34, 0xD3, 0x99))
        case .coral:
            return adaptive(light: rgb(0xDC, 0x26, 0x26), dark: rgb(0xF8, 0x71, 0x71))
        case .bronze:
            return adaptive(light: rgb(0x9A, 0x6B, 0x4A), dark: rgb(0xC9, 0x97, 0x6E))
        case .graphite:
            return adaptive(light: rgb(0x18, 0x18, 0x1B), dark: rgb(0xE2, 0xE8, 0xF0))
        }
    }

    static func accentSoftColor(for preset: AppAccentColor) -> Color {
        switch preset {
        case .amber:
            return adaptive(light: rgb(0xB8, 0x79, 0x14, 0.13), dark: rgb(0xF0, 0xB4, 0x3C, 0.16))
        case .blue:
            return adaptive(light: rgb(0x02, 0x84, 0xC7, 0.13), dark: rgb(0x4D, 0xA8, 0xFF, 0.16))
        case .emerald:
            return adaptive(light: rgb(0x15, 0x80, 0x3D, 0.13), dark: rgb(0x34, 0xD3, 0x99, 0.16))
        case .coral:
            return adaptive(light: rgb(0xDC, 0x26, 0x26, 0.13), dark: rgb(0xF8, 0x71, 0x71, 0.16))
        case .bronze:
            return adaptive(light: rgb(0x9A, 0x6B, 0x4A, 0.13), dark: rgb(0xC9, 0x97, 0x6E, 0.17))
        case .graphite:
            return adaptive(light: rgb(0x18, 0x18, 0x1B, 0.11), dark: rgb(0xE2, 0xE8, 0xF0, 0.16))
        }
    }

    static func accentInkColor(for preset: AppAccentColor) -> Color {
        switch preset {
        case .amber, .blue, .emerald, .coral, .bronze, .graphite:
            return adaptive(light: .white, dark: rgb(0x10, 0x12, 0x15))
        }
    }

    static func accentGradientColors(for preset: AppAccentColor, isDark: Bool) -> [Color] {
        switch preset {
        case .amber:
            return isDark ? [Color(red: 0.85, green: 0.61, blue: 0.15), Color(red: 0.96, green: 0.78, blue: 0.41)]
                          : [Color(red: 0.60, green: 0.39, blue: 0.04), Color(red: 0.79, green: 0.54, blue: 0.12)]
        case .blue:
            return isDark ? [Color(red: 0.18, green: 0.53, blue: 0.88), Color(red: 0.42, green: 0.74, blue: 1.0)]
                          : [Color(red: 0.01, green: 0.42, blue: 0.68), Color(red: 0.12, green: 0.58, blue: 0.86)]
        case .emerald:
            return isDark ? [Color(red: 0.12, green: 0.67, blue: 0.48), Color(red: 0.32, green: 0.86, blue: 0.66)]
                          : [Color(red: 0.07, green: 0.42, blue: 0.20), Color(red: 0.14, green: 0.60, blue: 0.32)]
        case .coral:
            return isDark ? [Color(red: 0.84, green: 0.30, blue: 0.32), Color(red: 0.98, green: 0.50, blue: 0.50)]
                          : [Color(red: 0.70, green: 0.12, blue: 0.12), Color(red: 0.88, green: 0.25, blue: 0.25)]
        case .bronze:
            return isDark ? [Color(red: 0.66, green: 0.47, blue: 0.32), Color(red: 0.84, green: 0.64, blue: 0.48)]
                          : [Color(red: 0.48, green: 0.32, blue: 0.20), Color(red: 0.66, green: 0.46, blue: 0.32)]
        case .graphite:
            return isDark ? [Color(red: 0.60, green: 0.64, blue: 0.70), Color(red: 0.84, green: 0.87, blue: 0.91)]
                          : [Color(red: 0.18, green: 0.20, blue: 0.24), Color(red: 0.32, green: 0.35, blue: 0.40)]
        }
    }

    @MainActor static var accent: Color { accentColor(for: MotraAccentStore.shared.accent) }
    @MainActor static var accentSoft: Color { accentSoftColor(for: MotraAccentStore.shared.accent) }
    @MainActor static var accentInk: Color { accentInkColor(for: MotraAccentStore.shared.accent) }

 // MARK: - Canonical Kinetic Slate Surface Hierarchy
    static let primaryBackground = adaptive(light: rgb(0xF3, 0xF3, 0xF0), dark: rgb(0x0D, 0x10, 0x14))
    static let groupedPrimary = adaptive(light: .white, dark: rgb(0x15, 0x19, 0x20))
    static let groupedSecondary = adaptive(light: rgb(0xE9, 0xEA, 0xE6), dark: rgb(0x1E, 0x24, 0x2E))
    static let insetDiagramSurface = adaptive(light: rgb(0xF0, 0xF1, 0xED), dark: rgb(0x11, 0x15, 0x1B))
    static let elevatedSurface = adaptive(light: .white, dark: rgb(0x28, 0x30, 0x3D))
    static let primaryBackgroundInverted = adaptive(light: rgb(0x12, 0x16, 0x1C), dark: rgb(0xF2, 0xF4, 0xF7))
    static let cardHairline = adaptive(light: rgb(0x12, 0x16, 0x1C, 0.08), dark: rgb(0xE2, 0xE8, 0xF0, 0.08))

 // MARK: - Labels & Fills
    static let primaryLabel = adaptive(light: rgb(0x12, 0x16, 0x1C), dark: rgb(0xF2, 0xF4, 0xF7))
    static let primaryLabelInverted = adaptive(light: .white, dark: rgb(0x0D, 0x10, 0x14))
    static let secondaryLabel = adaptive(light: rgb(0x52, 0x5D, 0x6D), dark: rgb(0x9A, 0xA4, 0xB2))
    static let tertiaryLabel = adaptive(light: rgb(0x83, 0x8E, 0x9E), dark: rgb(0x64, 0x70, 0x82))
    static let quaternaryLabel = adaptive(light: rgb(0x12, 0x16, 0x1C, 0.10), dark: rgb(0xE2, 0xE8, 0xF0, 0.10))

    static let primaryFill = adaptive(light: rgb(0x12, 0x16, 0x1C, 0.08), dark: rgb(0xE2, 0xE8, 0xF0, 0.10))
    static let secondaryFill = adaptive(light: rgb(0x12, 0x16, 0x1C, 0.06), dark: rgb(0xE2, 0xE8, 0xF0, 0.08))
    static let tertiaryFill = adaptive(light: rgb(0x12, 0x16, 0x1C, 0.04), dark: rgb(0xE2, 0xE8, 0xF0, 0.06))

 // MARK: - Unified Domain Accents (User Accent + Dedicated Auto-Detect Blue Wave)
    @MainActor static var berry: Color { accent }
    @MainActor static var berrySoft: Color { accentSoft }
    @MainActor static var bronze: Color { accent }
    @MainActor static var bronzeSoft: Color { accentSoft }

 /// Ice Blue: exclusively auto-detected waveform indicator and Watch live connection.
    static let motraBlue = adaptive(light: rgb(0x02, 0x84, 0xC7), dark: rgb(0x4D, 0xA8, 0xFF))
    static let motraBlueSoft = adaptive(light: rgb(0x02, 0x84, 0xC7, 0.12), dark: rgb(0x4D, 0xA8, 0xFF, 0.16))

 /// Active uncompleted set highlight wash matching the user's chosen accent.
    @MainActor static var activeRowBlue: Color { accentSoft }

 /// System & Domain Functional Colors
    static let green = adaptive(light: rgb(0x16, 0x93, 0x4A), dark: rgb(0x34, 0xD3, 0x99))
    static let greenSoft = adaptive(light: rgb(0x16, 0x93, 0x4A, 0.12), dark: rgb(0x34, 0xD3, 0x99, 0.16))

    static let recoveryGreen = Color(red: 0x4A / 255.0, green: 0xA7 / 255.0, blue: 0x3B / 255.0)
    static let recoveryDarkGreen = Color(red: 0x27 / 255.0, green: 0x73 / 255.0, blue: 0x38 / 255.0)
    static let recoveryOrange = Color(red: 0xE5 / 255.0, green: 0x91 / 255.0, blue: 0x19 / 255.0)
    static let recoveryDarkOrange = Color(red: 0xDF / 255.0, green: 0x71 / 255.0, blue: 0x0C / 255.0)
    static let recoveryRed = Color(red: 0xE0 / 255.0, green: 0x57 / 255.0, blue: 0x4F / 255.0)
    static let recoveryDarkRed = Color(red: 0xDA / 255.0, green: 0x36 / 255.0, blue: 0x2D / 255.0)

    static let restOrange = adaptive(light: rgb(0xD9, 0x77, 0x06), dark: rgb(0xF5, 0x9E, 0x0B))
    static let restOrangeSoft = adaptive(light: rgb(0xD9, 0x77, 0x06, 0.15), dark: rgb(0xF5, 0x9E, 0x0B, 0.22))
    static let restTeal = adaptive(light: rgb(0x02, 0x84, 0xC7), dark: rgb(0x4D, 0xA8, 0xFF))
    static let tagCyan = adaptive(light: rgb(0x02, 0x84, 0xC7), dark: rgb(0x4D, 0xA8, 0xFF))
    static let heartRed = adaptive(light: rgb(0xDC, 0x26, 0x26), dark: rgb(0xF8, 0x71, 0x71))
    static let streakNeon = adaptive(light: rgb(0x16, 0x93, 0x4A), dark: rgb(0x34, 0xD3, 0x99))

 // Workout Calendar markers
    @MainActor static var calendarInternal: Color { accent }
    static let calendarExternal = adaptive(light: rgb(0x02, 0x84, 0xC7), dark: rgb(0x4D, 0xA8, 0xFF))
    static let calendarMissed = Color(red: 0xF8 / 255.0, green: 0x71 / 255.0, blue: 0x71 / 255.0)

 // MARK: - Backwards-Compatible Token Aliases
    static var canvas: Color { primaryBackground }
    static var card: Color { groupedPrimary }
    static var pillFill: Color { groupedSecondary }
    static var hairline: Color { quaternaryLabel }
    static var primaryInk: Color { primaryLabel }
    static var secondaryInk: Color { secondaryLabel }
    static var ctaFill: Color { primaryBackgroundInverted }
    static var ctaInk: Color { primaryLabelInverted }
    @MainActor static var purple: Color { accent }
    @MainActor static var purpleSoft: Color { accentSoft }
    static var amber: Color { recoveryOrange }
    static var red: Color { recoveryRed }

 // MARK: - Semantic Helpers & Formatting
    static func stageColor(_ stage: RecoveryStage) -> Color {
        switch stage {
        case .recovered: return recoveryGreen
        case .moderate: return recoveryOrange
        case .fatigued: return recoveryRed
        }
    }

    static func readinessColor(_ pct: Double) -> Color {
        if pct >= 80 { return recoveryGreen }
        if pct >= 45 { return recoveryOrange }
        return recoveryRed
    }

    static func formatRest(_ seconds: TimeInterval?) -> String {
        guard let secs = seconds, secs.isFinite, secs > 0 else { return "-" }
        let clamped = min(Double(Int.max / 2), secs)
        let total = Int(clamped.rounded())
        let m = total / 60
        let s = total % 60
        if m == 0 { return "\(s)s" }
        if s == 0 { return "\(m)m" }
        return "\(m)m \(s)s"
    }

    static func formatRestClock(_ seconds: TimeInterval?) -> String {
        guard let secs = seconds, secs.isFinite, secs > 0 else { return "-" }
        let total = Int(min(Double(Int.max / 2), secs).rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func formatClock(_ seconds: TimeInterval) -> String {
        HeartRateZones.formatClock(seconds, alwaysShowHours: true)
    }

 /// Formats MM:SS under 1 hour and H:MM:SS at >= 1 hour (in OpenMotra Active Workout clock).
    static func formatClockSmart(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(min(Double(Int.max / 2), seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private static let enUSLocale = Locale(identifier: "en_US")

    static func formatCount(_ value: Int) -> String {
        value.formatted(.number.locale(enUSLocale))
    }

    static func formatRoundedCount(_ value: Double) -> String? {
        guard value.isFinite, abs(value) < Double(Int.max / 2) else { return nil }
        return formatCount(Int(value.rounded()))
    }

    static func compactVolumeValue(_ value: Double) -> String {
        WeightUnit.formattedCompactValue(value)
    }

    static func compactVolume(_ kg: Double, unit: WeightUnit) -> String {
        unit.formattedCompactVolume(kg)
    }

    static func formatDurationMinutes(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "-" }
        let clamped = min(Double(Int.max / 2), seconds)
        let mins = Int((clamped / 60.0).rounded())
        guard mins > 0 else { return "-" }
        if mins >= 60 {
            let h = mins / 60
            let rem = mins % 60
            let hStr = formatCount(h)
            return rem == 0 ? "\(hStr)h" : "\(hStr)h \(rem)m"
        }
        return "\(mins) min"
    }

    static func formatDurationDetailed(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0m" }
        let total = Int(min(Double(Int.max / 2), seconds).rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        if m > 0 {
            return s > 0 ? "\(m)m \(s)s" : "\(m)m"
        }
        return "\(s)s"
    }
}

/// Kinetic Slate surface card with subtle hairline border on dark and light modes.
struct MotraCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var radius: CGFloat = 18
    var strokeColor: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(MotraTheme.groupedPrimary, in: shape)
            .overlay {
                shape.stroke(strokeColor ?? MotraTheme.cardHairline, lineWidth: strokeColor != nil ? 1.25 : 0.75)
            }
            .shadow(
                color: colorScheme == .light ? Color.black.opacity(0.03) : .clear,
                radius: colorScheme == .light ? 8 : 0,
                x: 0,
                y: colorScheme == .light ? 2 : 0
            )
    }
}

extension View {
    func motraCard(radius: CGFloat = 18, stroke: Color? = nil) -> some View {
        modifier(MotraCardModifier(radius: radius, strokeColor: stroke))
    }
}

/// Signature 5-bar kinetic audio-wave symbol matching Motra's auto-detect icon.
struct MotraWaveIcon: View {
    var color: Color = MotraTheme.motraBlue
    var height: CGFloat = 16
    var weights: [CGFloat] = [0.42, 0.78, 1.0, 0.72, 0.38]

    var body: some View {
        HStack(spacing: max(1.5, height * 0.12)) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(color)
                    .frame(width: max(2.0, height * 0.14), height: height * w)
            }
        }
        .frame(height: height)
    }
}

/// Geometric 3-row undulating wave brand emblem (clean-room recreation inspired by Motra's logo).
struct MotraKineticMark: View {
    var color: Color = .white
    var lineWidth: CGFloat = 3.0

    var body: some View {
        Canvas { context, size in
            let rows = 3
            let amp = size.height * 0.11
            for r in 0..<rows {
                let yBase = size.height * (0.24 + CGFloat(r) * 0.26)
                var path = Path()
                let steps = 40
                for s in 0...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    let x = t * size.width
                    let phase = r == 1 ? Double.pi : 0.0
                    let y = yBase + CGFloat(sin(Double(t) * .pi * 4.0 + phase)) * amp
                    if s == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
        }
    }
}

/// Exact Motra 270° muscle recovery arc gauge matching the official recovery asset.
struct MotraRecoveryArcGauge: View {
    let muscleName: String
    let percent: Int
    let stage: RecoveryStage
    var subtitle: String? = nil
    var size: CGFloat = 132

    private var arcColor: Color {
        MotraTheme.stageColor(stage)
    }

    private var statusLabel: String {
        switch stage {
        case .recovered: return "Ready"
        case .moderate: return "Moderate"
        case .fatigued: return "Fatigued"
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(
                    MotraTheme.groupedSecondary,
                    style: StrokeStyle(lineWidth: size * 0.085, lineCap: .round)
                )
                .rotationEffect(.degrees(135))

            Circle()
                .trim(from: 0, to: 0.75 * max(0.03, min(1.0, Double(percent) / 100.0)))
                .stroke(
                    LinearGradient(
                        colors: [arcColor.opacity(0.85), arcColor],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: size * 0.085, lineCap: .round)
                )
                .rotationEffect(.degrees(135))

            VStack(spacing: size * 0.015) {
                Text(muscleName)
                    .font(.system(size: max(10, size * 0.095), weight: .bold))
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("\(percent)%")
                    .font(.system(size: max(18, size * 0.22), weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Text(statusLabel)
                    .font(.system(size: max(9, size * 0.085), weight: .semibold))
                    .foregroundStyle(arcColor)
                if let sub = subtitle {
                    Text(sub)
                        .font(.system(size: max(8, size * 0.068)))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .lineLimit(1)
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

/// Clean horizontal green/gray set progress dashes matching Motra's exercise rows.
struct SetProgressPills: View {
    let completedCount: Int
    let totalCount: Int

    var body: some View {
        let count = max(1, min(8, max(completedCount, totalCount)))
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { idx in
                Capsule()
                    .fill(idx < completedCount ? MotraTheme.green : MotraTheme.primaryFill)
                    .frame(width: 14, height: 4)
            }
        }
    }
}

/// Safe, cached async workout photo thumbnail guarding against path traversal and main-thread JPEG decode.
struct WorkoutPhotoThumbnail: View {
    let filename: String
    let size: CGFloat
    let cornerRadius: CGFloat

    @State private var thumbnail: UIImage?
    private static let cache = NSCache<NSString, UIImage>()

    private var safeFilename: String? {
        let base = URL(fileURLWithPath: filename).lastPathComponent
        guard !base.isEmpty, base != ".", base != ".." else { return nil }
        return base
    }

    var body: some View {
        Group {
            if let img = thumbnail {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(MotraTheme.groupedSecondary)
                    .frame(width: size, height: size)
            }
        }
        .task(id: filename) {
            guard let safe = safeFilename else { return }
            let key = "\(safe)_\(Int(size))" as NSString
            if let cached = Self.cache.object(forKey: key) {
                thumbnail = cached
                return
            }
            let url = OpenMotraAppState.workoutPhotosDirectory.appendingPathComponent(safe)
            let pixelSize = CGSize(width: size * 3, height: size * 3)
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                guard let full = UIImage(contentsOfFile: url.path) else { return nil }
                return full.preparingThumbnail(of: pixelSize) ?? full
            }.value
            if let loaded {
                Self.cache.setObject(loaded, forKey: key)
                thumbnail = loaded
            }
        }
    }
}
