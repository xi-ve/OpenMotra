import Foundation
import Observation
import simd

#if canImport(CoreMotion) && os(iOS)
import CoreMotion
#endif

/// Auxiliary pocket-iPhone thigh IMU adapter wrapping `CMMotionManager` at 50 Hz.
/// Captures lower-body machine motion (leg press, seated leg extension, leg curl, split squats)
/// when the athlete's wrists remain stationary on machine side handles.
/// Delivers frames directly on a dedicated background `OperationQueue` with zero `@MainActor` spam.
@MainActor
@Observable
public final class PocketMotionAdapter {
    public private(set) var isDeviceMotionAvailable: Bool = false
    public private(set) var isStreaming: Bool = false

    #if canImport(CoreMotion) && os(iOS)
    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.openmotra.pocket-motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    #endif

    public init() {
        #if canImport(CoreMotion) && os(iOS)
        self.isDeviceMotionAvailable = manager.isDeviceMotionAvailable
        #else
        self.isDeviceMotionAvailable = false
        #endif
    }

    public func refreshAvailability() {
        #if canImport(CoreMotion) && os(iOS)
        isDeviceMotionAvailable = manager.isDeviceMotionAvailable
        #else
        isDeviceMotionAvailable = false
        #endif
    }

 /// Starts streaming 50 Hz pocket-iPhone `CMDeviceMotion` frames directly to the provided
 /// thread-safe callback on a background queue (zero 50 Hz `@MainActor` hops).
    public func start(sampleRateHz: Double = 50.0, onFrame: @escaping @Sendable (NormalizedIMUFrame) -> Void) {
        refreshAvailability()
        #if canImport(CoreMotion) && os(iOS)
        guard manager.isDeviceMotionAvailable, !isStreaming else { return }
        let hz = max(10.0, min(100.0, sampleRateHz))
        manager.deviceMotionUpdateInterval = 1.0 / hz
        isStreaming = true
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { motion, _ in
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
        _ = sampleRateHz
        _ = onFrame
        #endif
    }

    public func stop() {
        #if canImport(CoreMotion) && os(iOS)
        if manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
        #endif
        isStreaming = false
    }

 /// Pure frame constructor usable across platforms and unit tests without physical iPhone CoreMotion.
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
            placement: .pocket
        )
    }
}
