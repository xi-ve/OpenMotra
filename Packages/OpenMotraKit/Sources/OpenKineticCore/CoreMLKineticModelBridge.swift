import Foundation
import WearableBridge

#if canImport(CoreML)
import CoreML

/// Output of `CoreMLKineticModelBridge.predictExerciseWithEmbedding`.
public struct CoreMLExerciseOutput: Sendable, Equatable {
    public let predictions: [ExercisePrediction]
    public let embedding: [Float]?
 /// Calibrated probability of the `non_exercise` rejection class (0.0 if model has no rejection class).
    public let nonExerciseProbability: Double

    public init(
        predictions: [ExercisePrediction],
        embedding: [Float]? = nil,
        nonExerciseProbability: Double = 0.0
    ) {
        self.predictions = predictions
        self.embedding = embedding
        self.nonExerciseProbability = nonExerciseProbability
    }
}

/// Rich output of V2/V5 density-integral + peak-probability `OpenRepCounter`.
public struct NeuralRepCountResult: Sendable, Equatable {
    public let repCount: Int
    public let densityIntegral: Double
    public let peakCount: Int
    public let meanActiveProbability: Double
 /// Sample indices of detected neural rep turnarounds (for ZUPT VBT anchoring).
    public let peakIndices: [Int]

    public init(
        repCount: Int,
        densityIntegral: Double,
        peakCount: Int,
        meanActiveProbability: Double,
        peakIndices: [Int] = []
    ) {
        self.repCount = repCount
        self.densityIntegral = densityIntegral
        self.peakCount = peakCount
        self.meanActiveProbability = meanActiveProbability
        self.peakIndices = peakIndices
    }
}

/// Stage-B CoreML runtime loader for openly trained OpenMotra `.mlmodelc` packages
/// exported from `ml-pipeline/` (`OpenExerciseClassifier.mlmodelc`, `OpenRepCounter.mlmodelc`).
/// Supports V2 (12-ch/160-frame CosFace + 8-ch/256-frame U-Net density-integral) with
/// automatic shape introspection for backward compatibility.
public final class CoreMLKineticModelBridge: @unchecked Sendable {
    public static let nonExerciseClassID = "non_exercise"

    public private(set) var isExerciseModelLoaded: Bool = false
    public private(set) var isRepModelLoaded: Bool = false
    public private(set) var exerciseClassLabels: [String] = []
    public private(set) var classifierInputChannels: Int = 12
    public private(set) var classifierWindowFrames: Int = 160
    public private(set) var repCounterInputChannels: Int = 8
    public private(set) var repCounterWindowFrames: Int = 256

    private var exerciseModel: MLModel?
    private var repModel: MLModel?

    public init(bundle: Bundle = .main) {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine

        if let exURL = bundle.url(forResource: "OpenExerciseClassifier", withExtension: "mlmodelc"),
           let loaded = try? MLModel(contentsOf: exURL, configuration: config) {
            self.exerciseModel = loaded
            self.isExerciseModelLoaded = true
            self.exerciseClassLabels = Self.parseClassLabels(from: loaded)
            if let shape = loaded.modelDescription.inputDescriptionsByName["imu_window"]?.multiArrayConstraint?.shape,
               shape.count >= 3 {
                self.classifierInputChannels = shape[1].intValue
                self.classifierWindowFrames = shape[2].intValue
            }
        }

        if let repURL = bundle.url(forResource: "OpenRepCounter", withExtension: "mlmodelc"),
           let loaded = try? MLModel(contentsOf: repURL, configuration: config) {
            self.repModel = loaded
            self.isRepModelLoaded = true
            if let shape = loaded.modelDescription.inputDescriptionsByName["imu_window"]?.multiArrayConstraint?.shape,
               shape.count >= 3 {
                self.repCounterInputChannels = shape[1].intValue
                self.repCounterWindowFrames = shape[2].intValue
            }
        }
    }

