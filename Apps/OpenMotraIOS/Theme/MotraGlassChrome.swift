import SwiftUI

/// Native iOS 26 Liquid Glass circular/pill chrome with graceful iOS 17-25 material fallback.
struct MotraGlassCircleButton: View {
    let systemImage: String
    var size: CGFloat = 40
    var tint: Color = MotraTheme.primaryLabel
    var fill: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .modifier(MotraGlassShapeModifier(shape: Circle(), solidFill: fill))
        }
        .buttonStyle(.plain)
    }
}

struct MotraGlassPillGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .modifier(MotraGlassShapeModifier(shape: Capsule(), solidFill: nil))
    }
}

struct MotraGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let solidFill: Color?

    func body(content: Content) -> some View {
        if let solidFill {
            content.background(solidFill, in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(MotraTheme.quaternaryLabel, lineWidth: 0.75))
        }
    }
}

extension View {
    func motraGlassSurface<S: InsettableShape>(in shape: S) -> some View {
        modifier(MotraGlassShapeModifier(shape: shape, solidFill: nil))
    }

    func motraGlassCapsule() -> some View {
        modifier(MotraGlassShapeModifier(shape: Capsule(), solidFill: nil))
    }
}

/// OpenMotra capsule segmented control (matches `Reps | Sets | Volume` and `About | Muscles | Coaching`).
struct MotraCapsuleSegmentedControl<Option: Hashable & Identifiable>: View {
    @Environment(\.colorScheme) private var colorScheme
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                let active = selection == option
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.subheadline.weight(active ? .semibold : .medium))
                        .foregroundStyle(active ? MotraTheme.primaryLabel : MotraTheme.secondaryLabel)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if active {
                                Capsule()
                                    .fill(colorScheme == .dark ? MotraTheme.elevatedSurface : .white)
                                    .shadow(
                                        color: colorScheme == .light ? Color.black.opacity(0.08) : .clear,
                                        radius: 4,
                                        x: 0,
                                        y: 1
                                    )
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(MotraTheme.primaryFill, in: Capsule())
    }
}

/// Compact pill readiness badge (`100% ♥⚡`) in OpenMotra Saved Templates.
struct MotraReadinessPill: View {
    let percent: Int

    private var tint: Color {
        MotraTheme.readinessColor(Double(percent))
    }

    var body: some View {
        HStack(spacing: 3) {
            Text("\(percent)%")
                .font(.caption.weight(.bold).monospacedDigit())
            Image(systemName: "heart.fill")
                .font(.system(size: 9, weight: .bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.14), in: Capsule())
    }
}
