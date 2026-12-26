import Foundation
import simd
import WearableBridge

/// Velocity-Based Training (VBT) & rep-tempo analytics derived directly from 50 Hz Watch IMU
/// during a completed set (zero extra hardware required).
public struct SetVelocityMetrics: Codable, Sendable, Equatable, Hashable {
    public let meanConcentricVelocityMPS: Double
    public let peakConcentricVelocityMPS: Double
 /// Percentage drop in concentric speed from strongest early rep to final rep (0...100).
    public let velocityLossPercent: Double
 /// Estimated Reps in Reserve (0.0...5.0) from Sánchez-Medina / González-Badillo velocity-loss curve.
    public let estimatedRIR: Double
    public let meanEccentricSeconds: Double
    public let meanConcentricSeconds: Double
 /// Standard lifting tempo string (`Ecc-PauseBottom-Con-PauseTop`, e.g. `"2-0-1-0"`).
    public let tempoNotation: String
 /// Range-of-motion amplitude consistency across reps (0...100%).
    public let romConsistencyPercent: Double
    public let repVelocitiesMPS: [Double]
 /// Estimated mean linear displacement (range of motion) per rep in centimeters (`5...160 cm`).
    public let meanROMCm: Double?
 /// True when per-rep Zero-Velocity Updates (ZUPT) anchored at neural rep turnarounds were applied.
    public let usedZUPT: Bool

    public init(
        meanConcentricVelocityMPS: Double,
        peakConcentricVelocityMPS: Double,
        velocityLossPercent: Double,
        estimatedRIR: Double,
        meanEccentricSeconds: Double,
        meanConcentricSeconds: Double,
        tempoNotation: String,
        romConsistencyPercent: Double,
        repVelocitiesMPS: [Double] = [],
        meanROMCm: Double? = nil,
        usedZUPT: Bool = false
    ) {
        self.meanConcentricVelocityMPS = meanConcentricVelocityMPS
        self.peakConcentricVelocityMPS = peakConcentricVelocityMPS
        self.velocityLossPercent = velocityLossPercent
        self.estimatedRIR = estimatedRIR
        self.meanEccentricSeconds = meanEccentricSeconds
        self.meanConcentricSeconds = meanConcentricSeconds
        self.tempoNotation = tempoNotation
        self.romConsistencyPercent = romConsistencyPercent
        self.repVelocitiesMPS = repVelocitiesMPS
        self.meanROMCm = meanROMCm
        self.usedZUPT = usedZUPT
    }

    private enum CodingKeys: String, CodingKey {
        case meanConcentricVelocityMPS
        case peakConcentricVelocityMPS
        case velocityLossPercent
        case estimatedRIR
        case meanEccentricSeconds
        case meanConcentricSeconds
        case tempoNotation
        case romConsistencyPercent
        case repVelocitiesMPS
        case meanROMCm
        case usedZUPT
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.meanConcentricVelocityMPS = try c.decode(Double.self, forKey: .meanConcentricVelocityMPS)
        self.peakConcentricVelocityMPS = try c.decode(Double.self, forKey: .peakConcentricVelocityMPS)
        self.velocityLossPercent = try c.decode(Double.self, forKey: .velocityLossPercent)
        self.estimatedRIR = try c.decode(Double.self, forKey: .estimatedRIR)
        self.meanEccentricSeconds = try c.decode(Double.self, forKey: .meanEccentricSeconds)
        self.meanConcentricSeconds = try c.decode(Double.self, forKey: .meanConcentricSeconds)
        self.tempoNotation = try c.decode(String.self, forKey: .tempoNotation)
        self.romConsistencyPercent = try c.decode(Double.self, forKey: .romConsistencyPercent)
        self.repVelocitiesMPS = try c.decodeIfPresent([Double].self, forKey: .repVelocitiesMPS) ?? []
        self.meanROMCm = try c.decodeIfPresent(Double.self, forKey: .meanROMCm)
        self.usedZUPT = try c.decodeIfPresent(Bool.self, forKey: .usedZUPT) ?? false
    }

    public var compactBadgeText: String {
        String(format: "%.2f m/s · %.0f%% VL · ~%.0f RIR · %@", meanConcentricVelocityMPS, velocityLossPercent, estimatedRIR, tempoNotation)
    }

