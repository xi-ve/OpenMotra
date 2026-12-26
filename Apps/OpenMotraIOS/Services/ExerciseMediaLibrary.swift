import SwiftUI
import OpenMotraDomain

/// Semantic SF Symbol and tint mapping for catalog exercises without bundled raster/video media.
enum ExerciseIconography {
    static func symbolName(for exercise: ExerciseDefinition?) -> String {
        guard let ex = exercise else { return "dumbbell.fill" }
        let lower = ex.name.lowercased()
        if lower.contains("treadmill") || lower.contains("walk") || lower.contains("run") || lower.contains("jog") {
            return "figure.run"
        }
        if lower.contains("bike") || lower.contains("cycling") {
            return "figure.indoor.cycle"
        }
        switch ex.equipment {
        case .barbell, .ezBar, .trapBar, .smithMachine:
            return "dumbbell.fill"
        case .dumbbell, .kettlebell:
            return "figure.strengthtraining.traditional"
        case .cable, .resistanceBand:
            return "figure.strengthtraining.functional"
        case .machine:
            return "gearshape.2.fill"
        case .bodyweight, .pullUpBar, .dipBars:
            return "figure.core.training"
        }
    }

    @MainActor
    static func accentColor(for exercise: ExerciseDefinition?) -> Color {
        guard let ex = exercise else { return MotraTheme.secondaryLabel }
        switch ex.movementPattern {
        case .horizontalPush, .verticalPush:
            return MotraTheme.bronze
        case .horizontalPull, .verticalPull:
            return MotraTheme.motraBlue
        case .squat, .hinge, .lunge:
            return MotraTheme.green
        case .core:
            return MotraTheme.amber
        case .isolationCurl, .isolationExtension, .lateralRaise, .carry:
            return MotraTheme.berry
        }
    }
}
