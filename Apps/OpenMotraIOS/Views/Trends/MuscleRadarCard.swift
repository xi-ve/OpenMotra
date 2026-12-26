import SwiftUI
import OpenMotraDomain

/// OpenMotra 6-axis warm-bronze Muscle Groups Radar Card:
/// `Muscle Groups` header + `Last 7 Days v` dropdown + `Reps | Sets | Volume` capsule segmented bar +
/// concentric circular spider chart across Back, Shoulders, Core, Arms, Chest, Legs.
struct MuscleRadarCard: View {
    enum RadarMetric: String, CaseIterable, Identifiable {
        case reps = "Reps"
        case sets = "Sets"
        case volume = "Volume"
        var id: String { rawValue }
    }

    let buckets: [MuscleRadarBucket]
    let unit: WeightUnit
    @Binding var selectedRange: StatsTimeRange
    @State private var selectedMetric: RadarMetric = .sets

    var body: some View {
        let ordered = MuscleRadarAxis.allCases.map { axis in
            buckets.first(where: { $0.axis == axis }) ?? MuscleRadarBucket(axis: axis, reps: 0, sets: 0, volumeKg: 0)
        }
        let values: [Double] = ordered.map { bucket in
            switch selectedMetric {
            case .reps: return Double(bucket.reps)
            case .sets: return Double(bucket.sets)
            case .volume: return unit.fromKilograms(bucket.volumeKg)
            }
        }
        let maxVal = max(1.0, values.max() ?? 1.0)
        let normalized = values.map { min(1.0, max(0.0, $0 / maxVal)) }

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Muscle Groups")
                    .font(.title3.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                Text(selectedRange.dropdownTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MotraTheme.secondaryLabel)
            }

            MotraCapsuleSegmentedControl(
                options: RadarMetric.allCases,
                selection: $selectedMetric,
                label: \.rawValue
            )

 // 6-Axis Warm Bronze Circular Radar Chart
            GeometryReader { geo in
                let size = geo.size
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width * 0.31, size.height * 0.36)
 // Angles in OpenMotra clockwise from top-left:
 // Back (-120°), Shoulders (-60°), Core (0°), Arms (60°), Chest (120°), Legs (180°)
                let anglesDeg: [Double] = [-120, -60, 0, 60, 120, 180]

                ZStack {
                    Canvas { context, _ in
 // 4 concentric rings
                        for step in 1...4 {
                            let r = radius * CGFloat(step) / 4.0
                            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                            context.stroke(
                                Path(ellipseIn: rect),
                                with: .color(MotraTheme.quaternaryLabel),
                                lineWidth: 0.9
                            )
                        }

 // 6 radial spokes
                        for deg in anglesDeg {
                            let rad = deg * .pi / 180.0
                            var spoke = Path()
                            spoke.move(to: center)
                            spoke.addLine(to: CGPoint(
                                x: center.x + cos(rad) * radius,
                                y: center.y + sin(rad) * radius
                            ))
                            context.stroke(spoke, with: .color(MotraTheme.quaternaryLabel), lineWidth: 0.9)
                        }

 // Warm bronze radar polygon (smoothly rounded vertices with readable inner floor)
                        let hasAnyValue = values.contains(where: { $0 > 0 })
                        if hasAnyValue {
                            let pts: [CGPoint] = zip(anglesDeg, normalized).map { deg, frac in
                                let rad = deg * .pi / 180.0
                                let shaped = frac > 0 ? max(0.24, pow(frac, 0.58)) : 0.12
                                let r = radius * CGFloat(shaped)
                                return CGPoint(x: center.x + cos(rad) * r, y: center.y + sin(rad) * r)
                            }
                            let poly = smoothClosedPolygon(points: pts)
                            context.fill(poly, with: .color(MotraTheme.bronze.opacity(0.26)))
                            context.stroke(
                                poly,
                                with: .color(MotraTheme.bronze),
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }

 // 6 axis labels + warm bronze values (clamped safely within card width)
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { idx, bucket in
                        let deg = anglesDeg[idx]
                        let rad = deg * .pi / 180.0
                        let labelRadius = radius + 30
                        let rawX = center.x + cos(rad) * labelRadius
                        let rawY = center.y + sin(rad) * labelRadius
                        let xPos = min(max(38, rawX), size.width - 38)
                        let yPos = min(max(22, rawY), size.height - 22)

                        VStack(spacing: 1) {
                            Text(bucket.axis.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text(formattedAxisValue(bucket))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.bronze)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: 74)
                        .position(x: xPos, y: yPos)
                    }
                }
            }
            .frame(height: 292)
        }
        .padding(18)
        .motraCard(radius: 22)
    }

    private func formattedAxisValue(_ bucket: MuscleRadarBucket) -> String {
        switch selectedMetric {
        case .reps:
            return MotraTheme.formatCount(bucket.reps)
        case .sets:
            return MotraTheme.formatCount(bucket.sets)
        case .volume:
            return bucket.volumeKg > 0 ? MotraTheme.compactVolume(bucket.volumeKg, unit: unit) : "0"
        }
    }

    private func smoothClosedPolygon(points: [CGPoint]) -> Path {
        guard points.count >= 3 else { return Path() }
        var path = Path()
        let n = points.count
        for i in 0..<n {
            let p0 = points[i]
            let p1 = points[(i + 1) % n]
            let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            if i == 0 {
                let prev = points[n - 1]
                let startMid = CGPoint(x: (prev.x + p0.x) / 2, y: (prev.y + p0.y) / 2)
                path.move(to: startMid)
            }
            path.addQuadCurve(to: mid, control: p0)
        }
        path.closeSubpath()
        return path
    }
}