    public var formattedROMText: String? {
        guard let rom = meanROMCm, rom.isFinite, rom >= 5 else { return nil }
        return "\(Int(rom.rounded())) cm"
    }
}

/// Computes rep-by-rep concentric speed, velocity loss, tempo, estimated RIR, ROM (cm), and consistency
/// from normalized 50 Hz wrist IMU frames using quaternion world-frame projection and neural-turnaround ZUPT.
public enum VelocityBasedTrainingEngine {
    private static let gravityMPS2: Double = 9.80665

    public static func analyze(
        frames: [NormalizedIMUFrame],
        repCount: Int,
        sampleRateHz: Double = 50.0,
        dominantAxis: SIMD3<Double>? = nil,
        repTurnaroundIndices: [Int] = []
    ) -> SetVelocityMetrics? {
        guard frames.count >= 40, repCount >= 1, sampleRateHz > 5 else { return nil }
        let dt = 1.0 / sampleRateHz

 // Extract signed linear acceleration (m/s^2) along the primary lift axis, using yaw-free
 // quaternion world-frame rotation whenever valid unit attitudeQuat samples are present.
        let rawAccel = extractPrimaryAxisAcceleration(frames: frames, dominantAxis: dominantAxis)
        guard rawAccel.count >= 40 else { return nil }

 // Prefer exact neural-turnaround per-rep Zero-Velocity Updates (ZUPT) when >= 2 valid turnarounds exist.
        let cleanTurnarounds = sanitizeTurnarounds(repTurnaroundIndices, count: rawAccel.count, minSpacing: max(10, Int(0.25 * sampleRateHz)))
        if cleanTurnarounds.count >= 2 {
            var zuptSpans: [(Int, Int)] = []
            zuptSpans.reserveCapacity(cleanTurnarounds.count - 1)
            for k in 0..<(cleanTurnarounds.count - 1) {
                let lo = cleanTurnarounds[k]
                let hi = cleanTurnarounds[k + 1]
                if hi - lo >= 10 {
                    zuptSpans.append((lo, hi))
                }
            }
            if !zuptSpans.isEmpty, let metrics = analyzeZUPTSpans(rawAccel: rawAccel, spans: zuptSpans, dt: dt) {
                return metrics
            }
        }

 // Fallback: leaky high-pass trapezoidal integration partitioned across `repCount` spans
        return analyzeLeakyFallback(rawAccel: rawAccel, repCount: repCount, dt: dt)
    }

 // MARK: - World-Frame Quaternion Acceleration Projection

    private static func extractPrimaryAxisAcceleration(
        frames: [NormalizedIMUFrame],
        dominantAxis: SIMD3<Double>?
    ) -> [Double] {
 // Check whether >= 80% of frames carry a finite near-unit attitude quaternion (x, y, z, w).
        var validQuatCount = 0
        for f in frames {
            if let q = f.attitudeQuat, isValidUnitQuaternion(q) {
                validQuatCount += 1
            }
        }
        if validQuatCount * 5 >= frames.count * 4 {
            return extractWorldFrameAcceleration(frames: frames)
        }

        let fixedAxis: SIMD3<Double>? = dominantAxis.flatMap { axis in
            let len = simd_length(axis)
            return len > 0.2 ? (axis / len) : nil
        }

        var rawAccel = [Double]()
        rawAccel.reserveCapacity(frames.count)
        for frame in frames {
            let accelG: Double = fixedAxis.map { simd_dot(frame.userAccel, $0) } ?? frame.verticalAccel
            let aVal = accelG * gravityMPS2
            rawAccel.append(aVal.isFinite ? aVal : 0)
        }
        return rawAccel
    }

