import Foundation
import AVFoundation
import AudioToolbox
import UIKit

/// Audio-ducked rest completion feedback running `AVAudioSession` activation/deactivation
/// off `@MainActor` via a dedicated serial actor/queue so Bluetooth route negotiation never
/// stalls UI and background music (Spotify / Apple Music) smoothly unducks.
public enum RestAudioFeedback {
    private actor SessionCoordinator {
        private var pendingReleaseTask: Task<Void, Never>?

        func playDuckedChime() {
            let session = AVAudioSession.sharedInstance()
            var didActivate = false
            do {
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers, .duckOthers])
                try session.setActive(true)
                didActivate = true
            } catch {
 // Fall back to system chime without ducking if audio session cannot activate
            }

            AudioServicesPlaySystemSound(1057)

            guard didActivate else { return }
            pendingReleaseTask?.cancel()
            pendingReleaseTask = Task {
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled else { return }
                let s = AVAudioSession.sharedInstance()
 // Clear .duckOthers before deactivating so background audio reliably restores volume
                try? s.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                try? s.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }
    }

    private static let coordinator = SessionCoordinator()

    @MainActor
    public static func playRestComplete() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Task.detached(priority: .userInitiated) {
            await coordinator.playDuckedChime()
        }
    }
}
