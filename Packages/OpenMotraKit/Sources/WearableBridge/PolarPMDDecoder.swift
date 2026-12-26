import Foundation
import simd

/// Decoded Bluetooth SIG Heart Rate Measurement (0x2A37) packet including optional R-R intervals.
public struct HeartRateMeasurementPacket: Sendable, Equatable {
    public let bpm: Double
 /// Instantaneous beat-to-beat R-R intervals in milliseconds (Polar H10 / Verity Sense / Garmin HRM).
    public let rrIntervalsMs: [Double]

    public init(bpm: Double, rrIntervalsMs: [Double] = []) {
        self.bpm = bpm
        self.rrIntervalsMs = rrIntervalsMs
    }
}

/// Stateful per-connection gravity tracker for Polar PMD accelerometer packets so gravity
/// transitions smoothly across ~0.5 s BLE packets instead of resetting with a step jump.
public struct PolarPMDGravityTracker: Sendable, Equatable {
    public var gravityUnit: SIMD3<Double>?

    public init(gravityUnit: SIMD3<Double>? = nil) {
        self.gravityUnit = gravityUnit
    }

    public mutating func reset() {
        gravityUnit = nil
    }
}

/// Open, clean-room decoder for the Polar Measurement Data (PMD) BLE GATT protocol
/// (Polar H10, Verity Sense, OH1; Service `FB005C80-02E7-F387-1CAD-8ACD2D8DF0C8`).
///
/// Frame-type byte per Polar PMD Technical Specification:
/// - Bit 7 (`0x80`): `1` = delta-compressed, `0` = uncompressed
/// - Bits 0..6 (`frameType & 0x7F`): sample width (`0x00` = 8-bit, `0x01` = 16-bit LE, `0x02` = 24-bit LE)
/// - Header timestamp (`UInt64` ns LE) is the timestamp of the LAST sample in the packet.
/// - Raw accelerometer outputs specific force in milli-g (`+1g` up when stationary); converted to
/// canonical Apple CoreMotion convention (`gravity` downward unit vector, `userAccel` aligned so
/// `verticalAccel = -dot(userAccel, gravity)` is positive on upward acceleration).
public enum PolarPMDDecoder {
    public static let pmdServiceUUIDString = "FB005C80-02E7-F387-1CAD-8ACD2D8DF0C8"
    public static let pmdControlPointUUIDString = "FB005C81-02E7-F387-1CAD-8ACD2D8DF0C8"
    public static let pmdDataUUIDString = "FB005C82-02E7-F387-1CAD-8ACD2D8DF0C8"

    public static let measurementTypeACC: UInt8 = 0x02

 /// Builds the Polar PMD Control Point command to start 3-axis accelerometer streaming.
    public static func buildStartAccelerometerCommand(
        sampleRateHz: UInt16 = 50,
        resolutionBits: UInt16 = 16,
        rangeG: UInt16 = 8
    ) -> Data {
        let bytes: [UInt8] = [
            0x02, // OpCode: START_MEASUREMENT
            measurementTypeACC,
            0x00, 0x01, UInt8(sampleRateHz & 0xFF), UInt8((sampleRateHz >> 8) & 0xFF),
            0x01, 0x01, UInt8(resolutionBits & 0xFF), UInt8((resolutionBits >> 8) & 0xFF),
            0x02, 0x01, UInt8(rangeG & 0xFF), UInt8((rangeG >> 8) & 0xFF),
        ]
        return Data(bytes)
    }

    public static func buildStopAccelerometerCommand() -> Data {
        Data([0x03, measurementTypeACC])
    }

