import Foundation
import WearableBridge
import OpenKineticCore
import OpenMotraDomain

public enum ProgramPackImportResult: Equatable, Sendable {
    case notAProgramPack
    case invalid(String)
    case imported(added: Int, skipped: Int)
}

extension OpenMotraAppState {

 // MARK: - Systemic HRV / RHR / Sleep Readiness

    public func systemicReadiness(using precomputedMap: [MuscleGroup: MuscleRecoveryStatus]? = nil) -> SystemicReadinessAssessment {
        RecoveryEngine.assessSystemicReadiness(
            sessions: sessions,
            recoveryMap: precomputedMap ?? recoveryMap,
            biometrics: healthKit.biometrics
        )
    }

 // MARK: - Kinetic Context Prior, Zero-Shot Matcher & Auxiliary Motion Sensors

    public func refreshKineticContext() {
        kineticEngine.useNeuralModels = (preferences.detectionEngineMode == .neuralAndMotion)
        kineticEngine.captureRawIMUCSV = preferences.captureLabeledIMU
        let gymSnapshot = activeGym
        let catalogRef = catalog
        kineticEngine.contextPrior = ExerciseContextPriorBuilder.build(
            gym: gymSnapshot,
            history: sessions,
            activeWorkout: activeWorkout,
            catalog: catalogRef
        )
        kineticEngine.zeroShotAugmenter = { predictions, signature, modality in
            ZeroShotExerciseMatcher.augmentPredictions(
                predictions,
                signature: signature,
                modality: modality,
                gym: gymSnapshot,
                catalog: catalogRef
            )
        }
    }

 /// Starts or stops AirPods head motion and Pocket iPhone thigh motion to match preferences & active workout state.
    public func syncAuxiliaryMotionSensors() {
        let isActive = activeWorkout != nil
        if isActive && preferences.headphoneMotionEnabled {
            let headReceiver = kineticEngine.headMotionReceiver
            headphoneMotion.start { frame in
                headReceiver.ingest(frame)
            }
        } else {
            headphoneMotion.stop()
        }

        if isActive && preferences.pocketMotionEnabled {
            let pocketReceiver = kineticEngine.pocketMotionReceiver
            pocketMotion.start { frame in
                pocketReceiver.ingest(frame)
            }
        } else {
            pocketMotion.stop()
        }
    }

    public func syncHeadphoneMotionState() {
        syncAuxiliaryMotionSensors()
    }

    public func stopHeadphoneMotion() {
        headphoneMotion.stop()
        pocketMotion.stop()
    }

 // MARK: - Labeled IMU Dataset Capture Flywheel

    public func refreshLabeledIMUTraceCount() {
        let store = labeledIMUStore
        Task.detached(priority: .utility) {
            let count = store.currentTraceCount()
            await MainActor.run { [weak self] in
                self?.labeledIMUTraceCount = count
            }
        }
    }

    func saveLabeledIMUTrace(exerciseID: String, csv: String) {
        let store = labeledIMUStore
        Task.detached(priority: .utility) {
            let nextCount = store.saveTrace(exerciseID: exerciseID, csv: csv)
            await MainActor.run { [weak self] in
                self?.labeledIMUTraceCount = nextCount
            }
        }
    }

    public func clearLabeledIMUTraces() {
        let store = labeledIMUStore
        labeledIMUTraceCount = 0
        Task.detached(priority: .utility) {
            store.clearAll()
        }
    }

 // MARK: - Portable Program Share Pack JSON

    public func makeProgramSharePackSnapshot() -> ProgramSharePack {
        ProgramSharePack(
            programName: "\(userProfile.displayName)'s OpenMotra Program",
            author: userProfile.displayName,
            templates: templates,
            customExercises: customExercises
        )
    }

    public func importProgramPack(data: Data) async -> ProgramPackImportResult {
 // Inspect first non-whitespace byte (skipping optional UTF-8 BOM) BEFORE allocating Foundation
 // JSON object graphs so oversized untrusted files cannot bypass ProgramSharePack.maxPayloadBytes.
        let isJSONObject: Bool = {
            var idx = data.startIndex
            if data.count >= 3, data[idx] == 0xEF, data[data.index(idx, offsetBy: 1)] == 0xBB, data[data.index(idx, offsetBy: 2)] == 0xBF {
                idx = data.index(idx, offsetBy: 3)
            }
            while idx < data.endIndex {
                let b = data[idx]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                    idx = data.index(after: idx)
                    continue
                }
                return b == 0x7B // '{'
            }
            return false
        }()
        guard isJSONObject else { return .notAProgramPack }
        guard data.count <= ProgramSharePack.maxPayloadBytes else {
            return .invalid(ProgramSharePackError.payloadTooLarge(maxBytes: ProgramSharePack.maxPayloadBytes).localizedDescription)
        }
        guard let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              jsonObj["schemaVersion"] != nil || jsonObj["programName"] != nil else {
            return .notAProgramPack
        }
        let customIDSet = Set(customExercises.map(\.id))
        let builtInIDs = Set(catalog.allExercises.map(\.id)).subtracting(customIDSet)
        let pack: ProgramSharePack
        do {
            pack = try ProgramSharePack.decodeJSON(data, protectedBuiltInIDs: builtInIDs)
        } catch {
            return .invalid(error.localizedDescription)
        }

        for ex in pack.customExercises where !builtInIDs.contains(ex.id) {
            catalog.registerCustomExercise(ex)
            if !customExercises.contains(where: { $0.id == ex.id }) {
                customExercises.append(ex)
            }
        }
        var added = 0
        var skipped = 0
        for tpl in pack.templates {
            if templates.contains(where: { $0.id == tpl.id || $0.name.lowercased() == tpl.name.lowercased() }) {
                skipped += 1
            } else {
                templates.insert(tpl, at: 0)
                added += 1
            }
        }
        if added > 0 || !pack.customExercises.isEmpty {
            await persist()
        }
        return .imported(added: added, skipped: skipped)
    }

    #if DEBUG
    public func simulateWearableSet(exerciseID: String, reps: Int = 8, speedMultiplier: Double = 2.5) {
        simTask?.cancel()
        kineticEngine.reset()
        kineticEngine.lockedExerciseID = nil
        kineticEngine.templateCandidateExerciseIDs = nil
        refreshKineticContext()
        isSimulatingSet = true

        let frames = SyntheticWorkoutGenerator.generateSet(
            .init(
                exerciseID: exerciseID,
                repCount: reps,
                repDurationSeconds: 1.9,
                leadInRestSeconds: 0.6,
                leadOutRestSeconds: 3.5,
                placement: selectedPlacement
            )
        )

        simTask = Task { [weak self] in
            guard let self else { return }
            let stepNs = UInt64((0.02 / max(0.5, speedMultiplier)) * 1_000_000_000)
            for frame in frames {
                if Task.isCancelled { break }
                let output = self.kineticEngine.process(frame: frame)
                self.livePhase = output.phase
                self.liveSignalEnergy = output.signalEnergy
                self.liveHeartRateBPM = frame.heartRateBPM
                if let detected = output.completedSet {
                    self.pendingDetection = detected
                }
                try? await Task.sleep(nanoseconds: stepNs)
            }
            self.isSimulatingSet = false
        }
    }
    #endif
}
