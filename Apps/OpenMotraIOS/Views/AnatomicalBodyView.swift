import SwiftUI
import OpenMotraDomain

/// Aggregated primary and secondary muscle profile for a workout session or single exercise.
struct WorkoutMuscleSummary: Sendable, Equatable {
    let primary: Set<MuscleGroup>
    let secondary: Set<MuscleGroup>
    let primaryLabels: [String]
    let secondaryLabels: [String]

    var isEmpty: Bool {
        primaryLabels.isEmpty && secondaryLabels.isEmpty
    }

    init(primaryOrdered: [MuscleGroup], secondaryOrdered: [MuscleGroup]) {
        let primarySet = Set(primaryOrdered)
        let filteredSecondary = secondaryOrdered.filter { !primarySet.contains($0) }
        self.primary = primarySet
        self.secondary = Set(filteredSecondary)

        let pLabels = Self.compactLabels(for: primaryOrdered)
        let pLabelSet = Set(pLabels)
        self.primaryLabels = pLabels
        self.secondaryLabels = Self.compactLabels(for: filteredSecondary).filter { !pLabelSet.contains($0) }
    }

    init(exercise: ExerciseDefinition) {
        self.init(primaryOrdered: exercise.primaryMuscles, secondaryOrdered: exercise.secondaryMuscles)
    }

    init(session: WorkoutSession, catalog: ExerciseCatalog) {
        var primaryCounts: [MuscleGroup: Int] = [:]
        var secondaryCounts: [MuscleGroup: Int] = [:]
        var firstPrimaryOrder: [MuscleGroup: Int] = [:]
        var firstSecondaryOrder: [MuscleGroup: Int] = [:]
        var orderCursor = 0

        let hasAnyCompleted = session.completedSetsCount > 0
        for exLog in session.exercises {
            guard let def = catalog.exercise(id: exLog.exerciseID) else { continue }
            let completedCount = exLog.sets.filter(\.isCompleted).count
            if hasAnyCompleted && completedCount == 0 { continue }
            let weight = max(1, hasAnyCompleted ? completedCount : exLog.sets.count)
            for m in def.primaryMuscles {
                primaryCounts[m, default: 0] += weight
                if firstPrimaryOrder[m] == nil {
                    firstPrimaryOrder[m] = orderCursor
                    orderCursor += 1
                }
            }
            for m in def.secondaryMuscles {
                secondaryCounts[m, default: 0] += weight
                if firstSecondaryOrder[m] == nil {
                    firstSecondaryOrder[m] = orderCursor
                    orderCursor += 1
                }
            }
        }

        let orderedPrimary = primaryCounts.keys.sorted { a, b in
            let ca = primaryCounts[a] ?? 0
            let cb = primaryCounts[b] ?? 0
            if ca != cb { return ca > cb }
            return (firstPrimaryOrder[a] ?? 0) < (firstPrimaryOrder[b] ?? 0)
        }
        let orderedSecondary = secondaryCounts.keys.sorted { a, b in
            let ca = secondaryCounts[a] ?? 0
            let cb = secondaryCounts[b] ?? 0
            if ca != cb { return ca > cb }
            return (firstSecondaryOrder[a] ?? 0) < (firstSecondaryOrder[b] ?? 0)
        }
        self.init(primaryOrdered: orderedPrimary, secondaryOrdered: orderedSecondary)
    }

    private static func compactLabel(for muscle: MuscleGroup) -> String {
        switch muscle {
        case .upperBack:
            return "Traps"
        case .frontDelts, .sideDelts, .rearDelts:
            return "Shoulders"
        case .core:
            return "Abs"
        default:
            return muscle.displayName
        }
    }

    private static func compactLabels(for muscles: [MuscleGroup]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for m in muscles {
            let label = compactLabel(for: m)
            if seen.insert(label).inserted {
                result.append(label)
            }
        }
        return result
    }
}

/// Render mode for `AnatomicalFigureCanvas`.
enum AnatomicalRenderMode {
    case highlight(primary: Set<MuscleGroup>, secondary: Set<MuscleGroup>)
    case recovery(map: [MuscleGroup: MuscleRecoveryStatus])
}

/// Clean-room vector front or rear anatomical figure with razor-sharp per-muscle gradient fills.
struct AnatomicalFigureCanvas: View {
    @Environment(\.colorScheme) private var colorScheme
    let isFront: Bool
    let mode: AnatomicalRenderMode
    var onSelectMuscle: ((MuscleGroup) -> Void)? = nil

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let regions = AnatomicalBodyGeometry.muscleRegions(isFront: isFront, in: size)
            let internalLines = AnatomicalBodyGeometry.internalLineworkPath(isFront: isFront, in: size)
            let silhouette = AnatomicalBodyGeometry.silhouettePath(isFront: isFront, in: size)