 /// Decodes a Polar PMD Accelerometer notification packet into canonical `NormalizedIMUFrame` samples.
    public static func decodeAccelerometerData(
        _ data: Data,
        sampleRateHz: Double = 50.0,
        placement: SensorPlacement = .chest,
        latestHeartRateBPM: Double? = nil,
        gravityTracker: inout PolarPMDGravityTracker
    ) -> [NormalizedIMUFrame] {
        let bytes = [UInt8](data)
 // PMD header: [0] measurementType, [1..8] endTimestamp (UInt64 ns LE), [9] frameType
        guard bytes.count >= 10, bytes[0] == measurementTypeACC else { return [] }

        var tsNs: UInt64 = 0
        for i in 0..<8 {
            tsNs |= UInt64(bytes[1 + i]) << UInt64(i * 8)
        }
        let endTimestamp = Double(tsNs) / 1_000_000_000.0
        let frameType = bytes[9]
        let isCompressed = (frameType & 0x80) != 0
        let sampleWidthCode = frameType & 0x7F
        let bytesPerSample: Int
        switch sampleWidthCode {
        case 0x00: bytesPerSample = 1 // 8-bit signed
        case 0x01: bytesPerSample = 2 // 16-bit signed LE (standard Polar H10 / Verity Sense)
        case 0x02: bytesPerSample = 3 // 24-bit signed LE
        default: return []
        }

        let payload = Array(bytes[10...])
        let dt = 1.0 / max(1.0, sampleRateHz)

        let rawSamplesMG: [(x: Int32, y: Int32, z: Int32)]
        if isCompressed {
            rawSamplesMG = decodeDeltaCompressedTriplets(payload, bytesPerRefSample: bytesPerSample)
        } else {
            rawSamplesMG = decodeUncompressedTriplets(payload, bytesPerSample: bytesPerSample)
        }

        guard !rawSamplesMG.isEmpty else { return [] }

 // Specific-force MEMS accel: stationary strap measures (+g_up).
 // Apple CoreMotion convention: gravity points downward (-g_up), and
 // verticalAccel = -dot(userAccel, gravity) is positive when accelerating upward:
 // specificForceG = userAccel_apple - gravity_apple => gravity_apple ≈ -mean(specificForceG)
 // userAccel_apple = specificForceG + gravity_apple
        var estGravity: SIMD3<Double>
        if let existing = gravityTracker.gravityUnit {
            estGravity = existing
        } else {
            let initSF = SIMD3<Double>(
                Double(rawSamplesMG[0].x) / 1000.0,
                Double(rawSamplesMG[0].y) / 1000.0,
                Double(rawSamplesMG[0].z) / 1000.0
            )
            let sfLen = simd_length(initSF)
            estGravity = sfLen > 0.25 ? (-initSF / sfLen) : SIMD3<Double>(0, -1, 0)
        }

        let alpha = 0.04
        let sampleCount = rawSamplesMG.count
        var frames: [NormalizedIMUFrame] = []
        frames.reserveCapacity(sampleCount)

        for (idx, sample) in rawSamplesMG.enumerated() {
            let specificForceG = SIMD3<Double>(
                Double(sample.x) / 1000.0,
                Double(sample.y) / 1000.0,
                Double(sample.z) / 1000.0
            )
 // Smoothly track downward gravity = -lowpass(specificForceG)
            let targetGrav = -specificForceG
            let blended = estGravity * (1.0 - alpha) + targetGrav * alpha
            let gLen = simd_length(blended)
            if gLen > 0.25 {
                estGravity = blended / gLen
            }
 // Linear upward acceleration in Apple CoreMotion sign convention
            let userAccel = specificForceG + estGravity
 // Polar PMD header timestamp marks the LAST sample in the packet
            let sampleTimestamp = max(0, endTimestamp - Double(sampleCount - 1 - idx) * dt)
            let frame = NormalizedIMUFrame(
                timestamp: sampleTimestamp,
                userAccel: userAccel,
                gravity: estGravity,
                rotationRate: .zero,
                attitudeQuat: nil,
                heartRateBPM: latestHeartRateBPM,
                placement: placement
            )
            if frame.hasFiniteIMU {
                frames.append(frame)
            }
        }
        gravityTracker.gravityUnit = estGravity
        return frames
    }

 /// Stateless overload for single-packet decoding and tests.
    public static func decodeAccelerometerData(
        _ data: Data,
        sampleRateHz: Double = 50.0,
        placement: SensorPlacement = .chest,
        latestHeartRateBPM: Double? = nil
    ) -> [NormalizedIMUFrame] {
        var tracker = PolarPMDGravityTracker()
        return decodeAccelerometerData(
            data,
            sampleRateHz: sampleRateHz,
            placement: placement,
            latestHeartRateBPM: latestHeartRateBPM,
            gravityTracker: &tracker
        )
    }

    private static func decodeSignedLE(_ bytes: [UInt8], offset: Int, width: Int) -> Int32 {
        switch width {
        case 1:
            return Int32(Int8(bitPattern: bytes[offset]))
        case 2:
            let u = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            return Int32(Int16(bitPattern: u))
        case 3:
            var raw = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
            if (raw & 0x0080_0000) != 0 {
                raw |= 0xFF00_0000
            }
            return Int32(bitPattern: raw)
        default:
            return 0
        }
    }

    private static func decodeUncompressedTriplets(_ payload: [UInt8], bytesPerSample: Int) -> [(Int32, Int32, Int32)] {
        let stride = bytesPerSample * 3
        guard stride > 0 else { return [] }
        let count = payload.count / stride
        guard count > 0 else { return [] }
        var samples: [(Int32, Int32, Int32)] = []
        samples.reserveCapacity(count)
        for i in 0..<count {
            let base = i * stride
            let x = decodeSignedLE(payload, offset: base, width: bytesPerSample)
            let y = decodeSignedLE(payload, offset: base + bytesPerSample, width: bytesPerSample)
            let z = decodeSignedLE(payload, offset: base + 2 * bytesPerSample, width: bytesPerSample)
            samples.append((x, y, z))
        }
        return samples
    }

