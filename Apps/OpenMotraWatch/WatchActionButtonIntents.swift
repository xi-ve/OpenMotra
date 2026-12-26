import AppIntents
import Foundation
import WatchKit
import OpenMotraDomain

public enum OpenMotraWatchWorkoutStyle: String, AppEnum, Sendable {
    case readySplit
    case emptyWorkout

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Workout Type")

    public static let caseDisplayRepresentations: [OpenMotraWatchWorkoutStyle: DisplayRepresentation] = [
        .readySplit: DisplayRepresentation(
            title: "Strength Workout",
            subtitle: "Top synced template",
            image: .init(systemName: "dumbbell.fill")
        ),
        .emptyWorkout: DisplayRepresentation(
            title: "Empty Workout",
            subtitle: "Freeform auto-detect",
            image: .init(systemName: "waveform")
        ),
    ]
}

/// Native Apple Watch Ultra Left Action Button (`Settings -> Action Button -> Workout -> OpenMotra`).
/// Pressing while idle starts a workout and chains `OpenMotraWatchStopWorkoutIntent` as the next Action Button press.
/// Pressing while already active finishes/stops the workout cleanly.
public struct OpenMotraWatchStartWorkoutIntent: StartWorkoutIntent {
    public static let title: LocalizedStringResource = "Start OpenMotra Workout"
    public static let description = IntentDescription("Start or stop an OpenMotra strength workout from the Apple Watch Action Button.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Workout")
    public var workoutStyle: OpenMotraWatchWorkoutStyle

    public var displayRepresentation: DisplayRepresentation {
        OpenMotraWatchWorkoutStyle.caseDisplayRepresentations[workoutStyle]
            ?? DisplayRepresentation(title: "Strength Workout")
    }

    public static var suggestedWorkouts: [OpenMotraWatchStartWorkoutIntent] {
        [
            OpenMotraWatchStartWorkoutIntent(style: .readySplit),
            OpenMotraWatchStartWorkoutIntent(style: .emptyWorkout),
        ]
    }

    public init() {
        self.workoutStyle = .readySplit
    }

    public init(style: OpenMotraWatchWorkoutStyle) {
        self.workoutStyle = style
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        let manager = WatchMotionWorkoutManager.shared
        if manager.isWorkoutActive {
            manager.requestFinishWorkout()
            return .result(actionButtonIntent: OpenMotraWatchStartWorkoutIntent(style: workoutStyle))
        }

        switch workoutStyle {
        case .readySplit:
            manager.startWorkout(template: manager.syncedTemplates.first)
        case .emptyWorkout:
            manager.startWorkout(template: nil)
        }
        return .result(actionButtonIntent: OpenMotraWatchStopWorkoutIntent())
    }
}

/// Chained Apple Watch Ultra Action Button intent to stop/finish an active workout on the second press.
public struct OpenMotraWatchStopWorkoutIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop OpenMotra Workout"
    public static let description = IntentDescription("Finish or discard the active OpenMotra Watch workout.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let manager = WatchMotionWorkoutManager.shared
        if manager.isWorkoutActive {
            manager.requestFinishWorkout()
        }
        return .result(actionButtonIntent: OpenMotraWatchStartWorkoutIntent(style: .readySplit))
    }
}

/// Single-press Start/Stop toggle for Watch Ultra Action Button -> Shortcut.
public struct OpenMotraWatchToggleWorkoutIntent: AppIntent {
    public static let title: LocalizedStringResource = "Start or Stop Workout"
    public static let description = IntentDescription("Start a workout when idle, or stop the active workout on Apple Watch.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        let manager = WatchMotionWorkoutManager.shared
        if manager.isWorkoutActive {
            manager.requestFinishWorkout()
        } else {
            manager.startWorkout(template: manager.syncedTemplates.first)
        }
        return .result(actionButtonIntent: OpenMotraWatchToggleWorkoutIntent())
    }
}

/// Native Apple Watch Ultra Action Button + Side Button simultaneous Pause handler.
public struct OpenMotraWatchPauseWorkoutIntent: PauseWorkoutIntent {
    public static let title: LocalizedStringResource = "Pause OpenMotra Workout"
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        WatchMotionWorkoutManager.shared.pauseWorkout(pushToPhone: true)
        return .result()
    }
}

/// Native Apple Watch Ultra Action Button + Side Button simultaneous Resume handler.
public struct OpenMotraWatchResumeWorkoutIntent: ResumeWorkoutIntent {
    public static let title: LocalizedStringResource = "Resume OpenMotra Workout"
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        WatchMotionWorkoutManager.shared.resumeWorkout(pushToPhone: true)
        return .result()
    }
}

public struct OpenMotraWatchSkipRestIntent: AppIntent {
    public static let title: LocalizedStringResource = "Skip Rest Timer"
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        WatchMotionWorkoutManager.shared.stopRestTimer(recordHistory: true, pushToPhone: true)
        return .result()
    }
}

public struct OpenMotraWatchShortcuts: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor { .orange }

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenMotraWatchToggleWorkoutIntent(),
            phrases: [
                "Toggle workout in \(.applicationName)",
                "Start or stop workout in \(.applicationName)",
            ],
            shortTitle: "Start / Stop Workout",
            systemImageName: "dumbbell.fill"
        )
        AppShortcut(
            intent: OpenMotraWatchStartWorkoutIntent(style: .readySplit),
            phrases: [
                "Start workout in \(.applicationName)",
            ],
            shortTitle: "Start Workout",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: OpenMotraWatchStopWorkoutIntent(),
            phrases: [
                "Stop workout in \(.applicationName)",
            ],
            shortTitle: "Stop Workout",
            systemImageName: "stop.fill"
        )
        AppShortcut(
            intent: OpenMotraWatchSkipRestIntent(),
            phrases: [
                "Skip rest in \(.applicationName)",
            ],
            shortTitle: "Skip Rest",
            systemImageName: "forward.end.fill"
        )
    }
}
