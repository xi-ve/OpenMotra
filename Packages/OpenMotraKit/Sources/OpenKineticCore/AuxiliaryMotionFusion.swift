import Foundation
import simd
import WearableBridge

/// Selects kinematic extraction rules for an auxiliary quiet-wrist sensor source.
public enum AuxiliaryMotionMode: Sendable, Equatable {
 /// AirPods / headphones: strictly vertical head acceleration so head turns never false-trigger sets.
    case head
 /// iPhone in thigh pocket: combines gravity-aligned vertical thigh motion with sagittal thigh-pitch
 /// swing to capture leg presses, seated leg extensions, leg curls, and split squats when wrists rest on handles.
    case pocket
}

/// Thread-safe lock-protected receiver for auxiliary AirPods (`.head`) or pocket-iPhone (`.pocket`) IMU frames,
/// safe to capture directly in CoreMotion's background `OperationQueue` without `@MainActor` hops.
public final class AuxiliaryMotionReceiver: @unchecked Sendable {
    public let mode: AuxiliaryMotionMode

    private let lock = NSLock()
    private var recentEnergy: Double = 0
    private var latestSignedSignal: Double = 0
    private var lastFrameTimestamp: TimeInterval = -.greatestFiniteMagnitude
    private var lastWallTime: TimeInterval = 0

    public init(mode: AuxiliaryMotionMode = .head) {
        self.mode = mode
    }

    public func ingest(_ frame: NormalizedIMUFrame) {
        guard frame.hasFiniteIMU else { return }
        let signedVert = frame.verticalAccel
        let absEnergy: Double
        let signedOsc: Double
        switch mode {
        case .head:
            absEnergy = abs(signedVert)
            signedOsc = signedVert
        case .pocket:
            let gyroMag = frame.gyroMagnitude
            let domGyro = abs(frame.rotationRate.x) >= abs(frame.rotationRate.y)
                ? frame.rotationRate.x
                : frame.rotationRate.y
            absEnergy = max(abs(signedVert), abs(signedVert) * 0.70 + 0.18 * gyroMag)
            signedOsc = abs(signedVert) >= 0.04 ? signedVert : (signedVert + 0.18 * domGyro)
        }
        let nowWall = CFAbsoluteTimeGetCurrent()
        lock.lock()
        recentEnergy = 0.80 * recentEnergy + 0.20 * absEnergy
        latestSignedSignal = 0.65 * latestSignedSignal + 0.35 * signedOsc
        lastFrameTimestamp = frame.timestamp
        lastWallTime = nowWall
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        recentEnergy = 0
        latestSignedSignal = 0
        lastFrameTimestamp = -.greatestFiniteMagnitude
        lastWallTime = 0
        lock.unlock()
    }

    public var currentEnergy: Double {
        lock.lock()
        defer { lock.unlock() }
        return recentEnergy
    }

    func freshSignal(for frameTimestamp: TimeInterval) -> (energy: Double, verticalAccel: Double)? {
        let nowWall = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let e = recentEnergy
        let v = latestSignedSignal
        let ts = lastFrameTimestamp
        let wall = lastWallTime
        lock.unlock()

        guard wall > 0 else { return nil }
        guard abs(frameTimestamp - ts) <= 0.45 || (nowWall - wall) <= 0.45 else { return nil }
        return (e, v)
    }
}

/// Backward-compatible alias preserved for existing AirPods head motion call sites.
public typealias AuxiliaryHeadMotionReceiver = AuxiliaryMotionReceiver

/// Utility to record labeled raw IMU traces to CSV for training/validating open models in `ml-pipeline/`.
public enum LabeledIMURecorder {
    public static func exportCSV(
        exerciseID: String,
        repCount: Int,
        frames: [NormalizedIMUFrame]
    ) -> String {
        var lines: [String] = []
        lines.reserveCapacity(frames.count + 2)
        lines.append("# exercise_id=\(exerciseID),reps=\(repCount)")
        lines.append("timestamp,ax,ay,az,gx,gy,gz,grav_x,grav_y,grav_z,hr_bpm,placement")
        for f in frames {
            let hrStr = f.heartRateBPM.map { String(format: "%.1f", $0) } ?? ""
            lines.append(
                String(
                    format: "%.4f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%@,%@",
                    f.timestamp,
                    f.userAccel.x, f.userAccel.y, f.userAccel.z,
                    f.rotationRate.x, f.rotationRate.y, f.rotationRate.z,
                    f.gravity.x, f.gravity.y, f.gravity.z,
                    hrStr,
                    f.placement.rawValue
                )
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