 /// Rotates each frame's `userAccel` into a consistent world frame via `attitudeQuat`, choosing
 /// `q` vs `conj(q)` automatically by minimizing rotated gravity variance across the set so both
 /// body-to-world and world-to-body quaternion conventions align cleanly without wrist-twist drift.
    private static func extractWorldFrameAcceleration(frames: [NormalizedIMUFrame]) -> [Double] {
        var fwdGrav: [SIMD3<Double>] = []
        var invGrav: [SIMD3<Double>] = []
        fwdGrav.reserveCapacity(frames.count)
        invGrav.reserveCapacity(frames.count)

        for f in frames {
            guard let q = f.attitudeQuat, isValidUnitQuaternion(q) else { continue }
            let gLen = simd_length(f.gravity)
            guard gLen > 0.1 else { continue }
            let gUnit = f.gravity / gLen
            fwdGrav.append(rotate(vector: gUnit, byNormalizedQuat: normalizeQuat(q)))
            invGrav.append(rotate(vector: gUnit, byNormalizedQuat: conjugateQuat(normalizeQuat(q))))
        }

        let useConjugate: Bool = {
            guard fwdGrav.count >= 4 else { return false }
            let varFwd = vectorVariance(fwdGrav)
            let varInv = vectorVariance(invGrav)
            if varInv + 1e-4 < varFwd * 0.65 {
                return true
            }
            if varFwd + 1e-4 < varInv * 0.65 {
                return false
            }
 // Constant-attitude tie-breaker: prefer convention whose world gravity aligns with a cardinal world axis.
            let meanFwd = vectorMean(fwdGrav)
            let meanInv = vectorMean(invGrav)
            let alignFwd = max(abs(meanFwd.z), abs(meanFwd.y))
            let alignInv = max(abs(meanInv.z), abs(meanInv.y))
            return alignInv > alignFwd + 0.05
        }()

        var worldAccel: [SIMD3<Double>] = []
        var worldGravSum = SIMD3<Double>.zero
        var worldGravCount = 0.0
        worldAccel.reserveCapacity(frames.count)

        var lastValidQuat = SIMD4<Double>(0, 0, 0, 1)
        for f in frames {
            let qNorm: SIMD4<Double>
            if let q = f.attitudeQuat, isValidUnitQuaternion(q) {
                let nq = normalizeQuat(q)
                qNorm = useConjugate ? conjugateQuat(nq) : nq
                lastValidQuat = qNorm
            } else {
                qNorm = lastValidQuat
            }
            let aW = rotate(vector: f.userAccel, byNormalizedQuat: qNorm)
            worldAccel.append(aW)
            let gLen = simd_length(f.gravity)
            if gLen > 0.1 {
                worldGravSum += rotate(vector: f.gravity / gLen, byNormalizedQuat: qNorm)
                worldGravCount += 1
            }
        }

 // World-frame up vector (opposing world gravity)
        let worldUp: SIMD3<Double> = {
            guard worldGravCount > 0 else { return SIMD3(0, 0, 1) }
            let meanG = worldGravSum / worldGravCount
            let len = simd_length(meanG)
            return len > 0.1 ? (-meanG / len) : SIMD3(0, 0, 1)
        }()

 // Remove DC mean in world frame before principal-axis extraction so constant bias doesn't tilt the axis
        let meanWorldA = vectorMean(worldAccel)
        let centered = worldAccel.map { $0 - meanWorldA }
        var worldAxis = PrincipalAxisExtractor.dominantAxis(from: centered, referenceAxis: worldUp)
 // Orient principal lift axis positively with upward vertical motion when vertical projection is meaningful
        if simd_dot(worldAxis, worldUp) < -0.15 {
            worldAxis = -worldAxis
        }

 // If motion is overwhelmingly vertical (> 70% energy along worldUp), snap strictly to worldUp
 // for optimal gravity-aligned vertical velocity & ROM accuracy.
        var vertSq = 0.0
        var totalSq = 0.0
        for a in centered {
            let v = simd_dot(a, worldUp)
            vertSq += v * v
            totalSq += simd_length_squared(a)
        }
        let liftAxis = (totalSq > 1e-8 && (vertSq / totalSq) >= 0.70) ? worldUp : worldAxis

        return worldAccel.map { a in
            let val = simd_dot(a, liftAxis) * gravityMPS2
            return val.isFinite ? val : 0
        }
    }

 // MARK: - Per-Rep Neural-Turnaround ZUPT Analysis

