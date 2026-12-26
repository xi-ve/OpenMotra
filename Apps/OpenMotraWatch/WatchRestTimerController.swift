import Foundation
import Observation
import WatchKit

/// Manages the Apple Watch countdown rest timer, elapsed rest tracking, and rest histogram buffer.
@MainActor
@Observable
final class WatchRestTimerController {
    var restTimerRemaining: Int = 0
    var restElapsedSeconds: TimeInterval = 0
    var restHistorySeconds: [TimeInterval] = []

    @ObservationIgnored private var restTimerTask: Task<Void, Never>?
    @ObservationIgnored private var restStartedAt: Date?
    @ObservationIgnored private var lastCompletedRestDuration: TimeInterval?

    var isResting: Bool {
        restTimerRemaining > 0 || restStartedAt != nil
    }

    var averageRestSeconds: TimeInterval {
        guard !restHistorySeconds.isEmpty else { return 0 }
        return restHistorySeconds.reduce(0, +) / Double(restHistorySeconds.count)
    }

    func consumeLastCompletedRestDuration() -> TimeInterval? {
        defer { lastCompletedRestDuration = nil }
        return lastCompletedRestDuration
    }

    func reset() {
        stop(recordHistory: false)
        restHistorySeconds.removeAll()
        lastCompletedRestDuration = nil
    }

    func start(
        seconds: Int,
        isWorkoutActive: @escaping () -> Bool,
        hapticsEnabled: @escaping () -> Bool,
        onExpired: @escaping () -> Void
    ) {
        stop(recordHistory: false)
        restTimerRemaining = max(0, seconds)
        restStartedAt = Date()
        restElapsedSeconds = 0

        restTimerTask = Task { [weak self] in
            while let self, isWorkoutActive() {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if let rStart = self.restStartedAt {
                    self.restElapsedSeconds = max(0, Date().timeIntervalSince(rStart))
                }
                if self.restTimerRemaining > 0 {
                    self.restTimerRemaining = max(0, self.restTimerRemaining - 1)
                    if self.restTimerRemaining == 0 {
                        let actual = self.restStartedAt.map { max(1, Date().timeIntervalSince($0)) } ?? TimeInterval(seconds)
                        self.recordRestHistory(actual)
                        onExpired()
                        if hapticsEnabled() {
                            WKInterfaceDevice.current().play(.notification)
                        }
                    } else if self.restTimerRemaining <= 3 && hapticsEnabled() {
                        WKInterfaceDevice.current().play(.click)
                    }
                }
            }
        }
    }

    func adjust(
        by delta: Int,
        isWorkoutActive: @escaping () -> Bool,
        hapticsEnabled: @escaping () -> Bool,
        onExpired: @escaping () -> Void
    ) {
        let next = max(0, restTimerRemaining + delta)
        if restStartedAt == nil && next > 0 {
            start(seconds: next, isWorkoutActive: isWorkoutActive, hapticsEnabled: hapticsEnabled, onExpired: onExpired)
            return
        }
        restTimerRemaining = next
    }

    func stop(recordHistory: Bool) {
        if recordHistory, let started = restStartedAt {
            let elapsed = max(1, Date().timeIntervalSince(started))
            if restTimerRemaining > 0 {
                recordRestHistory(elapsed)
            }
        }
        restTimerTask?.cancel()
        restTimerTask = nil
        restStartedAt = nil
        restElapsedSeconds = 0
        restTimerRemaining = 0
    }

    private func recordRestHistory(_ duration: TimeInterval) {
        lastCompletedRestDuration = duration
        restHistorySeconds.append(duration)
        if restHistorySeconds.count > 24 {
            restHistorySeconds.removeFirst()
        }
    }
}
