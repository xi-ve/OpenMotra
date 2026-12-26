import SwiftUI
import WatchKit
import OpenMotraDomain

// MARK: - OpenMotra Add Effort Sheet

/// Sloped rounded wedge shape matching Motra's 4-group continuously rising RPE effort ramp.
private struct SlopedEffortWedge: Shape {
    let leftHeightFrac: CGFloat
    let rightHeightFrac: CGFloat
    let cornerRadius: CGFloat = 7

    func path(in rect: CGRect) -> Path {
        let topLeftY = rect.maxY - rect.height * leftHeightFrac
        let topRightY = rect.maxY - rect.height * rightHeightFrac
        let r = min(cornerRadius, rect.width * 0.35, (rect.maxY - max(topLeftY, topRightY)) * 0.45)

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - r), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX, y: topRightY + r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: topRightY), control: CGPoint(x: rect.maxX, y: topRightY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: topLeftY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: topLeftY + r), control: CGPoint(x: rect.minX, y: topLeftY))
        p.closeSubpath()
        return p
    }
}

struct WatchAddEffortSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var rpeValue: Double = 8

    private var rpeInt: Int { max(1, min(10, Int(rpeValue.rounded()))) }

 /// Real Motra 4-group RPE ramp: Easy (1–3), Moderate (4–6), Hard (7–8), All Out (9–10).
    private struct EffortGroup: Identifiable {
        let id: Int
        let slots: [Int]
        let leftFrac: CGFloat
        let rightFrac: CGFloat
    }

    private let groups: [EffortGroup] = [
        EffortGroup(id: 0, slots: [1, 2, 3], leftFrac: 0.24, rightFrac: 0.44),
        EffortGroup(id: 1, slots: [4, 5, 6], leftFrac: 0.49, rightFrac: 0.68),
        EffortGroup(id: 2, slots: [7, 8], leftFrac: 0.73, rightFrac: 0.85),
        EffortGroup(id: 3, slots: [9, 10], leftFrac: 0.90, rightFrac: 1.00),
    ]

    private var tierInfo: (title: String, detail: String) {
        switch rpeInt {
        case 1...3: return ("Easy", "Light effort, plenty left in reserve.")
        case 4...6: return ("Moderate", "4+ reps left in reserve.")
        case 7: return ("Hard", "3 reps left in reserve.")
        case 8: return ("Hard", "2 reps left in reserve.")
        case 9: return ("Near Max", "1 rep left in reserve.")
        default: return ("All Out", "Maximum effort, no reps left.")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 6) {
                Text("Add Effort")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.top, -6)

 // 4-Wedge Sloped Ramp with exact proportional widths, 10 bottom dots & bold white active pill
                GeometryReader { geo in
                    let rampH = geo.size.height
                    let gap: CGFloat = 5
                    let totalSlots: CGFloat = 10
                    let usableW = max(60, geo.size.width - gap * CGFloat(groups.count - 1))

                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(groups) { group in
                            let groupW = usableW * (CGFloat(group.slots.count) / totalSlots)
                            let slotW = groupW / CGFloat(group.slots.count)

                            ZStack(alignment: .bottom) {
                                SlopedEffortWedge(
                                    leftHeightFrac: group.leftFrac,
                                    rightHeightFrac: group.rightFrac
                                )
                                .fill(Color.white.opacity(0.15))

                                HStack(alignment: .bottom, spacing: 0) {
                                    ForEach(Array(group.slots.enumerated()), id: \.element) { idx, slot in
                                        let t = group.slots.count > 1
                                            ? CGFloat(idx) / CGFloat(group.slots.count - 1)
                                            : 0.5
                                        let slotFrac = group.leftFrac + (group.rightFrac - group.leftFrac) * (0.20 + 0.72 * t)
                                        let isSelected = (rpeInt == slot)

                                        ZStack(alignment: .bottom) {
                                            if isSelected {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white)
                                                    .frame(width: max(12, slotW - 3), height: max(20, rampH * slotFrac + 2))
                                            } else {
                                                Circle()
                                                    .fill(Color.white.opacity(0.45))
                                                    .frame(width: 3, height: 3)
                                                    .padding(.bottom, 5)
                                            }
                                        }
                                        .frame(width: slotW, height: rampH, alignment: .bottom)
                                        .contentShape(Rectangle())
                                        .onTapGesture { rpeValue = Double(slot) }
                                    }
                                }
                            }
                            .frame(width: groupW, height: rampH)
                        }
                    }
                }
                .frame(height: 66)
                .padding(.horizontal, 4)
                .focusable(true)
                .digitalCrownRotation($rpeValue, from: 1, through: 10, by: 1, sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)

 // Bottom Translucent Ruby Explanation Card
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(rpeInt)")
                            .font(.system(size: 11, weight: .black).monospacedDigit())
                            .foregroundStyle(WatchMotraPalette.crimsonTop)
                            .frame(width: 18, height: 18)
                            .background(Color.white, in: Circle())
                        Text("RPE: \(tierInfo.title)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Text(tierInfo.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
            .containerBackground(WatchMotraPalette.crimsonGradient, for: .navigation)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        manager.finishWorkoutWithEffort(rpe: nil)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .tint(Color.white.opacity(0.20))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        manager.finishWorkoutWithEffort(rpe: rpeInt)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .tint(Color.white.opacity(0.20))
                }
            }
        }
    }
}

// MARK: - Post-Workout Summary Sheet

struct WatchWorkoutSummarySheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    let summary: WatchWorkoutSummarySnapshot

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(WatchMotraPalette.green)
                        Text("Workout Saved")
                            .font(.caption.bold())
                    }
                }

                Section(summary.title) {
                    summaryRow("Duration", HeartRateZones.formatDuration(summary.durationSeconds))
                    summaryRow("Total Weight", manager.weightUnit.formattedLoad(summary.totalVolumeKg, isPerHandDumbbell: false))
                    summaryRow("Sets", "\(summary.completedSets)")
                    if summary.activeCalories > 0 {
                        summaryRow("Active Cal", "\(Int(summary.activeCalories.rounded())) kcal")
                    }
                    if let hr = summary.averageHeartRateBPM, hr > 0 {
                        summaryRow("Avg HR", "\(Int(hr.rounded())) bpm")
                    }
                    if summary.averageRestSeconds > 0 {
                        summaryRow("Avg Rest", HeartRateZones.formatDuration(summary.averageRestSeconds))
                    }
                    if let rpe = summary.perceivedExertion {
                        summaryRow("Effort", "RPE \(rpe)/10")
                    }
                }

                Section {
                    Button("Done") {
                        manager.lastWorkoutSummary = nil
                        dismiss()
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(WatchMotraPalette.accent)
                }
            }
            .navigationTitle("Summary")
        }
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption2.bold().monospacedDigit())
        }
    }
}
