import Foundation
import simd
import WearableBridge

/// Real-time state of the OpenKinetic motion engine.
public enum KineticEnginePhase: Sendable, Equatable {
    case idle
    case activeSet(liveRepCount: Int, elapsedSeconds: TimeInterval, liveCadenceHz: Double)
    case resting(restSeconds: TimeInterval)
}

/// Indicates whether the finalized set rep count came purely from DSP or hybrid CoreML + DSP fusion.
public enum RepCountSource: String, Codable, Sendable {
    case dspOnly
    case hybridCoreMLDSP

    public var displayBadge: String {
        switch self {
        case .dspOnly: return "DSP"
        case .hybridCoreMLDSP: return "CoreML + DSP"
        }
    }
}

/// Event emitted immediately whenever a single repetition completes (drives watch haptics + live counter).
public struct RepDetectedEvent: Sendable, Equatable {
    public let repNumber: Int
    public let timestamp: TimeInterval
    public let repDurationSeconds: TimeInterval
    public let peakAmplitude: Double

    public init(repNumber: Int, timestamp: TimeInterval, repDurationSeconds: TimeInterval, peakAmplitude: Double) {
        self.repNumber = repNumber
        self.timestamp = timestamp
        self.repDurationSeconds = repDurationSeconds
        self.peakAmplitude = peakAmplitude
    }
}

/// Complete automatically detected set emitted when the user finishes lifting and enters rest.
public struct CompletedSetDetection: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let repCount: Int
    public let dspRepCount: Int
    public let neuralRepCount: Int?
    public let repCountSource: RepCountSource
    public let averageRepDuration: TimeInterval
    public let averageHeartRateBPM: Double?
    public let detectedModality: EquipmentModality
    public let modalityConfidence: Double
    public let topPredictions: [ExercisePrediction]
    public let signature: MotionSignature
    public let neuralEmbedding: [Float]?
    public let waveformPreview: [Double]
    public let velocityMetrics: SetVelocityMetrics?
 /// Optional 50 Hz CSV trace of this set when labeled IMU dataset capture is enabled.
    public let rawIMUCSV: String?

    public var primaryExerciseID: String? {
        topPredictions.first?.exerciseID
    }

    public var primaryConfidence: Double {
        topPredictions.first?.confidence ?? 0
    }

    public init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        endTime: TimeInterval,
        repCount: Int,
        dspRepCount: Int? = nil,
        neuralRepCount: Int? = nil,
        repCountSource: RepCountSource = .dspOnly,
        averageRepDuration: TimeInterval,
        averageHeartRateBPM: Double?,
        detectedModality: EquipmentModality = .freeWeight,
        modalityConfidence: Double = 0.75,
        topPredictions: [ExercisePrediction],
        signature: MotionSignature,
        neuralEmbedding: [Float]? = nil,
        waveformPreview: [Double] = [],
        velocityMetrics: SetVelocityMetrics? = nil,
        rawIMUCSV: String? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.repCount = repCount
        self.dspRepCount = dspRepCount ?? repCount
        self.neuralRepCount = neuralRepCount
        self.repCountSource = repCountSource
        self.averageRepDuration = averageRepDuration
        self.averageHeartRateBPM = averageHeartRateBPM
        self.detectedModality = detectedModality
        self.modalityConfidence = modalityConfidence
        self.topPredictions = topPredictions
        self.signature = signature
        self.neuralEmbedding = neuralEmbedding
        self.waveformPreview = waveformPreview
        self.velocityMetrics = velocityMetrics
        self.rawIMUCSV = rawIMUCSV
    }
}

/// Outputs emitted from a single `process(frame:)` call.
public struct KineticFrameOutput: Sendable, Equatable {
    public let phase: KineticEnginePhase
    public let repEvent: RepDetectedEvent?
    public let completedSet: CompletedSetDetection?
    public let signalEnergy: Double
 /// Instantaneous 1D projected waveform sample along dominant axis (for live sparklines).
    public let currentProjectedSample: Double

    public init(
        phase: KineticEnginePhase,
        repEvent: RepDetectedEvent? = nil,
        completedSet: CompletedSetDetection? = nil,
        signalEnergy: Double = 0,
        currentProjectedSample: Double = 0
    ) {
        self.phase = phase
        self.repEvent = repEvent
        self.completedSet = completedSet
        self.signalEnergy = signalEnergy
        self.currentProjectedSample = currentProjectedSample
    }
}

