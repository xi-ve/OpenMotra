import AppIntents
import Foundation
import OpenMotraDomain

public enum OpenMotraWorkoutStyle: String, AppEnum, Sendable {
    case readySplit
    case emptyWorkout

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Workout Type")

    public static let caseDisplayRepresentations: [OpenMotraWorkoutStyle: DisplayRepresentation] = [
        .readySplit: DisplayRepresentation(
            title: "Top Ready Split",
            subtitle: "Start highest-readiness template",
            image: .init(systemName: "dumbbell.fill")
        ),
        .emptyWorkout: DisplayRepresentation(
            title: "Empty Workout",
            subtitle: "Freeform auto-detect session",
            image: .init(systemName: "waveform")
        ),
    ]
}

/// Native iOS `StartWorkoutIntent` for Action Button, Shortcuts, and Siri.
/// Chains `OpenMotraStopWorkoutIntent` as the follow-up `actionButtonIntent`.
public struct OpenMotraStartWorkoutIntent: StartWorkoutIntent {
    public static let title: LocalizedStringResource = "Start OpenMotra Workout"
    public static let description = IntentDescription("Start a strength workout in OpenMotra and launch Apple Watch tracking.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Workout")
    public var workoutStyle: OpenMotraWorkoutStyle

    public var displayRepresentation: DisplayRepresentation {
        OpenMotraWorkoutStyle.caseDisplayRepresentations[workoutStyle]
            ?? DisplayRepresentation(title: "Top Ready Split")
    }

    public static var suggestedWorkouts: [OpenMotraStartWorkoutIntent] {
        [
            OpenMotraStartWorkoutIntent(style: .readySplit),
            OpenMotraStartWorkoutIntent(style: .emptyWorkout),
        ]
    }

    public init() {
        self.workoutStyle = .readySplit
    }

    public init(style: OpenMotraWorkoutStyle) {
        self.workoutStyle = style
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()

        if appState.activeWorkout != nil {
            await appState.requestFinishActiveWorkout()
            return .result(actionButtonIntent: OpenMotraStartWorkoutIntent(style: workoutStyle))
        }

        switch workoutStyle {
        case .readySplit:
            let tpl = appState.bestReadinessTemplate()
            appState.startWorkout(from: tpl)
        case .emptyWorkout:
            appState.startWorkout(from: nil)
        }
        return .result(actionButtonIntent: OpenMotraStopWorkoutIntent())
    }
}

/// Stops/finishes the currently active workout on iPhone and mirrors termination to Apple Watch.
public struct OpenMotraStopWorkoutIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop OpenMotra Workout"
    public static let description = IntentDescription("Finish or discard the active OpenMotra workout.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()

        guard let workout = appState.activeWorkout else {
            return .result(actionButtonIntent: OpenMotraStartWorkoutIntent(style: .readySplit))
        }
        let hasCompletedSets = workout.exercises.flatMap(\.sets).contains(where: \.isCompleted)
        if hasCompletedSets {
            await appState.requestFinishActiveWorkout()
        } else {
            await appState.finishActiveWorkout(save: false)
        }
        return .result(actionButtonIntent: OpenMotraStartWorkoutIntent(style: .readySplit))
    }
}

/// Single-press Start/Stop Workout toggle built specifically for the iPhone Action Button.
public struct OpenMotraToggleWorkoutIntent: AppIntent {
    public static let title: LocalizedStringResource = "Start or Stop Workout"
    public static let description = IntentDescription("Start your top ready workout when idle, or stop the active workout.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()

        if let workout = appState.activeWorkout {
            let hasCompletedSets = workout.exercises.flatMap(\.sets).contains(where: \.isCompleted)
            if hasCompletedSets {
                await appState.requestFinishActiveWorkout()
            } else {
                await appState.finishActiveWorkout(save: false)
            }
            return .result(actionButtonIntent: OpenMotraToggleWorkoutIntent())
        } else {
            let tpl = appState.bestReadinessTemplate()
            appState.startWorkout(from: tpl)
            return .result(actionButtonIntent: OpenMotraToggleWorkoutIntent())
        }
    }
}

public struct OpenMotraPauseWorkoutIntent: PauseWorkoutIntent {
    public static let title: LocalizedStringResource = "Pause OpenMotra Workout"
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()
        appState.pauseActiveWorkout()
        return .result()
    }
}

public struct OpenMotraResumeWorkoutIntent: ResumeWorkoutIntent {
    public static let title: LocalizedStringResource = "Resume OpenMotra Workout"
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()
        appState.resumePausedWorkout()
        return .result()
    }
}

public struct OpenMotraSkipRestIntent: AppIntent {
    public static let title: LocalizedStringResource = "Skip Rest Timer"
    public static let description = IntentDescription("Skip the active rest timer in OpenMotra.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let appState = OpenMotraAppState.shared
        await appState.waitUntilLoaded()
        appState.stopRestTimer(pushToWatch: true)
        return .result()
    }
}

public struct OpenMotraShortcuts: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor { .orange }

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenMotraToggleWorkoutIntent(),
            phrases: [
                "Toggle workout in \(.applicationName)",
                "Start or stop workout in \(.applicationName)",
            ],
            shortTitle: "Start / Stop Workout",
            systemImageName: "dumbbell.fill"
        )
        AppShortcut(
            intent: OpenMotraStartWorkoutIntent(style: .readySplit),
            phrases: [
                "Start a workout in \(.applicationName)",
                "Start lifting in \(.applicationName)",
            ],
            shortTitle: "Start Workout",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: OpenMotraStopWorkoutIntent(),
            phrases: [
                "Stop my workout in \(.applicationName)",
                "Finish workout in \(.applicationName)",
            ],
            shortTitle: "Stop Workout",
            systemImageName: "stop.fill"
        )
        AppShortcut(
            intent: OpenMotraSkipRestIntent(),
            phrases: [
                "Skip rest in \(.applicationName)",
            ],
            shortTitle: "Skip Rest",
            systemImageName: "forward.end.fill"
        )
    }
}
