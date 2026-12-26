import Foundation
import WearableBridge

/// Ranked exercise prediction returned by the on-device classifier.
public struct ExercisePrediction: Codable, Sendable, Equatable, Identifiable {
    public var id: String { exerciseID }
    public let exerciseID: String
    public let confidence: Double
    public let source: PredictionSource

    public init(exerciseID: String, confidence: Double, source: PredictionSource) {
        self.exerciseID = exerciseID
        self.confidence = confidence
        self.source = source
    }
}

public enum PredictionSource: String, Codable, Sendable {
    case personalProfile
    case canonicalPrototype
    case coreML
    case zeroShotSemantic
    case userLocked
}

/// Stored positive biomechanical + neural prototype for one exercise in the user's private Personal Kinetic Profile.
public struct KineticPrototype: Codable, Sendable, Equatable {
    public let exerciseID: String
    public var signature: MotionSignature
    public var neuralEmbedding: [Float]?
    public var confirmationCount: Int
    public var lastUpdated: Date

    public init(
        exerciseID: String,
        signature: MotionSignature,
        neuralEmbedding: [Float]? = nil,
        confirmationCount: Int = 1,
        lastUpdated: Date = Date()
    ) {
        self.exerciseID = exerciseID
        self.signature = signature
        self.neuralEmbedding = neuralEmbedding
        self.confirmationCount = max(1, confirmationCount)
        self.lastUpdated = lastUpdated
    }

    private enum CodingKeys: String, CodingKey {
        case exerciseID, signature, neuralEmbedding, confirmationCount, lastUpdated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exerciseID = try c.decode(String.self, forKey: .exerciseID)
        self.signature = try c.decode(MotionSignature.self, forKey: .signature)
        self.neuralEmbedding = try c.decodeIfPresent([Float].self, forKey: .neuralEmbedding)
        self.confirmationCount = try c.decodeIfPresent(Int.self, forKey: .confirmationCount) ?? 1
        self.lastUpdated = try c.decodeIfPresent(Date.self, forKey: .lastUpdated) ?? Date()
    }
}

/// Private, on-device adaptive exercise recognizer.
/// Keeps positive calibrations (`userPrototypes`) strictly separated from contrastive
/// negative rejections (`negativeEmbeddingsByID`) so rejected classes are never scored as positive matches.
public final class PersonalKineticProfile: @unchecked Sendable {
    private struct PersistedProfile: Codable {
        var schemaVersion: Int = 2
        var userPrototypes: [String: KineticPrototype]
        var negativeEmbeddingsByID: [String: [[Float]]]
    }

    private struct LegacyKineticPrototype: Codable {
        let exerciseID: String
        let signature: MotionSignature
        let neuralEmbedding: [Float]?
        let confirmationCount: Int?
        let lastUpdated: Date?
        let negativeEmbeddings: [[Float]]?
    }