    private static func analyzeZUPTSpans(
        rawAccel: [Double],
        spans: [(Int, Int)],
        dt: Double
    ) -> SetVelocityMetrics? {
        var repMeanConVel = [Double]()
        var repPeakConVel = [Double]()
        var repConDurs = [Double]()
        var repEccDurs = [Double]()
        var repROMMeters = [Double]()
        var repTotalDurs = [Double]()

        for (lo, hi) in spans {
            let count = hi - lo + 1
            guard count >= 10 else { continue }

 // 1. Trapezoidal velocity integration starting from v(lo) = 0
            var vRaw = [Double](repeating: 0, count: count)
            for k in 1..<count {
                let a0 = rawAccel[lo + k - 1]
                let a1 = rawAccel[lo + k]
                vRaw[k] = vRaw[k - 1] + 0.5 * (a0 + a1) * dt
            }

 // 2. Exact Zero-Velocity Update (ZUPT): enforce v(lo) = 0 and v(hi) = 0 by subtracting linear drift
            let endVelDrift = vRaw[count - 1]
            let invSpan = 1.0 / Double(count - 1)
            var vZUPT = [Double](repeating: 0, count: count)
            for k in 0..<count {
                vZUPT[k] = vRaw[k] - endVelDrift * (Double(k) * invSpan)
            }

 // 3. Trapezoidal displacement integration with linear closure (full cycle starts/ends at same turnaround)
            var xRaw = [Double](repeating: 0, count: count)
            for k in 1..<count {
                xRaw[k] = xRaw[k - 1] + 0.5 * (vZUPT[k - 1] + vZUPT[k]) * dt
            }
            let endPosDrift = xRaw[count - 1]
            var minX = 0.0
            var maxX = 0.0
            for k in 0..<count {
                let xk = xRaw[k] - endPosDrift * (Double(k) * invSpan)
                minX = min(minX, xk)
                maxX = max(maxX, xk)
            }
            let romM = max(0.01, maxX - minX)

            let posV = vZUPT.filter { $0 > 0.04 }
            let negV = vZUPT.filter { $0 < -0.04 }
            let peakPos = vZUPT.max() ?? 0
            let peakNeg = abs(vZUPT.min() ?? 0)
            let usePos = peakPos >= peakNeg * 0.85
            let conSamples = usePos ? posV : negV.map(abs)
            let eccSamples = usePos ? negV.map(abs) : posV

            let meanCon = conSamples.isEmpty
                ? (vZUPT.map(abs).reduce(0, +) / Double(vZUPT.count))
                : (conSamples.reduce(0, +) / Double(conSamples.count))
            let peakCon = conSamples.max() ?? max(peakPos, peakNeg)
            let conDur = max(0.25, Double(max(1, conSamples.count)) * dt)
            let eccDur = max(0.25, Double(max(1, eccSamples.count)) * dt)

            repMeanConVel.append(min(2.5, max(0.05, meanCon)))
            repPeakConVel.append(min(3.5, max(0.08, peakCon)))
            repConDurs.append(conDur)
            repEccDurs.append(eccDur)
            repROMMeters.append(romM)
            repTotalDurs.append(Double(count - 1) * dt)
        }

        return assembleMetrics(
            repMeanConVel: repMeanConVel,
            repPeakConVel: repPeakConVel,
            repConDurs: repConDurs,
            repEccDurs: repEccDurs,
            repROMMeters: repROMMeters,
            meanRepWindowSeconds: repTotalDurs.isEmpty ? 2.0 : (repTotalDurs.reduce(0, +) / Double(repTotalDurs.count)),
            usedZUPT: true
        )
    }

 // MARK: - Leaky High-Pass Fallback (When Neural Turnarounds Are Unavailable)