/// Tuning parameters for the Stage A DSP rep counter & set segmenter.
public struct KineticEngineConfig: Codable, Sendable, Equatable {
    public var sampleRateHz: Double
    public var activeEnergyThreshold: Double
    public var restEnergyThreshold: Double
    public var setStartDebounceSeconds: Double
    public var setEndRestSeconds: Double
    public var minRepDurationSeconds: Double
    public var maxRepDurationSeconds: Double
    public var minCycleProminence: Double
    public var minRepsForSet: Int

    public static let `default` = KineticEngineConfig(
        sampleRateHz: 50.0,
        activeEnergyThreshold: 0.16,
        restEnergyThreshold: 0.08,
        setStartDebounceSeconds: 0.55,
        setEndRestSeconds: 1.8,
        minRepDurationSeconds: 0.55,
        maxRepDurationSeconds: 5.5,
        minCycleProminence: 0.22,
        minRepsForSet: 2
    )

    public init(
        sampleRateHz: Double = 50.0,
        activeEnergyThreshold: Double = 0.16,
        restEnergyThreshold: Double = 0.08,
        setStartDebounceSeconds: Double = 0.55,
        setEndRestSeconds: Double = 1.8,
        minRepDurationSeconds: Double = 0.55,
        maxRepDurationSeconds: Double = 5.5,
        minCycleProminence: Double = 0.22,
        minRepsForSet: Int = 2
    ) {
        self.sampleRateHz = sampleRateHz
        self.activeEnergyThreshold = activeEnergyThreshold
        self.restEnergyThreshold = restEnergyThreshold
        self.setStartDebounceSeconds = setStartDebounceSeconds
        self.setEndRestSeconds = setEndRestSeconds
        self.minRepDurationSeconds = minRepDurationSeconds
        self.maxRepDurationSeconds = maxRepDurationSeconds
        self.minCycleProminence = minCycleProminence
        self.minRepsForSet = minRepsForSet
    }
}

/// Real-time 100% on-device Hybrid DSP + CoreML motion engine.
/// Processes normalized 50 Hz IMU frames from ANY wearable (Apple Watch, BLE IMU, phone, or replay),
/// providing instant per-rep ticks via DSP plus machine/cable/free-weight modality detection,
/// auxiliary AirPods/pocket-iPhone fusion, online TTA amplitude adaptation, and CoreML V5/V4 fusion.
public final class KineticEngine {
    public let config: KineticEngineConfig
    public let profile: PersonalKineticProfile
 /// Thread-safe receiver suitable for direct capture by `HeadphoneMotionAdapter.start(onFrame:)`.
    public let headMotionReceiver = AuxiliaryMotionReceiver(mode: .head)
 /// Thread-safe receiver suitable for direct capture by `PocketMotionAdapter.start(onFrame:)` for leg machines.
    public let pocketMotionReceiver = AuxiliaryMotionReceiver(mode: .pocket)
    public var useNeuralModels: Bool
    public var lockedExerciseID: String?
    public var templateCandidateExerciseIDs: [String]?
 /// Optional gym/history/session Bayesian log-prior applied to candidate exercise predictions.
    public var contextPrior: ExerciseContextPrior?
 /// Optional zero-shot hierarchical catalog augmenter invoked when top prediction confidence is low.
    public var zeroShotAugmenter: (@Sendable ([ExercisePrediction], MotionSignature, EquipmentModality) -> [ExercisePrediction])?
 /// When enabled, attaches a 50 Hz CSV trace to `CompletedSetDetection.rawIMUCSV` for personal model fine-tuning.
    public var captureRawIMUCSV: Bool = false
 /// Online Test-Time Adapted active threshold (clamped safely within `[min(0.10, base), base]`).
    public private(set) var adaptedActiveEnergyThreshold: Double

    private var accelFilter: Vector3BandPassFilter
    private var gyroFilter: Vector3BandPassFilter
    private var energySmoother: OnePoleLowPass
    private var dominantAxis: SIMD3<Double> = SIMD3(0, 1, 0)
    private var recentFilteredAccel: [SIMD3<Double>] = []
    private var frameCounter: Int = 0
    private var observedSetEnergyEMA: Double?
    private var adaptedRestEnergyThreshold: Double

