import Foundation
import Observation
import simd

#if canImport(CoreMotion) && !os(watchOS)
import CoreMotion
#endif

/// Auxiliary head-mounted IMU adapter wrapping Apple's `CMHeadphoneMotionManager`
/// (AirPods Pro / AirPods Max / Beats Fit Pro).
/// Delivers frames directly on a dedicated CoreMotion background queue without spamming `@MainActor`
/// or triggering 100 Hz SwiftUI observation invalidations.
@MainActor
@Observable
public final class HeadphoneMotionAdapter {
    public private(set) var isDeviceMotionAvailable: Bool = false
    public private(set) var isStreaming: Bool = false

    #if canImport(CoreMotion) && !os(watchOS)
    @ObservationIgnored private let manager = CMHeadphoneMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.openmotra.headphone-motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    #endif

    public init() {
        #if canImport(CoreMotion) && !os(watchOS)
        self.isDeviceMotionAvailable = manager.isDeviceMotionAvailable
        #else
        self.isDeviceMotionAvailable = false
        #endif
    }

    public func refreshAvailability() {
        #if canImport(CoreMotion) && !os(watchOS)
        isDeviceMotionAvailable = manager.isDeviceMotionAvailable
        #else
        isDeviceMotionAvailable = false
        #endif
    }

 /// Starts streaming auxiliary headphone IMU frames directly to the provided thread-safe callback
 /// on the CoreMotion background queue (zero 100 Hz MainActor hops).
    public func start(onFrame: @escaping @Sendable (NormalizedIMUFrame) -> Void) {
        refreshAvailability()
        #if canImport(CoreMotion) && !os(watchOS)
        guard manager.isDeviceMotionAvailable, !isStreaming else { return }
        isStreaming = true
        manager.startDeviceMotionUpdates(to: queue) { motion, _ in
            guard let motion else { return }
            let frame = Self.makeNormalizedFrame(
                timestamp: motion.timestamp,
                userAccel: SIMD3(motion.userAcceleration.x, motion.userAcceleration.y, motion.userAcceleration.z),
                gravity: SIMD3(motion.gravity.x, motion.gravity.y, motion.gravity.z),
                rotationRate: SIMD3(motion.rotationRate.x, motion.rotationRate.y, motion.rotationRate.z),
                attitudeQuat: SIMD4(
                    motion.attitude.quaternion.x,
                    motion.attitude.quaternion.y,
                    motion.attitude.quaternion.z,
                    motion.attitude.quaternion.w
                )
            )
            guard frame.hasFiniteIMU else { return }
            onFrame(frame)
        }
        #else
        _ = onFrame
        #endif
    }

    public func stop() {
        #if canImport(CoreMotion) && !os(watchOS)
        if manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
        #endif
        isStreaming = false
    }

 /// Pure frame constructor usable across platforms and unit tests without hardware AirPods.
    public nonisolated static func makeNormalizedFrame(
        timestamp: TimeInterval,
        userAccel: SIMD3<Double>,
        gravity: SIMD3<Double>,
        rotationRate: SIMD3<Double>,
        attitudeQuat: SIMD4<Double>? = nil
    ) -> NormalizedIMUFrame {
        NormalizedIMUFrame(
            timestamp: timestamp,
            userAccel: userAccel,
            gravity: gravity,
            rotationRate: rotationRate,
            attitudeQuat: attitudeQuat,
            heartRateBPM: nil,
            placement: .head
        )
    }
}