    private static func analyzeLeakyFallback(
        rawAccel: [Double],
        repCount: Int,
        dt: Double
    ) -> SetVelocityMetrics? {
        let meanA = rawAccel.reduce(0, +) / Double(rawAccel.count)
        var velocity = [Double](repeating: 0, count: rawAccel.count)
        var displacement = [Double](repeating: 0, count: rawAccel.count)
        let velLeak = exp(-dt / 0.85)
        let posLeak = exp(-dt / 1.40)

        var vPrev = 0.0
        var pPrev = 0.0
        for i in 0..<rawAccel.count {
            let a = rawAccel[i] - meanA
            let v = velLeak * vPrev + a * dt
            let p = posLeak * pPrev + v * dt
            velocity[i] = v
            displacement[i] = p
            vPrev = v
            pPrev = p
        }

        let n = velocity.count
        let clampedReps = max(1, min(repCount, n / 15))
        let windowLen = max(12, n / clampedReps)

        var repMeanConVel = [Double]()
        var repPeakConVel = [Double]()
        var repConDurs = [Double]()
        var repEccDurs = [Double]()
        var repROMMeters = [Double]()

        for r in 0..<clampedReps {
            let lo = r * windowLen
            let hi = (r == clampedReps - 1) ? n : min(n, (r + 1) * windowLen)
            guard hi - lo >= 8 else { continue }

            let vSlice = velocity[lo..<hi]
            let pSlice = displacement[lo..<hi]
            let posV = vSlice.filter { $0 > 0.04 }
            let negV = vSlice.filter { $0 < -0.04 }

            let peakPos = vSlice.max() ?? 0
            let peakNeg = abs(vSlice.min() ?? 0)
            let usePos = peakPos >= peakNeg * 0.85
            let conSamples = usePos ? posV : negV.map(abs)
            let eccSamples = usePos ? negV.map(abs) : posV

            let meanCon = conSamples.isEmpty
                ? (vSlice.map(abs).reduce(0, +) / Double(vSlice.count))
                : (conSamples.reduce(0, +) / Double(conSamples.count))
            let peakCon = conSamples.max() ?? max(peakPos, peakNeg)
            let conDur = max(0.25, Double(max(1, conSamples.count)) * dt)
            let eccDur = max(0.25, Double(max(1, eccSamples.count)) * dt)
            let rom = (pSlice.max() ?? 0) - (pSlice.min() ?? 0)

            repMeanConVel.append(min(2.5, max(0.05, meanCon)))
            repPeakConVel.append(min(3.5, max(0.08, peakCon)))
            repConDurs.append(conDur)
            repEccDurs.append(eccDur)
            repROMMeters.append(max(0.01, rom))
        }

        return assembleMetrics(
            repMeanConVel: repMeanConVel,
            repPeakConVel: repPeakConVel,
            repConDurs: repConDurs,
            repEccDurs: repEccDurs,
            repROMMeters: repROMMeters,
            meanRepWindowSeconds: Double(windowLen) * dt,
            usedZUPT: false
        )
    }

 // MARK: - Shared Aggregation & Quaternion Utilities