 // State machine
    private var inActiveSet = false
    private var activityStartCandidate: TimeInterval?
    private var setStartTime: TimeInterval = 0
    private var lastActiveTimestamp: TimeInterval = 0
    private var lastSetCompletedTime: TimeInterval?

 // Active set buffers
    private var activeSetFrames: [NormalizedIMUFrame] = []
    private var activeProjectedSamples: [Double] = []
    private var activeSetEnergySum: Double = 0
    private var activeSetEnergyCount: Int = 0

 // Hysteresis peak-valley cycle detector
    private enum CycleState {
        case seekingPeak
        case seekingTrough
    }
    private var cycleState: CycleState = .seekingPeak
    private var runningPeak: Double = 0
    private var runningTrough: Double = 0
    private var lastRepTimestamp: TimeInterval?
    private var currentRepCount: Int = 0
    private var repDurations: [TimeInterval] = []
    private var runningSignalRMS: Double = 0.35

    #if canImport(CoreML)
    private let modelBundle: Bundle
    private var _coreMLBridge: CoreMLKineticModelBridge?
    private var didAttemptBridgeLoad: Bool = false

    private func resolveCoreMLBridge() -> CoreMLKineticModelBridge? {
        if !didAttemptBridgeLoad {
            didAttemptBridgeLoad = true
            _coreMLBridge = CoreMLKineticModelBridge(bundle: modelBundle)
        }
        return _coreMLBridge
    }

    public var isCoreMLClassifierActive: Bool {
        guard useNeuralModels else { return false }
        return resolveCoreMLBridge()?.isExerciseModelLoaded ?? false
    }
    public var isCoreMLRepCounterActive: Bool {
        guard useNeuralModels else { return false }
        return resolveCoreMLBridge()?.isRepModelLoaded ?? false
    }
    #else
    public var isCoreMLClassifierActive: Bool { false }
    public var isCoreMLRepCounterActive: Bool { false }
    #endif

    public init(
        config: KineticEngineConfig = .default,
        profile: PersonalKineticProfile = PersonalKineticProfile(),
        enableCoreML: Bool = true,
        modelBundle: Bundle = .main
    ) {
        self.config = config
        self.profile = profile
        self.useNeuralModels = enableCoreML
        self.adaptedActiveEnergyThreshold = config.activeEnergyThreshold
        self.adaptedRestEnergyThreshold = config.restEnergyThreshold
        self.accelFilter = Vector3BandPassFilter(lowCutHz: 0.18, highCutHz: 3.0, sampleRateHz: config.sampleRateHz)
        self.gyroFilter = Vector3BandPassFilter(lowCutHz: 0.18, highCutHz: 3.0, sampleRateHz: config.sampleRateHz)
        self.energySmoother = OnePoleLowPass(cutoffHz: 1.1, sampleRateHz: config.sampleRateHz)
        #if canImport(CoreML)
        self.modelBundle = modelBundle
        if enableCoreML {
            self.didAttemptBridgeLoad = true
            self._coreMLBridge = CoreMLKineticModelBridge(bundle: modelBundle)
        }
        #endif
    }

    public func reset() {
        accelFilter.reset()
        gyroFilter.reset()
        energySmoother.reset()
        recentFilteredAccel.removeAll()
        frameCounter = 0
        dominantAxis = SIMD3(0, 1, 0)
        inActiveSet = false
        activityStartCandidate = nil
        activeSetFrames.removeAll()
        activeProjectedSamples.removeAll()
        activeSetEnergySum = 0
        activeSetEnergyCount = 0
        cycleState = .seekingPeak
        runningPeak = 0
        runningTrough = 0
        lastRepTimestamp = nil
        currentRepCount = 0
        repDurations.removeAll()
        runningSignalRMS = 0.35
        lastSetCompletedTime = nil
        observedSetEnergyEMA = nil
        adaptedActiveEnergyThreshold = config.activeEnergyThreshold
        adaptedRestEnergyThreshold = config.restEnergyThreshold
        headMotionReceiver.reset()
        pocketMotionReceiver.reset()
    }

