import Foundation
import simd
import WearableBridge

/// Simple first-order IIR low-pass filter for scalar signals.
public struct OnePoleLowPass: Sendable {
    private var alpha: Double
    private var value: Double?

    public init(cutoffHz: Double, sampleRateHz: Double) {
        let rc = 1.0 / (2.0 * .pi * max(0.01, cutoffHz))
        let dt = 1.0 / max(1.0, sampleRateHz)
        self.alpha = dt / (rc + dt)
    }

    public mutating func filter(_ input: Double) -> Double {
        guard input.isFinite else { return value ?? 0 }
        guard let prev = value else {
            value = input
            return input
        }
        let next = prev + alpha * (input - prev)
        value = next
        return next
    }

    public mutating func reset() {
        value = nil
    }
}

/// First-order bandpass filter (high-pass removes DC drift, low-pass removes high-frequency jitter).
public struct BandPassFilter: Sendable {
    private var lowPass: OnePoleLowPass
    private var dcEstimator: OnePoleLowPass

    public init(lowCutHz: Double = 0.20, highCutHz: Double = 3.2, sampleRateHz: Double = 50.0) {
        self.dcEstimator = OnePoleLowPass(cutoffHz: lowCutHz, sampleRateHz: sampleRateHz)
        self.lowPass = OnePoleLowPass(cutoffHz: highCutHz, sampleRateHz: sampleRateHz)
    }

    public mutating func filter(_ input: Double) -> Double {
        let smoothed = lowPass.filter(input)
        let baseline = dcEstimator.filter(smoothed)
        return smoothed - baseline
    }

    public mutating func reset() {
        lowPass.reset()
        dcEstimator.reset()
    }
}

/// Vector 3D bandpass filter for tri-axial IMU streams.
public struct Vector3BandPassFilter: Sendable {
    private var fx: BandPassFilter
    private var fy: BandPassFilter
    private var fz: BandPassFilter

    public init(lowCutHz: Double = 0.20, highCutHz: Double = 3.2, sampleRateHz: Double = 50.0) {
        self.fx = BandPassFilter(lowCutHz: lowCutHz, highCutHz: highCutHz, sampleRateHz: sampleRateHz)
        self.fy = BandPassFilter(lowCutHz: lowCutHz, highCutHz: highCutHz, sampleRateHz: sampleRateHz)
        self.fz = BandPassFilter(lowCutHz: lowCutHz, highCutHz: highCutHz, sampleRateHz: sampleRateHz)
    }

    public mutating func filter(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(fx.filter(v.x), fy.filter(v.y), fz.filter(v.z))
    }

    public mutating func reset() {
        fx.reset()
        fy.reset()
        fz.reset()
    }
}

/// Extracts the principal axis of variation from a window of 3D vectors using fast power iteration.
/// Ensures sign consistency with a previous reference axis so real-time projections don't randomly flip sign.
public enum PrincipalAxisExtractor {
    public static func dominantAxis(
        from vectors: [SIMD3<Double>],
        referenceAxis: SIMD3<Double>? = nil
    ) -> SIMD3<Double> {
        guard vectors.count >= 4 else {
            return referenceAxis ?? SIMD3(0, 1, 0)
        }

 // Compute mean
        var mean = SIMD3<Double>.zero
        for v in vectors { mean += v }
        mean /= Double(vectors.count)

 // Compute 3x3 symmetric covariance matrix
        var xx = 0.0, xy = 0.0, xz = 0.0
        var yy = 0.0, yz = 0.0, zz = 0.0
        for v in vectors {
            let d = v - mean
            xx += d.x * d.x
            xy += d.x * d.y
            xz += d.x * d.z
            yy += d.y * d.y
            yz += d.y * d.z
            zz += d.z * d.z
        }

 // Power iteration for top eigenvector
        var axis = referenceAxis ?? SIMD3(0.577, 0.577, 0.577)
        if simd_length(axis) < 1e-6 { axis = SIMD3(0, 1, 0) }
        axis = simd_normalize(axis)

        for _ in 0..<12 {
            let next = SIMD3<Double>(
                xx * axis.x + xy * axis.y + xz * axis.z,
                xy * axis.x + yy * axis.y + yz * axis.z,
                xz * axis.x + yz * axis.y + zz * axis.z
            )
            let len = simd_length(next)
            guard len > 1e-9 else { break }
            axis = next / len
        }

 // Keep sign aligned with reference axis (or positive Y/Z fallback)
        if let ref = referenceAxis, simd_dot(axis, ref) < 0 {
            axis = -axis
        } else if referenceAxis == nil && (axis.x + axis.y + axis.z) < 0 {
            axis = -axis
        }
        return axis
    }
}