    private static func assembleMetrics(
        repMeanConVel: [Double],
        repPeakConVel: [Double],
        repConDurs: [Double],
        repEccDurs: [Double],
        repROMMeters: [Double],
        meanRepWindowSeconds: Double,
        usedZUPT: Bool
    ) -> SetVelocityMetrics? {
        guard !repMeanConVel.isEmpty else { return nil }

        let overallMeanVel = repMeanConVel.reduce(0, +) / Double(repMeanConVel.count)
        let overallPeakVel = repPeakConVel.max() ?? overallMeanVel

        let earlyCount = min(2, repMeanConVel.count)
        let bestEarly = repMeanConVel.prefix(earlyCount).max() ?? overallMeanVel
        let lastVel: Double
        if repMeanConVel.count >= 4 {
            lastVel = (repMeanConVel[repMeanConVel.count - 1] + repMeanConVel[repMeanConVel.count - 2]) * 0.5
        } else {
            lastVel = repMeanConVel.last ?? overallMeanVel
        }
        let rawLoss = bestEarly > 1e-4 ? ((bestEarly - lastVel) / bestEarly) * 100.0 : 0.0
        let velocityLoss = max(0.0, min(65.0, rawLoss))

        let rir: Double
        if repMeanConVel.count <= 2 {
            rir = max(1.0, min(5.0, 4.0 - velocityLoss / 15.0))
        } else {
            rir = max(0.0, min(5.0, 4.6 - (velocityLoss / 9.5)))
        }

        let meanEcc = repEccDurs.reduce(0, +) / Double(repEccDurs.count)
        let meanCon = repConDurs.reduce(0, +) / Double(repConDurs.count)
        let pauseBudget = max(0.0, meanRepWindowSeconds - (meanEcc + meanCon))
        let pauseBottom = Int((pauseBudget * 0.5).rounded())
        let pauseTop = Int((pauseBudget * 0.5).rounded())
        let tempoStr = "\(max(1, Int(meanEcc.rounded())))-\(pauseBottom)-\(max(1, Int(meanCon.rounded())))-\(pauseTop)"

        let meanROMMeters = repROMMeters.reduce(0, +) / Double(repROMMeters.count)
        let romVar = repROMMeters.reduce(0.0) { $0 + pow($1 - meanROMMeters, 2) } / Double(repROMMeters.count)
        let romCV = meanROMMeters > 1e-4 ? sqrt(romVar) / meanROMMeters : 0.0
        let romConsistency = max(0.0, min(100.0, (1.0 - romCV) * 100.0))

        let rawROMCm = meanROMMeters * 100.0
        let clampedROMCm: Double? = rawROMCm.isFinite && rawROMCm >= 5.0
            ? min(160.0, rawROMCm).rounded()
            : nil

        return SetVelocityMetrics(
            meanConcentricVelocityMPS: (overallMeanVel * 100).rounded() / 100,
            peakConcentricVelocityMPS: (overallPeakVel * 100).rounded() / 100,
            velocityLossPercent: (velocityLoss * 10).rounded() / 10,
            estimatedRIR: (rir * 2).rounded() / 2,
            meanEccentricSeconds: (meanEcc * 10).rounded() / 10,
            meanConcentricSeconds: (meanCon * 10).rounded() / 10,
            tempoNotation: tempoStr,
            romConsistencyPercent: romConsistency.rounded(),
            repVelocitiesMPS: repMeanConVel.map { ($0 * 100).rounded() / 100 },
            meanROMCm: clampedROMCm,
            usedZUPT: usedZUPT
        )
    }

    private static func sanitizeTurnarounds(_ indices: [Int], count: Int, minSpacing: Int) -> [Int] {
        let sorted = indices.filter { $0 >= 0 && $0 < count }.sorted()
        var out: [Int] = []
        for idx in sorted {
            if let last = out.last, idx - last < minSpacing {
                continue
            }
            out.append(idx)
        }
        return out
    }

    @inline(__always)
    private static func isValidUnitQuaternion(_ q: SIMD4<Double>) -> Bool {
        guard q.x.isFinite && q.y.isFinite && q.z.isFinite && q.w.isFinite else { return false }
        let lenSq = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w
        return lenSq >= 0.80 && lenSq <= 1.25
    }

    @inline(__always)
    private static func normalizeQuat(_ q: SIMD4<Double>) -> SIMD4<Double> {
        let len = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
        return len > 1e-9 ? (q / len) : SIMD4(0, 0, 0, 1)
    }

    @inline(__always)
    private static func conjugateQuat(_ q: SIMD4<Double>) -> SIMD4<Double> {
        SIMD4(-q.x, -q.y, -q.z, q.w)
    }

 /// Rotates a 3D vector by unit quaternion `q = (x, y, z, w)`: `v' = v + 2 * (q.xyz × (q.xyz × v + q.w * v))`.
    @inline(__always)
    static func rotate(vector v: SIMD3<Double>, byNormalizedQuat q: SIMD4<Double>) -> SIMD3<Double> {
        let u = SIMD3<Double>(q.x, q.y, q.z)
        let t = 2.0 * simd_cross(u, v)
        return v + q.w * t + simd_cross(u, t)
    }

    private static func vectorMean(_ vectors: [SIMD3<Double>]) -> SIMD3<Double> {
        guard !vectors.isEmpty else { return .zero }
        var sum = SIMD3<Double>.zero
        for v in vectors { sum += v }
        return sum / Double(vectors.count)
    }

    private static func vectorVariance(_ vectors: [SIMD3<Double>]) -> Double {
        guard !vectors.isEmpty else { return 0 }
        let m = vectorMean(vectors)
        var acc = 0.0
        for v in vectors {
            acc += simd_length_squared(v - m)
        }
        return acc / Double(vectors.count)
    }
}