 /// Updates online Test-Time Adaptation (TTA) amplitude thresholds from an observed working-set mean energy.
 /// Clamped strictly so slow heavy commercial-gym lifts lower sensitivity gracefully without false-triggering at rest.
    public func seedObservedWorkingEnergy(_ meanWorkingEnergy: Double) {
        guard meanWorkingEnergy.isFinite, meanWorkingEnergy > 0.05 else { return }
        if let ema = observedSetEnergyEMA {
            observedSetEnergyEMA = 0.70 * ema + 0.30 * meanWorkingEnergy
        } else {
            observedSetEnergyEMA = meanWorkingEnergy
        }
        guard let ema = observedSetEnergyEMA else { return }
        let floorActive = min(0.10, config.activeEnergyThreshold)
        let candidateActive = max(floorActive, min(config.activeEnergyThreshold, 0.45 * ema))
        adaptedActiveEnergyThreshold = candidateActive
        adaptedRestEnergyThreshold = min(config.restEnergyThreshold, max(0.05, candidateActive * 0.55))
    }

    public func process(frame: NormalizedIMUFrame) -> KineticFrameOutput {
 // Drop corrupt non-finite sensor/BLE packets before they can poison stateful IIR filters.
        guard frame.hasFiniteIMU else {
            let phase: KineticEnginePhase
            if inActiveSet {
                let avgDur = repDurations.isEmpty ? 2.0 : (repDurations.reduce(0, +) / Double(repDurations.count))
                phase = .activeSet(
                    liveRepCount: currentRepCount,
                    elapsedSeconds: max(0, lastActiveTimestamp - setStartTime),
                    liveCadenceHz: avgDur > 0.1 ? (1.0 / avgDur) : 0.5
                )
            } else if lastSetCompletedTime != nil {
                phase = .resting(restSeconds: 0)
            } else {
                phase = .idle
            }
            return KineticFrameOutput(phase: phase, signalEnergy: 0, currentProjectedSample: 0)
        }

        let filteredAccel = accelFilter.filter(frame.userAccel)
        let filteredGyro = gyroFilter.filter(frame.rotationRate)

        let wristEnergy = simd_length(filteredAccel) + 0.18 * simd_length(filteredGyro)
        let auxHead = headMotionReceiver.freshSignal(for: frame.timestamp)
        let auxPocket = pocketMotionReceiver.freshSignal(for: frame.timestamp)
        let auxBest: (energy: Double, verticalAccel: Double)? = {
            switch (auxHead, auxPocket) {
            case let (h?, p?): return p.energy >= h.energy ? p : h
            case let (h?, nil): return h
            case let (nil, p?): return p
            case (nil, nil): return nil
            }
        }()
 // Fuse auxiliary AirPods head or pocket-iPhone thigh motion when wrists stay relatively quiet
 // (e.g. leg press, seated leg extension/curl, barbell back squat) without distorting active wrist lifts.
        let activeThresh = adaptedActiveEnergyThreshold
        let restThresh = adaptedRestEnergyThreshold
        let rawEnergy: Double
        if let aux = auxBest, wristEnergy < activeThresh * 1.15 {
            rawEnergy = max(wristEnergy, 0.88 * aux.energy)
        } else {
            rawEnergy = wristEnergy
        }
        let smoothedEnergy = energySmoother.filter(rawEnergy)

        recentFilteredAccel.append(filteredAccel)
        if recentFilteredAccel.count > 100 {
            recentFilteredAccel.removeFirst()
        }
        frameCounter += 1

        if recentFilteredAccel.count >= 25 && frameCounter % 15 == 0 && smoothedEnergy > restThresh {
            dominantAxis = PrincipalAxisExtractor.dominantAxis(
                from: recentFilteredAccel,
                referenceAxis: dominantAxis
            )
        }

        let wristProjected = simd_dot(filteredAccel, dominantAxis)
        let projected: Double
        if let aux = auxBest, abs(wristProjected) < 0.09 && aux.energy >= restThresh {
            projected = wristProjected + 0.78 * aux.verticalAccel
        } else {
            projected = wristProjected
        }
        runningSignalRMS = 0.98 * runningSignalRMS + 0.02 * abs(projected)

        var emittedRep: RepDetectedEvent?
        var completedSet: CompletedSetDetection?

        if !inActiveSet {
            if smoothedEnergy >= activeThresh {
                if activityStartCandidate == nil {
                    activityStartCandidate = frame.timestamp
                    activeSetFrames.removeAll()
                    activeProjectedSamples.removeAll()
                    activeSetEnergySum = 0
                    activeSetEnergyCount = 0
                    activeSetFrames.reserveCapacity(1500)
                }
                activeSetFrames.append(frame)
                activeProjectedSamples.append(projected)
                activeSetEnergySum += smoothedEnergy
                activeSetEnergyCount += 1

                if let start = activityStartCandidate,
                   (frame.timestamp - start) >= config.setStartDebounceSeconds {
                    let debounceCount = max(15, Int(config.setStartDebounceSeconds * config.sampleRateHz))
                    let debounceWindow = Array(recentFilteredAccel.suffix(debounceCount))
                    dominantAxis = PrincipalAxisExtractor.dominantAxis(from: debounceWindow, referenceAxis: nil)
                    let projectedNow = simd_dot(filteredAccel, dominantAxis)

                    inActiveSet = true
                    setStartTime = start
                    lastActiveTimestamp = frame.timestamp
                    currentRepCount = 0
                    repDurations.removeAll()
                    cycleState = .seekingPeak
                    runningPeak = projectedNow
                    runningTrough = projectedNow
                    lastRepTimestamp = start

                    var tempMax = projectedNow
                    var tempMin = projectedNow
                    for past in debounceWindow {
                        let p = simd_dot(past, dominantAxis)
                        tempMax = max(tempMax, p)
                        tempMin = min(tempMin, p)
                    }
                    runningPeak = tempMax
                    runningTrough = tempMin
                }
            } else {
                activityStartCandidate = nil
                activeSetFrames.removeAll()
                activeProjectedSamples.removeAll()
                activeSetEnergySum = 0
                activeSetEnergyCount = 0
            }
        } else {
            activeSetFrames.append(frame)
            activeProjectedSamples.append(projected)
            activeSetEnergySum += smoothedEnergy
            activeSetEnergyCount += 1

            if smoothedEnergy >= restThresh {
                lastActiveTimestamp = frame.timestamp
            }

            let adaptiveProminence = max(config.minCycleProminence, runningSignalRMS * 0.95)
            emittedRep = updateRepCycle(value: projected, timestamp: frame.timestamp, prominence: adaptiveProminence)

            if (frame.timestamp - lastActiveTimestamp) >= config.setEndRestSeconds {
                completedSet = finalizeCurrentSet(endTime: lastActiveTimestamp)
            }
        }

        let phase: KineticEnginePhase
        if inActiveSet {
            let avgDur = repDurations.isEmpty ? 2.0 : (repDurations.reduce(0, +) / Double(repDurations.count))
            let cadence = avgDur > 0.1 ? (1.0 / avgDur) : 0.5
            phase = .activeSet(
                liveRepCount: currentRepCount,
                elapsedSeconds: max(0, frame.timestamp - setStartTime),
                liveCadenceHz: cadence
            )
        } else if let lastDone = lastSetCompletedTime {
            phase = .resting(restSeconds: max(0, frame.timestamp - lastDone))
        } else {
            phase = .idle
        }

        return KineticFrameOutput(
            phase: phase,
            repEvent: emittedRep,
            completedSet: completedSet,
            signalEnergy: smoothedEnergy,
            currentProjectedSample: projected
        )
    }

