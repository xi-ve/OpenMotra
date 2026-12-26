import SwiftUI
import OpenMotraDomain

/// Compact half-sheet Perceived Exertion selector.
struct PerceivedExertionSheet: View {
    @Environment(OpenMotraAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var rating: Int? = nil
    @State private var showInfo = false

    private var activeRPE: Int { rating ?? 7 }

    private var effortDescription: String {
        guard let r = rating else { return "Rate your effort." }
        switch r {
        case 1...4: return "Light effort, plenty left in reserve"
        case 5...6: return "4+ reps left in reserve"
        case 7: return "3 reps left in reserve"
        case 8: return "2 reps left in reserve"
        case 9: return "1 rep left in reserve"
        default: return "Maximum effort, no reps left"
        }
    }

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Button {
                    showInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .foregroundStyle(MotraTheme.secondaryInk)
                }
                .popover(isPresented: $showInfo) {
                    Text("1 = easy, 10 = max effort.")
                        .font(.caption)
                        .padding(12)
                        .presentationCompactAdaptation(.popover)
                }

                Spacer()

                Button("Skip") {
                    Task {
                        await appState.completeFinishWithExertion(rpe: nil, notes: nil)
                        dismiss()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MotraTheme.secondaryInk)
            }
            .padding(.top, 16)

            VStack(spacing: 6) {
                Text("Perceived Exertion")
                    .font(.title2.bold())
                    .foregroundStyle(MotraTheme.primaryInk)

                Text(rating.map { "\($0)" } ?? "1–10")
                    .font(.system(size: 46, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(rating == nil ? MotraTheme.secondaryInk.opacity(0.6) : MotraTheme.accent)

                Text(effortDescription)
                    .font(.subheadline)
                    .foregroundStyle(MotraTheme.secondaryInk)
            }

 // Single-line dotted 1–10 track with solid black circular thumb
            VStack(spacing: 10) {
                HStack {
                    Text("Easy")
                    Spacer()
                    Text("Moderate")
                    Spacer()
                    Text("Hard")
                    Spacer()
                    Text("All Out")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MotraTheme.secondaryInk)

                GeometryReader { geo in
                    let w = geo.size.width
                    let stepW = w / 9.0
                    let current = CGFloat(activeRPE - 1) * stepW

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(MotraTheme.pillFill)
                            .frame(height: 6)

                        HStack(spacing: 0) {
                            ForEach(1...10, id: \.self) { tick in
                                Circle()
                                    .fill(MotraTheme.secondaryInk.opacity(0.45))
                                    .frame(width: 5, height: 5)
                                if tick < 10 { Spacer() }
                            }
                        }

                        Circle()
                            .fill(MotraTheme.accent)
                            .frame(width: 24, height: 24)
                            .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
                            .offset(x: max(0, min(w - 24, current - 12)))
                            .opacity(rating == nil ? 0.35 : 1.0)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let idx = Int(((value.location.x / max(1, w)) * 9.0).rounded()) + 1
                                rating = max(1, min(10, idx))
                            }
                    )
                }
                .frame(height: 28)
            }
            .padding(.horizontal, 4)

            Button {
                Task {
                    await appState.completeFinishWithExertion(rpe: rating, notes: nil)
                    dismiss()
                }
            } label: {
                Text("Save Workout")
                    .font(.headline.bold())
                    .foregroundStyle(MotraTheme.accentInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 20)
        .background(MotraTheme.canvas.ignoresSafeArea())
    }
}
