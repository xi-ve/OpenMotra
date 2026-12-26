import Foundation
import CoreMotion
import WatchKit
import simd
import WearableBridge

/// 50 Hz Apple Watch `CMMotionManager` bridge that normalizes Digital Crown orientation
/// and streams canonical `NormalizedIMUFrame` values off the main queue.
@MainActor
final class WatchIMUSensorPipeline {
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "org.openmotra.watch.imu"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private(set) var placement: SensorPlacement = .leftWrist
    private(set) var isCrownLeft: Bool = false

    init() {
        refreshDeviceWearOrientation()
    }

    func refreshDeviceWearOrientation() {
        let device = WKInterfaceDevice.current()
        placement = device.wristLocation == .right ? .rightWrist : .leftWrist
        isCrownLeft = device.crownOrientation == .left
    }

    func start50Hz(onFrame: @escaping @Sendable (NormalizedIMUFrame) -> Void) {
        refreshDeviceWearOrientation()
        Self.startBridge(
            manager: motionManager,
            queue: motionQueue,
            placement: placement,
            isCrownLeft: isCrownLeft,
            onFrame: onFrame
        )
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
        motionQueue.cancelAllOperations()
    }

    private nonisolated static func startBridge(
        manager: CMMotionManager,
        queue: OperationQueue,
        placement: SensorPlacement,
        isCrownLeft: Bool,
        onFrame: @escaping @Sendable (NormalizedIMUFrame) -> Void
    ) {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 50.0
        manager.startDeviceMotionUpdates(to: queue) { motion, _ in
            guard let m = motion else { return }
            let quat = SIMD4<Double>(
                m.attitude.quaternion.x,
                m.attitude.quaternion.y,
                m.attitude.quaternion.z,
                m.attitude.quaternion.w
            )
            let frame = NormalizedIMUFrame(
                timestamp: m.timestamp,
                userAccel: SIMD3(m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
                gravity: SIMD3(m.gravity.x, m.gravity.y, m.gravity.z),
                rotationRate: SIMD3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z),
                attitudeQuat: quat,
                heartRateBPM: nil,
                placement: placement
            ).canonicalizedForWatchCrown(isCrownLeft: isCrownLeft)
            onFrame(frame)
        }
    }
}