    public func flushActiveSet(at timestamp: TimeInterval) -> CompletedSetDetection? {
        guard inActiveSet else { return nil }
        return finalizeCurrentSet(endTime: timestamp)
    }

    private func updateRepCycle(value: Double, timestamp: TimeInterval, prominence: Double) -> RepDetectedEvent? {
        switch cycleState {
        case .seekingPeak:
            if value > runningPeak {
                runningPeak = value
            }
            if (runningPeak - value) >= prominence {
                cycleState = .seekingTrough
                runningTrough = value
            }
            return nil

        case .seekingTrough:
            if value < runningTrough {
                runningTrough = value
            }
            if (value - runningTrough) >= prominence {
                let span = runningPeak - runningTrough
                cycleState = .seekingPeak
                runningPeak = value

                let prevTime = lastRepTimestamp ?? setStartTime
                let dt = timestamp - prevTime
                if dt >= config.minRepDurationSeconds && dt <= config.maxRepDurationSeconds {
                    currentRepCount += 1
                    lastRepTimestamp = timestamp
                    repDurations.append(dt)
                    return RepDetectedEvent(
                        repNumber: currentRepCount,
                        timestamp: timestamp,
                        repDurationSeconds: dt,
                        peakAmplitude: span
                    )
                }
            }
            return nil
        }
    }