    private static func decodeDeltaCompressedTriplets(_ payload: [UInt8], bytesPerRefSample: Int) -> [(Int32, Int32, Int32)] {
        let refBytes = bytesPerRefSample * 3
        let headerBytes = refBytes + 2
        guard payload.count >= headerBytes else { return [] }
        var cursor = 0
        var out: [(Int32, Int32, Int32)] = []

        while cursor + headerBytes <= payload.count {
            var refX = decodeSignedLE(payload, offset: cursor, width: bytesPerRefSample)
            var refY = decodeSignedLE(payload, offset: cursor + bytesPerRefSample, width: bytesPerRefSample)
            var refZ = decodeSignedLE(payload, offset: cursor + 2 * bytesPerRefSample, width: bytesPerRefSample)
            let deltaBits = Int(payload[cursor + refBytes])
            let deltaCount = Int(payload[cursor + refBytes + 1])
            cursor += headerBytes

            out.append((refX, refY, refZ))
            guard deltaBits >= 1, deltaBits <= 24, deltaCount > 0 else { break }

            let totalBits = deltaBits * 3 * deltaCount
            let neededBytes = (totalBits + 7) / 8
            guard cursor + neededBytes <= payload.count else { break }

            var bitOffset = cursor * 8
            for _ in 0..<deltaCount {
                let dx = readSignedBits(from: payload, bitOffset: bitOffset, bitWidth: deltaBits)
                bitOffset += deltaBits
                let dy = readSignedBits(from: payload, bitOffset: bitOffset, bitWidth: deltaBits)
                bitOffset += deltaBits
                let dz = readSignedBits(from: payload, bitOffset: bitOffset, bitWidth: deltaBits)
                bitOffset += deltaBits
                refX &+= dx
                refY &+= dy
                refZ &+= dz
                out.append((refX, refY, refZ))
            }
            cursor += neededBytes
        }
        return out
    }

    private static func readSignedBits(from bytes: [UInt8], bitOffset: Int, bitWidth: Int) -> Int32 {
        var raw: UInt32 = 0
        for b in 0..<bitWidth {
            let absBit = bitOffset + b
            let byteIndex = absBit >> 3
            let bitInByte = absBit & 7
            let bit = UInt32((bytes[byteIndex] >> bitInByte) & 1)
            raw |= (bit << UInt32(b))
        }
        let signBit: UInt32 = 1 << UInt32(bitWidth - 1)
        if (raw & signBit) != 0 {
            let mask: UInt32 = ~((1 << UInt32(bitWidth)) - 1)
            return Int32(bitPattern: raw | mask)
        }
        return Int32(bitPattern: raw)
    }
}

/// Vendor-agnostic Bluetooth SIG Heart Rate Measurement (0x2A37) + HRV RMSSD utilities.
public enum BluetoothHeartRateDecoder {
    public static func decodeHeartRateWithRR(_ data: Data) -> HeartRateMeasurementPacket? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        let flags = bytes[0]
        let isUInt16HR = (flags & 0x01) != 0
        let hasEnergyExpended = (flags & 0x08) != 0
        let hasRRIntervals = (flags & 0x10) != 0

        var cursor = 1
        let bpm: Double
        if isUInt16HR {
            guard bytes.count >= 3 else { return nil }
            let raw = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
            bpm = Double(raw)
            cursor = 3
        } else {
            bpm = Double(bytes[1])
            cursor = 2
        }

        if hasEnergyExpended {
            cursor += 2
        }

        var rrMs: [Double] = []
        if hasRRIntervals {
            while cursor + 1 < bytes.count {
                let rawTicks = UInt16(bytes[cursor]) | (UInt16(bytes[cursor + 1]) << 8)
                cursor += 2
                let ms = (Double(rawTicks) / 1024.0) * 1000.0
                if ms >= 250.0 && ms <= 2500.0 {
                    rrMs.append(ms)
                }
            }
        }
        return HeartRateMeasurementPacket(bpm: bpm, rrIntervalsMs: rrMs)
    }

    public static func computeRMSSD(rrIntervalsMs: [Double]) -> Double? {
        let valid = rrIntervalsMs.filter { $0.isFinite && $0 >= 300.0 && $0 <= 2000.0 }
        guard valid.count >= 3 else { return nil }

        var sumSqDiff = 0.0
        var count = 0
        for i in 1..<valid.count {
            let prev = valid[i - 1]
            let curr = valid[i]
            let relJump = abs(curr - prev) / max(prev, 1.0)
            guard relJump <= 0.25 else { continue }
            let diff = curr - prev
            sumSqDiff += diff * diff
            count += 1
        }
        guard count >= 2 else { return nil }
        return sqrt(sumSqDiff / Double(count))
    }
}
