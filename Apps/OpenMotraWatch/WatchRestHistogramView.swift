import SwiftUI
import WatchKit
import OpenMotraDomain

/// OpenMotra Tab 2 (Right): Full-bleed emerald Rest Time Histogram.
struct WatchRestHistogramView: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager

    var body: some View {
        let bars = Array(manager.restHistorySeconds.suffix(20))
        let chartMaxVal = max(240.0, bars.max() ?? 240.0)
        let restingDisplay = manager.restTimerRemaining > 0
            ? TimeInterval(manager.restTimerRemaining)
            : manager.restElapsedSeconds
        let isRestingNow = manager.restTimerRemaining > 0

        NavigationStack {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(HeartRateZones.formatClock(restingDisplay))
                        .font(.system(size: 23, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("TIME")
                        Text("RESTING")
                    }
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: true, vertical: true)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(manager.restHistorySeconds.isEmpty ? "--:--" : HeartRateZones.formatClock(manager.averageRestSeconds))
                        .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("AVG. PER SET")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }

 // High-density thin vertical emerald histogram with subtle gridlines (`4MIN` / `0` / `NOW`)
                HStack(alignment: .bottom, spacing: 4) {
                    ZStack(alignment: .bottom) {
                        VStack {
                            Rectangle()
                                .fill(WatchMotraPalette.green.opacity(0.35))
                                .frame(height: 0.75)
                            Spacer()
                        }
                        HStack {
                            ForEach(0..<4, id: \.self) { _ in
                                Spacer()
                                Rectangle()
                                    .fill(WatchMotraPalette.green.opacity(0.22))
                                    .frame(width: 0.75)
                            }
                        }

                        HStack(alignment: .bottom, spacing: 2.5) {
                            let slotCount = 20
                            let padCount = max(0, slotCount - bars.count)
                            ForEach(0..<padCount, id: \.self) { _ in
                                Capsule()
                                    .fill(WatchMotraPalette.green.opacity(0.18))
                                    .frame(width: 2.6, height: 5)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(Array(bars.enumerated()), id: \.offset) { idx, val in
                                Capsule()
                                    .fill(idx == bars.count - 1 ? WatchMotraPalette.green : WatchMotraPalette.green.opacity(0.82))
                                    .frame(width: 2.6, height: max(5, CGFloat(val / chartMaxVal) * 56))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .frame(height: 58)

                    VStack(alignment: .leading) {
                        Text("\(Int(ceil(chartMaxVal / 60.0)))MIN")
                        Spacer()
                        Text("0")
                    }
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .frame(height: 58)
                }

                HStack {
                    Spacer()
                    Text("NOW")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.trailing, 26)
                }

                if isRestingNow {
                    HStack(spacing: 8) {
                        Button {
                            manager.adjustRestTimer(by: 15)
                        } label: {
                            Text("+15s")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(WatchMotraPalette.green.opacity(0.28), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            manager.stopRestTimer(recordHistory: true, pushToPhone: true)
                        } label: {
                            Text("Skip")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("Rest Time")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WatchMotraPalette.green)
                }
            }
            .containerBackground(WatchMotraPalette.emeraldGradient, for: .navigation)
        }
    }
}