    private func finalizeCurrentSet(endTime: TimeInterval) -> CompletedSetDetection? {
        let waveform = downsampleWaveform(activeProjectedSamples, targetPoints: 40)
        let setMeanWorkingEnergy = activeSetEnergyCount > 0
            ? (activeSetEnergySum / Double(activeSetEnergyCount))
            : 0.0

        defer {
            inActiveSet = false
            activityStartCandidate = nil
            activeSetFrames.removeAll()
            activeProjectedSamples.removeAll()
            activeSetEnergySum = 0
            activeSetEnergyCount = 0
            cycleState = .seekingPeak
            currentRepCount = 0
            repDurations.removeAll()
        }

        guard currentRepCount >= config.minRepsForSet else {
            return nil
        }

        let trimmedFrames = activeSetFrames.filter { $0.timestamp <= endTime }
        let framesForFeatures = trimmedFrames.isEmpty ? activeSetFrames : trimmedFrames
        let canonicalFrames = framesForFeatures.map { $0.canonicalizedToLeftWrist() }

        let avgRepDuration: Double
        if !repDurations.isEmpty {
            avgRepDuration = repDurations.reduce(0, +) / Double(repDurations.count)
        } else {
            avgRepDuration = max(0.8, (endTime - setStartTime) / Double(max(1, currentRepCount)))
        }
        let cadenceHz = 1.0 / max(0.4, avgRepDuration)

        let signature = ExerciseFeatureExtractor.extract(from: canonicalFrames, estimatedCadenceHz: cadenceHz)
        let modalityResult = EquipmentModalityClassifier.classify(signature: signature)

        let hrSamples = framesForFeatures.compactMap(\.heartRateBPM).filter(\.isFinite)
        let avgHR = hrSamples.isEmpty ? nil : (hrSamples.reduce(0, +) / Double(hrSamples.count))

        let dspReps = currentRepCount
        var finalReps = dspReps
        var neuralReps: Int?
        var repSource: RepCountSource = .dspOnly

        var extractedEmbedding: [Float]?
        var mlPreds: [ExercisePrediction] = []
        var nonExerciseProb: Double = 0.0
        var neuralPeakIndices: [Int] = []
        #if canImport(CoreML)
        var neuralRepResult: NeuralRepCountResult?
        if useNeuralModels, let ml = resolveCoreMLBridge() {
            if ml.isExerciseModelLoaded {
                let mlOut = ml.predictExerciseWithEmbedding(windowFrames: canonicalFrames)
                mlPreds = mlOut.predictions
                extractedEmbedding = mlOut.embedding
                nonExerciseProb = mlOut.nonExerciseProbability
            }
            if ml.isRepModelLoaded {
                neuralRepResult = ml.analyzeNeuralReps(
                    frames: canonicalFrames,
                    sampleRateHz: config.sampleRateHz,
                    minRepDurationSeconds: config.minRepDurationSeconds
                )
                neuralPeakIndices = neuralRepResult?.peakIndices ?? []
            }
        }
        #endif

        let profileRanked: [ExercisePrediction] = lockedExerciseID == nil
            ? profile.classify(
                signature: signature,
                neuralEmbedding: extractedEmbedding,
                candidateExerciseIDs: templateCandidateExerciseIDs,
                topK: 4,
                applyNegativePenalties: false
            )
            : []

        #if canImport(CoreML)
 // Ghost-set filtering: suppress non-exercise motion (walking, cardio, strap adjustment, rest fidgets)
 // unless the user locked an exercise or matched a personally calibrated exercise prototype.
        let hasStrongPersonalMatch = profileRanked.contains {
            $0.source == .personalProfile && $0.confidence >= 0.82
        }
        if useNeuralModels && lockedExerciseID == nil && !hasStrongPersonalMatch {
            if let nr = neuralRepResult {
                let veryStrongNonExercise = nonExerciseProb >= 0.88
                let strongNonExercise = nonExerciseProb >= 0.72 && (nr.repCount == 0 || nr.densityIntegral < 1.2)
                let zeroRepNonExercise = nr.repCount == 0 && nr.densityIntegral < 0.55 && nonExerciseProb >= 0.50
                if veryStrongNonExercise || strongNonExercise || zeroRepNonExercise {
                    return nil
                }
            } else if nonExerciseProb >= 0.85 {
                return nil
            }
        }

        if let nr = neuralRepResult {
            neuralReps = nr.repCount
            repSource = .hybridCoreMLDSP
            finalReps = Self.fuseRepCounts(
                dspReps: dspReps,
                neuralResult: nr,
                minRepsForSet: config.minRepsForSet
            )
        }
        #endif

        lastSetCompletedTime = endTime

        let predictions: [ExercisePrediction]
        if let locked = lockedExerciseID {
            predictions = [ExercisePrediction(exerciseID: locked, confidence: 1.0, source: .userLocked)]
        } else {
            var ranked = profileRanked
            if !mlPreds.isEmpty {
                let filteredML: [ExercisePrediction]
                if let allowed = templateCandidateExerciseIDs {
                    let allowedSet = Set(allowed)
                    let narrowed = mlPreds.filter { allowedSet.contains($0.exerciseID) }
                    if !narrowed.isEmpty {
 // Renormalize template-narrowed CoreML probabilities across allowed template lifts
                        let sumP = narrowed.reduce(0.0) { $0 + $1.confidence }
                        if sumP > 1e-6 {
                            filteredML = narrowed.map {
                                ExercisePrediction(exerciseID: $0.exerciseID, confidence: $0.confidence / sumP, source: .coreML)
                            }
                        } else {
                            filteredML = narrowed
                        }
                    } else {
                        filteredML = []
                    }
                } else {
                    filteredML = mlPreds
                }
                if !filteredML.isEmpty {
                    ranked = mergePredictions(profilePreds: ranked, mlPreds: filteredML)
                }
            }
 // Apply contrastive negative feedback from prior user swaps
            if let emb = extractedEmbedding {
                ranked = ranked.map { pred in
                    let pen = profile.negativeContrastPenalty(for: pred.exerciseID, neuralEmbedding: emb)
                    guard pen > 0 else { return pred }
                    return ExercisePrediction(
                        exerciseID: pred.exerciseID,
                        confidence: max(0.01, pred.confidence - pen),
                        source: pred.source
                    )
                }.sorted { $0.confidence > $1.confidence }
            }
 // Apply gym/history/session Bayesian log-prior
            if let prior = contextPrior {
                ranked = prior.apply(to: ranked)
            }
 // Augment low-confidence sets with zero-shot hierarchical biomechanical catalog candidates
            if let augmenter = zeroShotAugmenter {
                ranked = augmenter(ranked, signature, modalityResult.modality)
            }
            predictions = ranked
        }

 // Update Online TTA amplitude threshold from this confirmed working set
        seedObservedWorkingEnergy(setMeanWorkingEnergy)

 // Mirror dominantAxis.x for right-wrist wearers to match left-wrist-canonicalized `canonicalFrames`
        let canonicalAxis: SIMD3<Double> = (framesForFeatures.first?.placement == .rightWrist)
            ? SIMD3(-dominantAxis.x, dominantAxis.y, dominantAxis.z)
            : dominantAxis
        let vbt = VelocityBasedTrainingEngine.analyze(
            frames: canonicalFrames,
            repCount: finalReps,
            sampleRateHz: config.sampleRateHz,
            dominantAxis: canonicalAxis,
            repTurnaroundIndices: neuralPeakIndices
        )
        let rawCSV = captureRawIMUCSV
            ? LabeledIMURecorder.exportCSV(
                exerciseID: predictions.first?.exerciseID ?? "unlabeled",
                repCount: finalReps,
                frames: canonicalFrames
            )
            : nil

        return CompletedSetDetection(
            startTime: setStartTime,
            endTime: endTime,
            repCount: finalReps,
            dspRepCount: dspReps,
            neuralRepCount: neuralReps,
            repCountSource: repSource,
            averageRepDuration: avgRepDuration,
            averageHeartRateBPM: avgHR,
            detectedModality: modalityResult.modality,
            modalityConfidence: modalityResult.confidence,
            topPredictions: predictions,
            signature: signature,
            neuralEmbedding: extractedEmbedding,
            waveformPreview: waveform,
            velocityMetrics: vbt,
            rawIMUCSV: rawCSV
        )
    }