    private let lock = NSLock()
    private var userPrototypes: [String: KineticPrototype] = [:]
    private var negativeEmbeddingsByID: [String: [[Float]]] = [:]
    private let canonicalPrototypes: [String: MotionSignature]
    private let storageURL: URL?

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        self.canonicalPrototypes = Self.buildCanonicalPrototypes()
        if let url = storageURL {
            loadFromDisk(url: url)
        }
    }

    private static func buildCanonicalPrototypes() -> [String: MotionSignature] {
        var result: [String: MotionSignature] = [:]
        for exID in SyntheticWorkoutGenerator.canonicalExerciseIDs {
            let frames = SyntheticWorkoutGenerator.generateSet(
                .init(exerciseID: exID, repCount: 6, repDurationSeconds: 2.0, leadInRestSeconds: 0, leadOutRestSeconds: 0)
            )
            result[exID] = ExerciseFeatureExtractor.extract(from: frames, estimatedCadenceHz: 0.5)
        }
        return result
    }

 /// Classifies an observed set, fusing 64-D neural cosine similarity with 24-D physics signatures
 /// for personally confirmed exercises (`confirmationCount >= 1`).
 /// Pass `applyNegativePenalties: false` when the caller applies `negativeContrastPenalty` once post-merge.
    public func classify(
        signature: MotionSignature,
        neuralEmbedding: [Float]? = nil,
        candidateExerciseIDs: [String]? = nil,
        topK: Int = 4,
        applyNegativePenalties: Bool = true
    ) -> [ExercisePrediction] {
        lock.lock()
        let personal = userPrototypes
        let negatives = negativeEmbeddingsByID
        lock.unlock()

        var scored: [String: ExercisePrediction] = [:]

        for (exID, proto) in canonicalPrototypes {
            if let allowed = candidateExerciseIDs, !allowed.contains(exID) { continue }
            let sim = signature.similarity(to: proto)
            scored[exID] = ExercisePrediction(exerciseID: exID, confidence: sim, source: .canonicalPrototype)
        }

        for (exID, proto) in personal where proto.confirmationCount >= 1 {
            if let allowed = candidateExerciseIDs, !allowed.contains(exID) { continue }
            let physSim = signature.similarity(to: proto.signature)
            let baseSim: Double
            if let obsEmb = neuralEmbedding, let protoEmb = proto.neuralEmbedding,
               let cosSim = Self.cosineSimilarity(obsEmb, protoEmb) {
                let normCos = max(0.0, min(1.0, (cosSim + 1.0) * 0.5))
                baseSim = 0.60 * normCos + 0.40 * physSim
            } else {
                baseSim = physSim
            }
            let boost = min(0.08, Double(proto.confirmationCount) * 0.015)
            let adjusted = max(0.01, min(0.99, baseSim + boost))
            if let existing = scored[exID] {
                if adjusted >= existing.confidence {
                    scored[exID] = ExercisePrediction(exerciseID: exID, confidence: adjusted, source: .personalProfile)
                }
            } else {
                scored[exID] = ExercisePrediction(exerciseID: exID, confidence: adjusted, source: .personalProfile)
            }
        }

        if applyNegativePenalties, let obsEmb = neuralEmbedding {
            for (exID, pred) in scored {
                let pen = Self.computeContrastPenalty(observed: obsEmb, negatives: negatives[exID] ?? [])
                if pen > 0 {
                    scored[exID] = ExercisePrediction(
                        exerciseID: exID,
                        confidence: max(0.01, pred.confidence - pen),
                        source: pred.source
                    )
                }
            }
        }

        return scored.values
            .sorted { $0.confidence > $1.confidence }
            .prefix(max(1, topK))
            .map { $0 }
    }

 /// Unified feedback entry point shared by iPhone & Apple Watch confirmation flows.
    public func recordFeedback(
        for detection: CompletedSetDetection,
        confirmedExerciseID: String
    ) {
        if let wrongID = detection.primaryExerciseID, wrongID != confirmedExerciseID {
            recordCorrection(
                predictedWrongID: wrongID,
                actualExerciseID: confirmedExerciseID,
                signature: detection.signature,
                neuralEmbedding: detection.neuralEmbedding
            )
        } else {
            recordConfirmation(
                exerciseID: confirmedExerciseID,
                signature: detection.signature,
                neuralEmbedding: detection.neuralEmbedding
            )
        }
    }

 /// Contrastive negative feedback when the user swaps a misclassified exercise (`wrongID -> actualID`):
 /// strengthens `actualID` AND records a negative embedding under `wrongID` (never creating phantom positive prototypes).
    public func recordCorrection(
        predictedWrongID: String?,
        actualExerciseID: String,
        signature: MotionSignature,
        neuralEmbedding: [Float]? = nil
    ) {
        recordConfirmation(exerciseID: actualExerciseID, signature: signature, neuralEmbedding: neuralEmbedding)
        guard let wrongID = predictedWrongID, wrongID != actualExerciseID,
              let normEmb = neuralEmbedding.flatMap({ Self.l2Normalize($0) }) else {
            return
        }
        lock.lock()
        var negList = negativeEmbeddingsByID[wrongID] ?? []
        negList.append(normEmb)
        if negList.count > 8 { negList.removeFirst() }
        negativeEmbeddingsByID[wrongID] = negList

        if var wrongProto = userPrototypes[wrongID],
           let oldEmb = wrongProto.neuralEmbedding,
           oldEmb.count == normEmb.count {
            let repelled = zip(oldEmb, normEmb).map { $0 - 0.12 * $1 }
            if let unit = Self.l2Normalize(repelled) {
                wrongProto.neuralEmbedding = unit
                wrongProto.lastUpdated = Date()
                userPrototypes[wrongID] = wrongProto
            }
        }
        let snapshot = PersistedProfile(userPrototypes: userPrototypes, negativeEmbeddingsByID: negativeEmbeddingsByID)
        lock.unlock()

        if let url = storageURL {
            saveToDisk(snapshot, url: url)
        }
    }

 /// Single canonical contrastive penalty [0...0.26] applied once per exercise prediction.
    public func negativeContrastPenalty(for exerciseID: String, neuralEmbedding: [Float]?) -> Double {
        guard let obsEmb = neuralEmbedding else { return 0 }
        lock.lock()
        let negs = negativeEmbeddingsByID[exerciseID] ?? []
        lock.unlock()
        return Self.computeContrastPenalty(observed: obsEmb, negatives: negs)
    }

    private static func computeContrastPenalty(observed: [Float], negatives: [[Float]]) -> Double {
        guard !negatives.isEmpty else { return 0 }
        let maxNegCos = negatives.compactMap { cosineSimilarity(observed, $0) }.max() ?? -1.0
        guard maxNegCos > 0.65 else { return 0 }
        return min(0.26, (maxNegCos - 0.65) * 0.75)
    }

    public func recordConfirmation(
        exerciseID: String,
        signature: MotionSignature,
        neuralEmbedding: [Float]? = nil
    ) {
        let normalizedNewEmb = neuralEmbedding.flatMap { Self.l2Normalize($0) }
        lock.lock()
        if var existing = userPrototypes[exerciseID] {
            let adaptiveWeight = max(0.15, 1.0 / Double(existing.confirmationCount + 1))
            existing.signature = existing.signature.blended(with: signature, weight: adaptiveWeight)
            if let newEmb = normalizedNewEmb {
                if let oldEmb = existing.neuralEmbedding, oldEmb.count == newEmb.count {
                    existing.neuralEmbedding = Self.blendEmbeddings(oldEmb, with: newEmb, weight: Float(adaptiveWeight))
                } else {
                    existing.neuralEmbedding = newEmb
                }
            }
            existing.confirmationCount += 1
            existing.lastUpdated = Date()
            userPrototypes[exerciseID] = existing
        } else {
            userPrototypes[exerciseID] = KineticPrototype(
                exerciseID: exerciseID,
                signature: signature,
                neuralEmbedding: normalizedNewEmb,
                confirmationCount: 1,
                lastUpdated: Date()
            )
        }
        let snapshot = PersistedProfile(userPrototypes: userPrototypes, negativeEmbeddingsByID: negativeEmbeddingsByID)
        lock.unlock()

        if let url = storageURL {
            saveToDisk(snapshot, url: url)
        }
    }

    public func learnedExerciseCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return userPrototypes.values.filter { $0.confirmationCount >= 1 }.count
    }

    public func calibrationCount(for exerciseID: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return userPrototypes[exerciseID]?.confirmationCount ?? 0
    }

    public func resetCalibration(for exerciseID: String) {
        lock.lock()
        userPrototypes.removeValue(forKey: exerciseID)
        negativeEmbeddingsByID.removeValue(forKey: exerciseID)
        let snapshot = PersistedProfile(userPrototypes: userPrototypes, negativeEmbeddingsByID: negativeEmbeddingsByID)
        lock.unlock()
        if let url = storageURL {
            saveToDisk(snapshot, url: url)
        }
    }

    public func resetPersonalAdaptations() {
        lock.lock()
        userPrototypes.removeAll()
        negativeEmbeddingsByID.removeAll()
        lock.unlock()
        if let url = storageURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public static func l2Normalize(_ vec: [Float]) -> [Float]? {
        guard !vec.isEmpty else { return nil }
        var normSq: Float = 0
        for v in vec {
            if !v.isFinite { return nil }
            normSq += v * v
        }
        let norm = sqrt(normSq)
        guard norm > 1e-6 else { return nil }
        return vec.map { $0 / norm }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Double? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var dot: Double = 0
        var normA: Double = 0
        var normB: Double = 0
        for i in 0..<a.count {
            let va = Double(a[i])
            let vb = Double(b[i])
            dot += va * vb
            normA += va * va
            normB += vb * vb
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-9 else { return nil }
        return max(-1.0, min(1.0, dot / denom))
    }

    private static func blendEmbeddings(_ old: [Float], with newer: [Float], weight: Float) -> [Float] {
        let w = min(max(weight, 0.05), 0.95)
        let blended = zip(old, newer).map { $0 * (1.0 - w) + $1 * w }
        return l2Normalize(blended) ?? newer
    }

    private func loadFromDisk(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        if let v2 = try? JSONDecoder().decode(PersistedProfile.self, from: data) {
            lock.lock()
            userPrototypes = v2.userPrototypes.filter { $0.value.confirmationCount >= 1 }
            negativeEmbeddingsByID = v2.negativeEmbeddingsByID
            lock.unlock()
            return
        }
 // Backward-compatible migration from v1 `[String: KineticPrototype]` format
        if let legacy = try? JSONDecoder().decode([String: LegacyKineticPrototype].self, from: data) {
            var migratedProtos: [String: KineticPrototype] = [:]
            var migratedNegs: [String: [[Float]]] = [:]
            for (exID, item) in legacy {
                let count = item.confirmationCount ?? 1
                if count >= 1 {
                    migratedProtos[exID] = KineticPrototype(
                        exerciseID: item.exerciseID,
                        signature: item.signature,
                        neuralEmbedding: item.neuralEmbedding,
                        confirmationCount: count,
                        lastUpdated: item.lastUpdated ?? Date()
                    )
                }
                if let negs = item.negativeEmbeddings, !negs.isEmpty {
                    migratedNegs[exID] = Array(negs.suffix(8))
                }
            }
            lock.lock()
            userPrototypes = migratedProtos
            negativeEmbeddingsByID = migratedNegs
            lock.unlock()
        }
    }

    private func saveToDisk(_ profile: PersistedProfile, url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(profile) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