            ZStack {
                Canvas { context, canvasSize in
 // Layer 1: Razor-sharp per-muscle vertical gradient fills
                    for region in regions {
                        guard let colors = fillColors(for: region.id) else { continue }
                        let rect = region.path.boundingRect
                        guard !rect.isEmpty else { continue }
                        let gradient = Gradient(colors: colors)
                        context.fill(
                            region.path,
                            with: .linearGradient(
                                gradient,
                                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                            )
                        )
                    }

 // Layer 2: Crisp fine anatomical internal linework on top of fills
                    let internalStroke = isDark
                        ? Color.white.opacity(0.38)
                        : Color.black.opacity(0.24)
                    context.stroke(
                        internalLines,
                        with: .color(internalStroke),
                        style: StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round)
                    )

 // Layer 3: Outer anatomical silhouette stroke
                    let outerStroke = isDark
                        ? Color.white.opacity(0.48)
                        : Color.black.opacity(0.36)
                    context.stroke(
                        silhouette,
                        with: .color(outerStroke),
                        style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round)
                    )
                }

 // Layer 4: Optional interactive hit targets (Recovery tab)
                if let onSelectMuscle {
                    ForEach(regions) { region in
                        region.path
                            .fill(Color.clear)
                            .contentShape(region.path)
                            .onTapGesture {
                                if case let .recovery(map) = mode {
                                    onSelectMuscle(region.id.resolvedRecoveryMuscle(in: map))
                                } else {
                                    onSelectMuscle(region.id.primaryMuscleGroup)
                                }
                            }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func fillColors(for regionID: AnatomicalRegionID) -> [Color]? {
        switch mode {
        case let .highlight(primary, secondary):
            switch regionID.highlightRole(primary: primary, secondary: secondary) {
            case .primary:
                return MotraTheme.accentGradientColors(for: MotraTheme.selectedAccent, isDark: isDark)
            case .secondary:
                if isDark {
                    return [
                        Color(red: 0x3E / 255.0, green: 0x4A / 255.0, blue: 0x5C / 255.0),
                        Color(red: 0x5A / 255.0, green: 0x6A / 255.0, blue: 0x82 / 255.0),
                    ]
                } else {
                    return [
                        Color(red: 0x9A / 255.0, green: 0xA4 / 255.0, blue: 0xB2 / 255.0),
                        Color(red: 0xBD / 255.0, green: 0xC5 / 255.0, blue: 0xD0 / 255.0),
                    ]
                }
            case .none:
                return nil
            }

        case let .recovery(map):
            guard let status = regionID.recoveryStatus(from: map) else { return nil }
            switch status.stage {
            case .recovered:
                let alpha = isDark ? 0.80 : 0.76
                return [
                    MotraTheme.recoveryGreen.opacity(alpha),
                    MotraTheme.recoveryDarkGreen.opacity(alpha),
                ]
            case .moderate:
                let alpha = 0.86
                return [
                    MotraTheme.recoveryOrange.opacity(alpha),
                    MotraTheme.recoveryDarkOrange.opacity(alpha),
                ]
            case .fatigued:
                let alpha = 0.90
                return [
                    MotraTheme.recoveryRed.opacity(alpha),
                    MotraTheme.recoveryDarkRed.opacity(alpha),
                ]
            }
        }
    }
}

/// OpenMotra Workout Details & Feed inset card: Primary/Secondary capsule pills beside monochrome vector figures.
struct MuscleDetailsCard: View {
    let summary: WorkoutMuscleSummary
    var isInset: Bool = false
    var figureHeight: CGFloat = 248

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 20) {
                if !summary.primaryLabels.isEmpty {
                    pillGroup(title: "Primary", labels: summary.primaryLabels)
                }
                if !summary.secondaryLabels.isEmpty {
                    pillGroup(title: "Secondary", labels: summary.secondaryLabels)
                }
            }
            .frame(minWidth: 96, maxWidth: 124, alignment: .leading)

            Spacer(minLength: 4)

            HStack(spacing: 10) {
                AnatomicalFigureCanvas(
                    isFront: true,
                    mode: .highlight(primary: summary.primary, secondary: summary.secondary)
                )
                .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
                .frame(height: figureHeight)

                AnatomicalFigureCanvas(
                    isFront: false,
                    mode: .highlight(primary: summary.primary, secondary: summary.secondary)
                )
                .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
                .frame(height: figureHeight)
            }
        }
        .padding(isInset ? 16 : 20)
        .frame(maxWidth: .infinity)
        .background {
            if isInset {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(MotraTheme.insetDiagramSurface)
            }
        }
        .modifier(ConditionalMotraCard(enabled: !isInset, radius: 22))
    }

    private func pillGroup(title: String, labels: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(labels.prefix(3), id: \.self) { label in
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MotraTheme.primaryLabel.opacity(0.92))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(MotraTheme.groupedSecondary, in: Capsule())
                }
                if labels.count > 3 {
                    Text("+\(labels.count - 3) More")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .padding(.leading, 4)
                }
            }
        }
    }
}

private struct ConditionalMotraCard: ViewModifier {
    let enabled: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            content.motraCard(radius: radius)
        } else {
            content
        }
    }
}

/// Clean side-by-side interactive front & rear vector body map for the Recovery tab.
struct AnatomicalBodyView: View {
    var recovery: [MuscleGroup: MuscleRecoveryStatus] = [:]
    let onSelectMuscle: (MuscleGroup) -> Void

    var body: some View {
        HStack(spacing: 22) {
            AnatomicalFigureCanvas(
                isFront: true,
                mode: .recovery(map: recovery),
                onSelectMuscle: onSelectMuscle
            )
            .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
            .frame(height: 310)

            AnatomicalFigureCanvas(
                isFront: false,
                mode: .recovery(map: recovery),
                onSelectMuscle: onSelectMuscle
            )
            .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
            .frame(height: 310)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .motraCard(radius: 22)
    }
}