 /// Thread-safe ingestion of auxiliary AirPods / headphone vertical acceleration frames
 /// to assist lower-body lift detection (squats, lunges, leg press) when wrists stay quiet.
    public func ingestAuxiliaryHeadphoneFrame(_ frame: NormalizedIMUFrame) {
        headMotionReceiver.ingest(frame)
    }

    public var currentAuxiliaryHeadEnergy: Double {
        headMotionReceiver.currentEnergy
    }

 /// Thread-safe ingestion of auxiliary pocket-iPhone thigh motion frames to capture lower-body
 /// machines (leg press, seated leg extension/curl, hack squat) when wrists rest on side handles.
    public func ingestAuxiliaryPocketFrame(_ frame: NormalizedIMUFrame) {
        pocketMotionReceiver.ingest(frame)
    }

    public var currentAuxiliaryPocketEnergy: Double {
        pocketMotionReceiver.currentEnergy
    }

    #if canImport(CoreML)
 /// Fuses real-time DSP cycle count with V2 U-Net density-integral neural count.
 /// Unlike V1 (which discarded neural counts whenever |n - dsp| > 2), V2 trusts the
 /// real-human-trained density integral whenever neural activity is confident.
    public static func fuseRepCounts(
        dspReps: Int,
        neuralResult: NeuralRepCountResult,
        minRepsForSet: Int = 2
    ) -> Int {
        let n = neuralResult.repCount
        guard n >= 1 else { return max(1, dspReps) }
        let diff = abs(n - dspReps)
        if diff <= 1 {
            return max(1, Int((0.70 * neuralResult.densityIntegral + 0.30 * Double(dspReps)).rounded()))
        }
        if diff <= 3 {
            return max(1, Int((0.80 * neuralResult.densityIntegral + 0.20 * Double(dspReps)).rounded()))
        }
 // Large divergence (e.g., DSP 2x harmonic double-count or missed slow reps): trust neural when active
        if neuralResult.meanActiveProbability >= 0.28 && n >= minRepsForSet {
            return max(1, n)
        }
        return max(1, Int((0.55 * neuralResult.densityIntegral + 0.45 * Double(dspReps)).rounded()))
    }
    #endif

