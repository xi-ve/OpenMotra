import SwiftUI
import Charts
import OpenMotraDomain

/// Teal vertical bar chart OpenMotra Workout Detail `Rest Time` card.
struct WorkoutRestTimeChartCard: View {
    let session: WorkoutSession

    private struct RestPoint: Identifiable {
        let id: Int
        let setLabel: String
        let minutes: Double
    }

    private var points: [RestPoint] {
        let completed = session.exercises.flatMap { $0.sets.filter(\.isCompleted) }
        let source = completed.isEmpty ? session.exercises.flatMap(\.sets) : completed
        let rests = source.compactMap { set -> TimeInterval? in
            guard let r = set.restSeconds, r.isFinite, r > 0 else { return nil }
            return min(r, 600)
        }
        return rests.enumerated().map { idx, secs in
            RestPoint(id: idx + 1, setLabel: "\(idx + 1)", minutes: secs / 60.0)
        }
    }

    var body: some View {
        let restPoints = points
        if !restPoints.isEmpty {
            let avgSeconds = (restPoints.map(\.minutes).reduce(0, +) / Double(restPoints.count)) * 60.0
            let maxMins = max(1.0, ceil(restPoints.map(\.minutes).max() ?? 2.0))

            VStack(alignment: .leading, spacing: 12) {
                Text("Rest Time")
                    .font(.title3.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Avg. Rest Time")
                        .font(.caption)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                    Text(MotraTheme.formatRest(avgSeconds))
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(MotraTheme.primaryLabel)
                }

                Chart(restPoints) { pt in
                    BarMark(
                        x: .value("Set", pt.setLabel),
                        y: .value("Minutes", pt.minutes),
                        width: .ratio(0.62)
                    )
                    .foregroundStyle(MotraTheme.restTeal)
                    .cornerRadius(6)
                }
                .chartXScale(range: .plotDimension(padding: 10))
                .chartYScale(domain: 0...maxMins)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(MotraTheme.quaternaryLabel)
                        AxisValueLabel {
                            if let m = value.as(Double.self) {
                                Text("\(Int(m.rounded()))m")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                        }
                    }
                }
                .frame(height: 150)

                Text("Sets")
                    .font(.caption2)
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(18)
            .motraCard(radius: 22)
        }
    }
}

/// Red vertical bar card OpenMotra Workout Detail `Average Heart Rate` card.
struct WorkoutHeartRateCard: View {
    let session: WorkoutSession

    private struct HRPoint: Identifiable {
        let id: Int
        let bpm: Double
    }

    private var samplesResult: (bars: [HRPoint], isEstimated: Bool) {
        let perSetHR = session.exercises
            .flatMap(\.sets)
            .compactMap(\.averageHeartRateBPM)
            .filter { $0.isFinite && $0 >= 40 && $0 <= 230 }
        if perSetHR.count >= 4 {
            return (perSetHR.enumerated().map { HRPoint(id: $0.offset, bpm: $0.element) }, false)
        }
        guard let avg = session.averageHeartRateBPM, avg.isFinite, avg > 0 else { return ([], false) }
 // Synthesize deterministic bar profile matching zone distribution when only summary BPM/zones exist.
        if let zones = session.heartRateZones, zones.hasData {
            let durations = [zones.zone1Seconds, zones.zone2Seconds, zones.zone3Seconds, zones.zone4Seconds, zones.zone5Seconds]
            let zoneCenters: [Double] = [avg * 0.72, avg * 0.84, avg * 0.96, avg * 1.08, avg * 1.18]
            let total = max(1, durations.reduce(0, +))
            var bars: [HRPoint] = []
            let count = 24
            for i in 0..<count {
                let frac = Double(i) / Double(count)
                var acc = 0.0
                var chosen = avg
                for z in 0..<5 {
                    acc += durations[z] / total
                    if frac <= acc {
                        chosen = zoneCenters[z]
                        break
                    }
                }
                let wave = sin(Double(i) * 0.9) * 4.0
                bars.append(HRPoint(id: i, bpm: max(55, min(210, chosen + wave))))
            }
            return (bars, true)
        }
        let fallback = (0..<18).map { i in
            let wave = sin(Double(i) * 0.7) * 7.0 + cos(Double(i) * 0.4) * 4.0
            return HRPoint(id: i, bpm: max(55, min(210, avg + wave)))
        }
        return (fallback, true)
    }

