import Foundation
import simd

/// Physical mounting location of the motion/biometric sensor.
public enum SensorPlacement: String, Codable, Sendable, CaseIterable, Identifiable {
    case leftWrist
    case rightWrist
    case upperArm
    case chest
    case head
    case barbell
    case pocket

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leftWrist: return "Left Wrist"
        case .rightWrist: return "Right Wrist"
        case .upperArm: return "Upper Arm"
        case .chest: return "Chest"
        case .head: return "Headphones / AirPods"
        case .barbell: return "Barbell / Equipment"
        case .pocket: return "Pocket / Phone"
        }
    }
}

/// Capabilities exposed by a connected wearable or sensor source.
public struct WearableCapabilities: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let accelerometer = WearableCapabilities(rawValue: 1 << 0)
    public static let gyroscope = WearableCapabilities(rawValue: 1 << 1)
    public static let heartRate = WearableCapabilities(rawValue: 1 << 2)
    public static let attitudeQuaternion = WearableCapabilities(rawValue: 1 << 3)
    public static let haptics = WearableCapabilities(rawValue: 1 << 4)
    public static let standaloneWorkout = WearableCapabilities(rawValue: 1 << 5)
}

/// Hardware-agnostic descriptor of any sensor source (Apple Watch, BLE strap, phone, simulator, etc.).
public struct WearableDescriptor: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let manufacturer: String
    public let transport: WearableTransport
    public let capabilities: WearableCapabilities
    public let nominalSampleRateHz: Double

    public init(
        id: String,
        name: String,
        manufacturer: String,
        transport: WearableTransport,
        capabilities: WearableCapabilities,
        nominalSampleRateHz: Double = 50.0
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.transport = transport
        self.capabilities = capabilities
        self.nominalSampleRateHz = nominalSampleRateHz
    }
}

public enum WearableTransport: String, Codable, Sendable, Hashable {
    case appleWatch
    case bluetoothLE
    case headphoneMotion
    case phoneLocal
    case openBridgeWebSocket
    case syntheticReplay
}

public enum WearableConnectionState: String, Codable, Sendable, Equatable {
    case disconnected
    case scanning
    case connecting
    case connected
    case streaming
    case unavailable
}

/// Canonical, platform-agnostic IMU + biometric sample consumed by OpenKineticCore.
public struct NormalizedIMUFrame: Codable, Sendable, Equatable {
 /// Monotonic timestamp in seconds since session start or reference epoch.
    public let timestamp: TimeInterval
 /// Linear user acceleration in g (gravity removed).
    public let userAccel: SIMD3<Double>
 /// Gravity direction vector in g (unit length ~1.0).
    public let gravity: SIMD3<Double>
 /// Angular velocity in radians per second.
    public let rotationRate: SIMD3<Double>
 /// Optional orientation quaternion (x, y, z, w).
    public let attitudeQuat: SIMD4<Double>?
 /// Optional instantaneous heart rate in beats per minute.
    public let heartRateBPM: Double?
 /// Where the sensor is worn.
    public let placement: SensorPlacement

    public init(
        timestamp: TimeInterval,
        userAccel: SIMD3<Double>,
        gravity: SIMD3<Double>,
        rotationRate: SIMD3<Double>,
        attitudeQuat: SIMD4<Double>? = nil,
        heartRateBPM: Double? = nil,
        placement: SensorPlacement = .leftWrist
    ) {
        self.timestamp = timestamp
        self.userAccel = userAccel
        self.gravity = gravity
        self.rotationRate = rotationRate
        self.attitudeQuat = attitudeQuat
        self.heartRateBPM = heartRateBPM
        self.placement = placement
    }

 /// Magnitude of linear user acceleration in g.
    public var accelMagnitude: Double {
        simd_length(userAccel)
    }

 /// Magnitude of angular velocity in rad/s.
    public var gyroMagnitude: Double {
        simd_length(rotationRate)
    }

 /// Vertical acceleration component projected onto the local gravity axis (positive = upward against gravity).
    public var verticalAccel: Double {
        let gLen = simd_length(gravity)
        guard gLen > 0.01 else { return userAccel.y }
        let gUnit = gravity / gLen
        return -simd_dot(userAccel, gUnit)
    }

 /// True iff timestamp and all 9 IMU scalar components are finite (guards against corrupt BLE/sensor packets).
    public var hasFiniteIMU: Bool {
        timestamp.isFinite
            && userAccel.x.isFinite && userAccel.y.isFinite && userAccel.z.isFinite
            && gravity.x.isFinite && gravity.y.isFinite && gravity.z.isFinite
            && rotationRate.x.isFinite && rotationRate.y.isFinite && rotationRate.z.isFinite
    }

 /// Applies exact proper chassis rotation R_z(pi) = (-x, -y, +z) across all three triads
 /// when an Apple Watch is worn with the Digital Crown on the Left.
    public func canonicalizedForWatchCrown(isCrownLeft: Bool) -> NormalizedIMUFrame {
        guard isCrownLeft else { return self }
        return NormalizedIMUFrame(
            timestamp: timestamp,
            userAccel: SIMD3(-userAccel.x, -userAccel.y, userAccel.z),
            gravity: SIMD3(-gravity.x, -gravity.y, gravity.z),
            rotationRate: SIMD3(-rotationRate.x, -rotationRate.y, rotationRate.z),
            attitudeQuat: attitudeQuat,
            heartRateBPM: heartRateBPM,
            placement: placement
        )
    }

 /// Maps right-wrist frames into the canonical left-wrist crown-right frame via exact sagittal
 /// reflection: polar vectors (-x, +y, +z), axial gyro pseudovector (+x, -y, -z).
    public func canonicalizedToLeftWrist() -> NormalizedIMUFrame {
        guard placement == .rightWrist else { return self }
        return NormalizedIMUFrame(
            timestamp: timestamp,
            userAccel: SIMD3(-userAccel.x, userAccel.y, userAccel.z),
            gravity: SIMD3(-gravity.x, gravity.y, gravity.z),
            rotationRate: SIMD3(rotationRate.x, -rotationRate.y, -rotationRate.z),
            attitudeQuat: attitudeQuat,
            heartRateBPM: heartRateBPM,
            placement: .leftWrist
        )
    }
}

/// Protocol implemented by every hardware adapter (Apple Watch CoreMotion, BLE GATT, iPhone, Replay).
public protocol WearableSensorSource: Sendable {
    var descriptor: WearableDescriptor { get }
    func frameStream() -> AsyncStream<NormalizedIMUFrame>
    func startStreaming(placement: SensorPlacement) async throws
    func stopStreaming() async
}