    private func mergePredictions(
        profilePreds: [ExercisePrediction],
        mlPreds: [ExercisePrediction]
    ) -> [ExercisePrediction] {
        let topMLConf = mlPreds.first?.confidence ?? 0
        let mlWeight = topMLConf >= 0.45 ? 0.78 : 0.65
        let canonicalWeight = 1.0 - mlWeight

        var combined: [String: (score: Double, source: PredictionSource)] = [:]
        for p in mlPreds {
            combined[p.exerciseID] = (p.confidence * mlWeight, .coreML)
        }
        for p in profilePreds {
 // Strong personally calibrated prototypes represent the user's own confirmed biomechanics
 // (including guided machines/cables outside the 17 CoreML classes) and should not be
 // artificially penalized below generic CoreML + canonical combinations.
            let weight: Double
            if p.source == .personalProfile {
                weight = p.confidence >= 0.82 ? 0.96 : 0.65
            } else {
                weight = canonicalWeight
            }
            if let existing = combined[p.exerciseID] {
                combined[p.exerciseID] = (
                    min(0.99, existing.score + p.confidence * weight),
                    p.source == .personalProfile ? .personalProfile : existing.source
                )
            } else {
                combined[p.exerciseID] = (min(0.99, p.confidence * weight), p.source)
            }
        }
        return combined
            .map { ExercisePrediction(exerciseID: $0.key, confidence: $0.value.score, source: $0.value.source) }
            .sorted { $0.confidence > $1.confidence }
            .prefix(4)
            .map { $0 }
    }

    private func downsampleWaveform(_ samples: [Double], targetPoints: Int) -> [Double] {
        guard !samples.isEmpty, targetPoints > 0 else { return [] }
        let maxAbs = max(0.05, samples.map(abs).max() ?? 1.0)
        if samples.count <= targetPoints {
            return samples.map { $0 / maxAbs }
        }
        let step = Double(samples.count - 1) / Double(max(1, targetPoints - 1))
        return (0..<targetPoints).map { idx in
            let sIdx = min(samples.count - 1, Int((Double(idx) * step).rounded()))
            return samples[sIdx] / maxAbs
        }
    }
}
