import Foundation

public enum ProgramSharePackError: Error, LocalizedError, Equatable {
    case payloadTooLarge(maxBytes: Int)
    case unsupportedSchemaVersion(Int)
    case invalidJSON
    case emptyProgram

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge(let maxBytes):
            return "Program file exceeds the \(maxBytes / 1024) KB safety limit."
        case .unsupportedSchemaVersion(let v):
            return "Unsupported program schema version (\(v))."
        case .invalidJSON:
            return "File is not a valid OpenMotra program pack."
        case .emptyProgram:
            return "Program pack contains no templates."
        }
    }
}

/// Versioned, clean-room portable JSON format for exporting and importing OpenMotra workout programs.
/// Applies strict bounds clamping and built-in catalog ID protection when decoding untrusted files.
public struct ProgramSharePack: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maxPayloadBytes = 2 * 1024 * 1024
    public static let maxTemplates = 50
    public static let maxExercisesPerTemplate = 40
    public static let maxCustomExercises = 50
    public static let maxTargetSets = 30
    public static let maxTargetReps = 200

    public var schemaVersion: Int
    public var programName: String
    public var author: String?
    public var notes: String?
    public var exportedAt: Date
    public var templates: [WorkoutTemplate]
    public var customExercises: [ExerciseDefinition]

    public init(
        schemaVersion: Int = ProgramSharePack.currentSchemaVersion,
        programName: String,
        author: String? = nil,
        notes: String? = nil,
        exportedAt: Date = Date(),
        templates: [WorkoutTemplate],
        customExercises: [ExerciseDefinition] = []
    ) {
        self.schemaVersion = schemaVersion
        self.programName = programName
        self.author = author
        self.notes = notes
        self.exportedAt = exportedAt
        self.templates = templates
        self.customExercises = customExercises
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

 /// Decodes and validates an untrusted `ProgramSharePack` payload:
 /// enforces byte size, schema version, array caps, numeric bounds, and strips custom exercise IDs
 /// that collide with built-in catalog definitions so untrusted imports cannot hijack built-in lifts.
    public static func decodeJSON(
        _ data: Data,
        protectedBuiltInIDs: Set<String> = []
    ) throws -> ProgramSharePack {
        guard data.count <= maxPayloadBytes else {
            throw ProgramSharePackError.payloadTooLarge(maxBytes: maxPayloadBytes)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var pack = try? decoder.decode(ProgramSharePack.self, from: data) else {
            throw ProgramSharePackError.invalidJSON
        }
        guard pack.schemaVersion == currentSchemaVersion else {
            throw ProgramSharePackError.unsupportedSchemaVersion(pack.schemaVersion)
        }
        guard !pack.templates.isEmpty else {
            throw ProgramSharePackError.emptyProgram
        }

        pack.programName = String(pack.programName.prefix(120))
        pack.author = pack.author.map { String($0.prefix(80)) }
        pack.notes = pack.notes.map { String($0.prefix(1000)) }

        pack.templates = pack.templates.prefix(maxTemplates).map { tpl in
            var copy = tpl
            copy.name = String(tpl.name.prefix(100))
            copy.focusSummary = String(tpl.focusSummary.prefix(160))
            copy.estimatedMinutes = max(5, min(300, tpl.estimatedMinutes))
            copy.exercises = tpl.exercises.prefix(maxExercisesPerTemplate).map { item in
                var e = item
                e.exerciseName = String(item.exerciseName.prefix(100))
                e.targetSets = max(1, min(maxTargetSets, item.targetSets))
                e.targetRepMin = max(1, min(maxTargetReps, item.targetRepMin))
                e.targetRepMax = max(e.targetRepMin, min(maxTargetReps, item.targetRepMax))
                if let w = item.suggestedWeightKg {
                    e.suggestedWeightKg = (w.isFinite && w >= 0) ? min(2_000, w) : nil
                }
                e.restSeconds = (item.restSeconds.isFinite && item.restSeconds >= 0) ? min(600, item.restSeconds) : 90
                return e
            }
            return copy
        }

        pack.customExercises = pack.customExercises
            .prefix(maxCustomExercises)
            .compactMap { ex -> ExerciseDefinition? in
                let trimmedID = ex.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedID.isEmpty, !protectedBuiltInIDs.contains(trimmedID) else { return nil }
                return ExerciseDefinition(
                    id: String(trimmedID.prefix(64)),
                    name: String(ex.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)),
                    primaryMuscles: ex.primaryMuscles.isEmpty ? [.core] : Array(ex.primaryMuscles.prefix(6)),
                    secondaryMuscles: Array(ex.secondaryMuscles.prefix(6)),
                    equipment: ex.equipment,
                    movementPattern: ex.movementPattern,
                    isUnilateral: ex.isUnilateral,
                    isBodyweight: ex.isBodyweight,
                    defaultIncrementKg: (ex.defaultIncrementKg.isFinite && ex.defaultIncrementKg > 0) ? min(50, ex.defaultIncrementKg) : nil,
                    supportsAutoDetect: ex.supportsAutoDetect,
                    aliases: Array(ex.aliases.prefix(12).map { String($0.prefix(80)) })
                )
            }

        return pack
    }

    public func writeShareFile(filename: String = "OpenMotra_Program.json") throws -> URL {
        let baseName = URL(fileURLWithPath: filename).lastPathComponent
        let safeName = (baseName.isEmpty || baseName == "." || baseName == "..") ? "OpenMotra_Program.json" : baseName
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        let data = try encodeJSON()
        try data.write(to: url, options: .atomic)
        return url
    }
}