    private static func parseClassLabels(from model: MLModel) -> [String] {
        if let labels = model.modelDescription.classLabels as? [String], !labels.isEmpty {
            return labels
        }
        if let creatorMeta = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String],
           let raw = creatorMeta["class_labels"],
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        return []
    }

 /// Maps right-wrist IMU frames to the canonical left-wrist crown-right training frame via exact
 /// sagittal reflection: polar vectors (-x, +y, +z), axial gyro pseudovector (+x, -y, -z).
    public static func canonicalizedLeftWrist(_ frame: NormalizedIMUFrame) -> NormalizedIMUFrame {
        frame.canonicalizedToLeftWrist()
    }

 /// Runs V2 multi-window CoreML exercise classification (up to 5 evenly spaced 3.2 s windows)
 /// with raw-logit averaging, temperature-calibrated softmax, and 64-D L2 embedding fusion.
    public func predictExerciseWithEmbedding(
        windowFrames: [NormalizedIMUFrame],
        maxWindows: Int = 5
    ) -> CoreMLExerciseOutput {
        guard let model = exerciseModel, windowFrames.count >= 50 else {
            return CoreMLExerciseOutput(predictions: [], embedding: nil, nonExerciseProbability: 0)
        }

        let canonical = windowFrames.map(Self.canonicalizedLeftWrist)
        let winLen = classifierWindowFrames
        let inCh = classifierInputChannels
        let windows = Self.extractClassifierWindows(from: canonical, windowLength: winLen, maxWindows: maxWindows)
        guard !windows.isEmpty else {
            return CoreMLExerciseOutput(predictions: [], embedding: nil, nonExerciseProbability: 0)
        }

        var logitSum: [Double] = []
        var probSum: [String: Double] = [:]
        var embSum: [Float] = []
        var validLogitWindows = 0
        var validProbWindows = 0
        var validEmbWindows = 0

        for slice in windows {
            guard let multiArray = Self.makeClassifierInput(slice: slice, channels: inCh, windowLength: winLen),
                  let provider = try? MLDictionaryFeatureProvider(dictionary: ["imu_window": multiArray]),
                  let output = try? model.prediction(from: provider)
            else { continue }

 // V2 dual-output contract: calibrated `logits` (1, C) + `embedding` (1, 64)
            if let logitsTensor = output.featureValue(for: "logits")?.multiArrayValue, logitsTensor.count > 0 {
                let vals = Self.readFlatDoubles(from: logitsTensor)
                if vals.allSatisfy(\.isFinite) {
                    if logitSum.isEmpty {
                        logitSum = vals
                    } else if logitSum.count == vals.count {
                        for i in 0..<vals.count { logitSum[i] += vals[i] }
                    }
                    validLogitWindows += 1
                }
            } else {
 // Backward-compatible V1 probability dict/tensor contract
                let probsKey = model.modelDescription.predictedProbabilitiesName ?? "class_probabilities"
                if let probsDict = (output.featureValue(for: probsKey)?.dictionaryValue as? [String: NSNumber])
                    ?? (output.featureValue(for: "class_probabilities")?.dictionaryValue as? [String: NSNumber]) {
                    for (k, v) in probsDict where v.doubleValue.isFinite {
                        probSum[k, default: 0] += v.doubleValue
                    }
                    validProbWindows += 1
                } else if let probsTensor = output.featureValue(for: "class_probabilities")?.multiArrayValue,
                          !exerciseClassLabels.isEmpty {
                    let vals = Self.readFlatDoubles(from: probsTensor)
                    let count = min(vals.count, exerciseClassLabels.count)
                    for i in 0..<count where vals[i].isFinite {
                        probSum[exerciseClassLabels[i], default: 0] += vals[i]
                    }
                    validProbWindows += 1
                }
            }

            if let embTensor = output.featureValue(for: "embedding")?.multiArrayValue, embTensor.count > 0 {
                let raw = Self.readFlatFloats(from: embTensor)
                if raw.allSatisfy(\.isFinite) {
                    if embSum.isEmpty {
                        embSum = raw
                    } else if embSum.count == raw.count {
                        for i in 0..<raw.count { embSum[i] += raw[i] }
                    }
                    validEmbWindows += 1
                }
            }
        }

        var nonExProb = 0.0
        var predictions: [ExercisePrediction] = []

        if validLogitWindows > 0 && !exerciseClassLabels.isEmpty {
            let invN = 1.0 / Double(validLogitWindows)
            let meanLogits = logitSum.map { $0 * invN }
            let probs = Self.softmax(meanLogits)
            let count = min(probs.count, exerciseClassLabels.count)
            for i in 0..<count {
                let label = exerciseClassLabels[i]
                if label == Self.nonExerciseClassID {
                    nonExProb = probs[i]
                } else {
                    predictions.append(ExercisePrediction(exerciseID: label, confidence: probs[i], source: .coreML))
                }
            }
            predictions.sort { $0.confidence > $1.confidence }
        } else if validProbWindows > 0 {
            let invN = 1.0 / Double(validProbWindows)
            for (k, v) in probSum {
                let p = v * invN
                if k == Self.nonExerciseClassID {
                    nonExProb = p
                } else {
                    predictions.append(ExercisePrediction(exerciseID: k, confidence: p, source: .coreML))
                }
            }
            predictions.sort { $0.confidence > $1.confidence }
        }

        let finalEmbedding: [Float]?
        if validEmbWindows > 0 && !embSum.isEmpty {
            let invN = 1.0 / Float(validEmbWindows)
            finalEmbedding = PersonalKineticProfile.l2Normalize(embSum.map { $0 * invN })
        } else {
            finalEmbedding = nil
        }

        return CoreMLExerciseOutput(
            predictions: predictions,
            embedding: finalEmbedding,
            nonExerciseProbability: nonExProb
        )
    }

 /// Backward-compatible classification wrapper returning ranked exercise predictions.
    public func predictExercise(windowFrames: [NormalizedIMUFrame]) -> [ExercisePrediction] {
        predictExerciseWithEmbedding(windowFrames: windowFrames).predictions
    }

 /// Runs V2 1D U-Net (`OpenRepCounter.mlmodelc`) over a full variable-length set using
 /// 50%-overlap Hann interior blending + right-aligned tail stitching (never zero-padding mid-set tails),
 /// returning density-integral count, strict peak count, and active probability.
    public func analyzeNeuralReps(
        frames: [NormalizedIMUFrame],
        sampleRateHz: Double = 50.0,
        minRepDurationSeconds: Double = 0.55,
        peakThreshold: Double = 0.40
    ) -> NeuralRepCountResult? {
        guard let model = repModel, frames.count >= 50 else { return nil }

 // Canonicalize right-wrist frames so (userAccel, gyro) preserves proper SO(3) handedness.
        let canonical = frames.map { $0.canonicalizedToLeftWrist() }
        let T = canonical.count

 // Physical silence guard: dead-zero or NaN-sanitized stationary buffers can never contain lifting reps.
        var sumAccSq = 0.0
        var sumGyrSq = 0.0
        for f in canonical {
            let ax = Double(Self.finiteFloat(f.userAccel.x))
            let ay = Double(Self.finiteFloat(f.userAccel.y))
            let az = Double(Self.finiteFloat(f.userAccel.z))
            let gx = Double(Self.finiteFloat(f.rotationRate.x))
            let gy = Double(Self.finiteFloat(f.rotationRate.y))
            let gz = Double(Self.finiteFloat(f.rotationRate.z))
            sumAccSq += ax * ax + ay * ay + az * az
            sumGyrSq += gx * gx + gy * gy + gz * gz
        }
        if sqrt(sumAccSq / Double(T)) < 0.012 && sqrt(sumGyrSq / Double(T)) < 0.04 {
            return NeuralRepCountResult(repCount: 0, densityIntegral: 0, peakCount: 0, meanActiveProbability: 0)
        }
        let winLen = repCounterWindowFrames
        let inCh = repCounterInputChannels
        let minSpacing = max(12, Int(minRepDurationSeconds * sampleRateHz))

        let peakProbs: [Double]
        let repDensity: [Double]
        let activeProbs: [Double]

        if T <= winLen {
            guard let out = runRepCounterWindow(model: model, frames: canonical, start: 0, count: T, channels: inCh, windowLength: winLen) else {
                return nil
            }
            peakProbs = Array(out.peak.prefix(T))
            repDensity = Array(out.density.prefix(T))
            activeProbs = Array(out.active.prefix(T))
        } else {
            let stride = max(64, winLen / 2)
            var starts: [Int] = []
            var pos = 0
            while pos + winLen <= T {
                starts.append(pos)
                pos += stride
            }
            if let last = starts.last, last + winLen < T {
                starts.append(T - winLen) // Right-aligned tail window
            }

            let hann = Self.makeHannInteriorWeights(length: winLen)
            var numPeak = Array(repeating: 0.0, count: T)
            var numDens = Array(repeating: 0.0, count: T)
            var numAct = Array(repeating: 0.0, count: T)
            var denW = Array(repeating: 0.0, count: T)
            let edgeBoost = min(64, winLen / 4)
            var validWindows = 0

            for s in starts {
                guard let out = runRepCounterWindow(model: model, frames: canonical, start: s, count: winLen, channels: inCh, windowLength: winLen) else {
                    continue
                }
                validWindows += 1
                for i in 0..<winLen {
                    var w = hann[i]
                    if s == 0 && i < edgeBoost {
                        w = max(w, 0.5)
                    }
                    if s + winLen == T && i >= (winLen - edgeBoost) {
                        w = max(w, 0.5)
                    }
                    let g = s + i
                    numPeak[g] += out.peak[i] * w
                    numDens[g] += out.density[i] * w
                    numAct[g] += out.active[i] * w
                    denW[g] += w
                }
            }

            guard validWindows > 0 else { return nil }
            peakProbs = (0..<T).map { numPeak[$0] / max(denW[$0], 1e-6) }
            repDensity = (0..<T).map { numDens[$0] / max(denW[$0], 1e-6) }
            activeProbs = (0..<T).map { numAct[$0] / max(denW[$0], 1e-6) }
        }

        let densSum = repDensity.reduce(0.0, +)
        let peakIndices = Self.strictPeakIndices(peakProbs, minSpacing: minSpacing, threshold: peakThreshold)
        let peakCount = peakIndices.count
        let meanActive = activeProbs.isEmpty ? 0.0 : (activeProbs.reduce(0.0, +) / Double(activeProbs.count))

 // V2 models provide channel 3 (unit-area rep density); fallback to peak count for V1 4-ch output
        let hasDensityChannel = densSum > 1e-4 || repCounterInputChannels >= 8
        let finalReps: Int
        if hasDensityChannel {
            finalReps = (densSum < 0.65 && peakCount == 0) ? 0 : Int(densSum.rounded())
        } else {
            finalReps = peakCount
        }

        return NeuralRepCountResult(
            repCount: max(0, finalReps),
            densityIntegral: densSum,
            peakCount: peakCount,
            meanActiveProbability: meanActive,
            peakIndices: peakIndices
        )
    }

 /// Runs CoreML neural rep-peak detection over a single window (up to `repCounterWindowFrames` frames).
    public func predictRepPeakProbabilities(windowFrames: [NormalizedIMUFrame]) -> [Double] {
        guard let model = repModel, !windowFrames.isEmpty else { return [] }
        let valid = min(repCounterWindowFrames, windowFrames.count)
        let canonical = windowFrames.prefix(valid).map { $0.canonicalizedToLeftWrist() }
        guard let out = runRepCounterWindow(
            model: model,
            frames: canonical,
            start: 0,
            count: valid,
            channels: repCounterInputChannels,
            windowLength: repCounterWindowFrames
        ) else { return [] }
        return Array(out.peak.prefix(valid))
    }

 /// Backward-compatible wrapper returning the stitched neural rep count for a set.
    public func countNeuralReps(
        frames: [NormalizedIMUFrame],
        sampleRateHz: Double = 50.0,
        minRepDurationSeconds: Double = 0.55,
        peakThreshold: Double = 0.40
    ) -> Int? {
        analyzeNeuralReps(
            frames: frames,
            sampleRateHz: sampleRateHz,
            minRepDurationSeconds: minRepDurationSeconds,
            peakThreshold: peakThreshold
        )?.repCount
    }

 // MARK: - Internal Tensor Builders & Math Helpers

    private struct RawRepWindowOutput {
        let peak: [Double]
        let density: [Double]
        let active: [Double]
    }

    private func runRepCounterWindow(
        model: MLModel,
        frames: [NormalizedIMUFrame],
        start: Int,
        count: Int,
        channels: Int,
        windowLength: Int
    ) -> RawRepWindowOutput? {
        guard let multiArray = try? MLMultiArray(shape: [1, NSNumber(value: channels), NSNumber(value: windowLength)], dataType: .float32) else {
            return nil
        }

        let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
        let s1 = multiArray.strides[1].intValue
        let s2 = multiArray.strides[2].intValue
        let valid = min(windowLength, min(count, frames.count - start))

        for t in 0..<windowLength {
            if t < valid {
                let f = frames[start + t]
                let ax = Self.finiteFloat(f.userAccel.x)
                let ay = Self.finiteFloat(f.userAccel.y)
                let az = Self.finiteFloat(f.userAccel.z)
                let gx = Self.finiteFloat(f.rotationRate.x)
                let gy = Self.finiteFloat(f.rotationRate.y)
                let gz = Self.finiteFloat(f.rotationRate.z)
                ptr[0 * s1 + t * s2] = ax
                ptr[1 * s1 + t * s2] = ay
                ptr[2 * s1 + t * s2] = az
                ptr[3 * s1 + t * s2] = gx
                ptr[4 * s1 + t * s2] = gy
                ptr[5 * s1 + t * s2] = gz
                if channels >= 8 {
                    ptr[6 * s1 + t * s2] = sqrtf(ax * ax + ay * ay + az * az + 1e-8)
                    ptr[7 * s1 + t * s2] = sqrtf(gx * gx + gy * gy + gz * gz + 1e-8)
                }
            } else {
                for ch in 0..<channels {
                    ptr[ch * s1 + t * s2] = 0
                }
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["imu_window": multiArray]),
              let output = try? model.prediction(from: provider),
              let repSignal = output.featureValue(for: "rep_signal")?.multiArrayValue,
              repSignal.shape.count >= 3
        else { return nil }

        let outCh = repSignal.shape[1].intValue
        let outLen = min(windowLength, repSignal.shape[2].intValue)
        let peak = Self.readChannelSeries(from: repSignal, channel: min(2, outCh - 1), length: outLen)
        let density: [Double]
        let active: [Double]
        if outCh >= 5 {
            density = Self.readChannelSeries(from: repSignal, channel: 3, length: outLen)
            active = Self.readChannelSeries(from: repSignal, channel: 4, length: outLen)
        } else {
            density = Array(repeating: 0.0, count: outLen)
            active = Self.readChannelSeries(from: repSignal, channel: min(3, outCh - 1), length: outLen)
        }
        guard peak.allSatisfy(\.isFinite) && density.allSatisfy(\.isFinite) && active.allSatisfy(\.isFinite) else {
            return nil
        }
        return RawRepWindowOutput(peak: peak, density: density, active: active)
    }

    private static func extractClassifierWindows(
        from frames: [NormalizedIMUFrame],
        windowLength: Int,
        maxWindows: Int
    ) -> [[NormalizedIMUFrame]] {
        let T = frames.count
        guard T > 0 else { return [] }
        if T < windowLength {
            let padL = (windowLength - T) / 2
            let padR = windowLength - T - padL
            let first = frames[0]
            let last = frames[T - 1]
            var padded: [NormalizedIMUFrame] = []
            padded.reserveCapacity(windowLength)
            for _ in 0..<padL { padded.append(first) }
            padded.append(contentsOf: frames)
            for _ in 0..<padR { padded.append(last) }
            return [padded]
        }
        let margin = min(20, max(0, (T - windowLength) / 8))
        let maxStart = T - windowLength - margin
        let starts: [Int]
        if maxStart <= margin || maxWindows <= 1 {
            starts = [(T - windowLength) / 2]
        } else {
            var unique: [Int] = []
            for k in 0..<maxWindows {
                let frac = Double(k) / Double(maxWindows - 1)
                let s = Int((Double(margin) + frac * Double(maxStart - margin)).rounded())
                if unique.last != s { unique.append(s) }
            }
            starts = unique
        }
        return starts.map { Array(frames[$0..<($0 + windowLength)]) }
    }

    private static func makeClassifierInput(
        slice: [NormalizedIMUFrame],
        channels: Int,
        windowLength: Int
    ) -> MLMultiArray? {
        guard slice.count == windowLength,
              let multiArray = try? MLMultiArray(shape: [1, NSNumber(value: channels), NSNumber(value: windowLength)], dataType: .float32)
        else { return nil }

        let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
        let s1 = multiArray.strides[1].intValue
        let s2 = multiArray.strides[2].intValue

        for t in 0..<windowLength {
            let f = slice[t]
            let ax = Self.finiteFloat(f.userAccel.x)
            let ay = Self.finiteFloat(f.userAccel.y)
            let az = Self.finiteFloat(f.userAccel.z)
            let gx = Self.finiteFloat(f.rotationRate.x)
            let gy = Self.finiteFloat(f.rotationRate.y)
            let gz = Self.finiteFloat(f.rotationRate.z)
            ptr[0 * s1 + t * s2] = ax
            ptr[1 * s1 + t * s2] = ay
            ptr[2 * s1 + t * s2] = az
            ptr[3 * s1 + t * s2] = gx
            ptr[4 * s1 + t * s2] = gy
            ptr[5 * s1 + t * s2] = gz
            if channels >= 12 {
                let grx = Self.finiteFloat(f.gravity.x)
                let gry = Self.finiteFloat(f.gravity.y)
                let grz = Self.finiteFloat(f.gravity.z)
                ptr[6 * s1 + t * s2] = grx
                ptr[7 * s1 + t * s2] = gry
                ptr[8 * s1 + t * s2] = grz
                ptr[9 * s1 + t * s2] = sqrtf(ax * ax + ay * ay + az * az + 1e-8)
                ptr[10 * s1 + t * s2] = sqrtf(gx * gx + gy * gy + gz * gz + 1e-8)
                ptr[11 * s1 + t * s2] = -(ax * grx + ay * gry + az * grz)
            }
        }
        return multiArray
    }

    @inline(__always)
    private static func finiteFloat(_ value: Double) -> Float {
        guard value.isFinite else { return 0 }
        let f = Float(value)
        return f.isFinite ? f : 0
    }

    public static func makeHannInteriorWeights(length: Int) -> [Double] {
        guard length > 1 else { return [1.0] }
        let denom = Double(length - 1)
        return (0..<length).map { i in
            let w = 0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / denom))
            return max(0.05, min(1.0, w))
        }
    }

 /// Strict local-maximum peak picker returning frame indices, preventing FP16 flat-plateau double counts.
    public static func strictPeakIndices(_ peakProbs: [Double], minSpacing: Int = 24, threshold: Double = 0.40) -> [Int] {
        guard peakProbs.count >= 5 else { return [] }
        var peaks: [Int] = []
        for i in 2..<(peakProbs.count - 2) {
            let v = peakProbs[i]
            guard v >= threshold else { continue }
            if v >= peakProbs[i - 1] && v > peakProbs[i + 1]
                && v >= peakProbs[i - 2] && v >= peakProbs[i + 2] {
                if let last = peaks.last, (i - last) < minSpacing {
                    if v > peakProbs[last] {
                        peaks[peaks.count - 1] = i
                    }
                } else {
                    peaks.append(i)
                }
            }
        }
        return peaks
    }

 /// Strict local-maximum peak count preventing FP16 flat-plateau double counts.
    public static func strictPeakCount(_ peakProbs: [Double], minSpacing: Int = 24, threshold: Double = 0.40) -> Int {
        strictPeakIndices(peakProbs, minSpacing: minSpacing, threshold: threshold).count
    }

    private static func softmax(_ logits: [Double]) -> [Double] {
        guard let maxVal = logits.max() else { return [] }
        let exps = logits.map { exp($0 - maxVal) }
        let sum = exps.reduce(0.0, +)
        guard sum > 1e-12 else { return Array(repeating: 0.0, count: logits.count) }
        return exps.map { $0 / sum }
    }

    private static func readFlatDoubles(from arr: MLMultiArray) -> [Double] {
        let count = arr.count
        if arr.dataType == .float32 {
            let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
            let stride = arr.strides.last?.intValue ?? 1
            if stride == 1 {
                return (0..<count).map { Double(ptr[$0]) }
            }
        }
        return (0..<count).map { arr[$0].doubleValue }
    }

    private static func readFlatFloats(from arr: MLMultiArray) -> [Float] {
        let count = arr.count
        if arr.dataType == .float32 {
            let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
            let stride = arr.strides.last?.intValue ?? 1
            if stride == 1 {
                return (0..<count).map { ptr[$0] }
            }
        }
        return (0..<count).map { arr[$0].floatValue }
    }

    private static func readChannelSeries(from arr: MLMultiArray, channel: Int, length: Int) -> [Double] {
        if arr.dataType == .float32 && arr.strides.count >= 3 {
            let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
            let s1 = arr.strides[1].intValue
            let s2 = arr.strides[2].intValue
            let base = channel * s1
            return (0..<length).map { Double(ptr[base + $0 * s2]) }
        }
        return (0..<length).map { arr[[0, NSNumber(value: channel), NSNumber(value: $0)]].doubleValue }
    }
}
#endif
