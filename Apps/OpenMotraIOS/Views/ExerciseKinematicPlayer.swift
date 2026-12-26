import SwiftUI
import OpenMotraDomain

/// Clean vector exercise badge using semantic SF Symbols and optional equipment variation tags.
struct ExerciseThumbnail: View {
    let exercise: ExerciseDefinition?
    var size: CGFloat = 48

    private var variationTag: String? {
        guard let ex = exercise, size >= 42 else { return nil }
        let lower = ex.name.lowercased()
        if lower.contains("incline") { return "INC" }
        if lower.contains("decline") { return "DEC" }
        if lower.contains("close-grip") || lower.contains("close grip") { return "CG" }
        return nil
    }

    var body: some View {
        let accent = ExerciseIconography.accentColor(for: exercise)
        let symbol = ExerciseIconography.symbolName(for: exercise)

        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(accent.opacity(0.14))
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.40, weight: .semibold))
                        .foregroundStyle(accent)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .stroke(accent.opacity(0.22), lineWidth: 0.75)
                )
                .frame(width: size, height: size)

            if let tag = variationTag {
                Text(tag)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(3)
            }
        }
    }
}