    var body: some View {
        let avg = session.averageHeartRateBPM.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let resolved = samplesResult
        let bars = resolved.bars

        if let avg, !bars.isEmpty {
            let minBPM = max(40, (bars.map(\.bpm).min() ?? avg) - 15)
            let maxBPM = min(220, (bars.map(\.bpm).max() ?? avg) + 12)
            let spanText: String = {
                let start = session.startedAt.formatted(date: .omitted, time: .shortened)
                if let end = session.endedAt, end > session.startedAt {
                    return "\(start) – \(end.formatted(date: .omitted, time: .shortened))"
                }
                return start
            }()

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Average Heart Rate")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(MotraTheme.formatCount(Int(avg.rounded())))
                            .font(.title.bold().monospacedDigit())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("BPM")
                            .font(.subheadline.bold())
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    HStack(spacing: 6) {
                        Text(spanText)
                        if resolved.isEstimated {
                            Text("• Estimated from zones")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(MotraTheme.secondaryLabel)
                }

                Chart(bars) { pt in
                    BarMark(
                        x: .value("Interval", pt.id),
                        yStart: .value("Min", minBPM),
                        yEnd: .value("BPM", pt.bpm)
                    )
                    .foregroundStyle(MotraTheme.heartRed)
                    .cornerRadius(3)
                }
                .chartYScale(domain: minBPM...maxBPM)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(MotraTheme.quaternaryLabel)
                        AxisValueLabel {
                            if let bpm = value.as(Double.self) {
                                Text("\(Int(bpm.rounded()))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                        }
                    }
                }
                .frame(height: 118)
            }
            .padding(18)
            .motraCard(radius: 22)
        }
    }
}

struct HeartRateZoneMiniBar: View {
    let zones: HeartRateZones
    private let colors: [Color] = [
        Color(red: 0.16, green: 0.35, blue: 0.65),
        Color(red: 0.12, green: 0.56, blue: 0.62),
        Color(red: 0.58, green: 0.86, blue: 0.16),
        Color(red: 0.90, green: 0.52, blue: 0.14),
        Color(red: 0.78, green: 0.16, blue: 0.22),
    ]

    var body: some View {
        let total = max(1.0, zones.totalSeconds)
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { idx in
                    let frac = zones.zonesArray[idx] / total
                    if frac > 0.01 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(colors[idx])
                            .frame(width: max(4, (geo.size.width - 8) * CGFloat(frac)))
                    }
                }
            }
        }
        .frame(height: 7)
    }
}

struct HeartRateZonesCard: View {
    let zones: HeartRateZones
    private let labels = ["Zone 1", "Zone 2", "Zone 3", "Zone 4", "Zone 5"]
    private let colors: [Color] = [
        Color(red: 0.16, green: 0.35, blue: 0.65),
        Color(red: 0.12, green: 0.56, blue: 0.62),
        Color(red: 0.58, green: 0.86, blue: 0.16),
        Color(red: 0.90, green: 0.52, blue: 0.14),
        Color(red: 0.78, green: 0.16, blue: 0.22),
    ]

    var body: some View {
        let total = max(1.0, zones.totalSeconds)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Heart Rate Zones", systemImage: "heart.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                Text(HeartRateZones.formatDuration(zones.totalSeconds))
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(MotraTheme.secondaryLabel)
            }

            HeartRateZoneMiniBar(zones: zones)

            VStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { idx in
                    let secs = zones.zonesArray[idx]
                    let pct = Int(((secs / total) * 100.0).rounded())
                    HStack(spacing: 8) {
                        Circle().fill(colors[idx]).frame(width: 8, height: 8)
                        Text(labels[idx])
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Spacer()
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(MotraTheme.secondaryLabel)
                        Text(HeartRateZones.formatDuration(secs))
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
