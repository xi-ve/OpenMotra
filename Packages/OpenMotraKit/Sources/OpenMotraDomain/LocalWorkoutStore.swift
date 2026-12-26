import Foundation

/// Local-first JSON file store (zero cloud dependencies, zero forced accounts) shared across tests and apps.
public actor LocalWorkoutStore {
    public struct Snapshot: Codable, Sendable, Equatable {
        public var sessions: [WorkoutSession]
        public var gyms: [GymProfile]
        public var activeGymID: UUID
        public var templates: [WorkoutTemplate]
        public var overrides: [MuscleGroup: MuscleRecoveryOverride]
        public var preferredUnit: WeightUnit
        public var customExercises: [ExerciseDefinition]
        public var appearanceMode: AppAppearanceMode
        public var defaultRestSeconds: Int
        public var bookmarkedExerciseIDs: Set<String>
        public var userProfile: UserProfile
        public var preferences: WorkoutPreferences

        public init(
            sessions: [WorkoutSession] = [],
            gyms: [GymProfile] = [.commercialGym, .homeDumbbells, .travelBodyweight],
            activeGymID: UUID? = nil,
            templates: [WorkoutTemplate] = [],
            overrides: [MuscleGroup: MuscleRecoveryOverride] = [:],
            preferredUnit: WeightUnit = .kg,
            customExercises: [ExerciseDefinition] = [],
            appearanceMode: AppAppearanceMode = .light,
            defaultRestSeconds: Int = 90,
            bookmarkedExerciseIDs: Set<String> = [],
            userProfile: UserProfile = .default,
            preferences: WorkoutPreferences = .default
        ) {
            self.sessions = sessions
            self.gyms = gyms.isEmpty ? [.commercialGym] : gyms
            self.activeGymID = activeGymID ?? self.gyms[0].id
            self.templates = templates
            self.overrides = overrides
            self.preferredUnit = preferredUnit
            self.customExercises = customExercises
            self.appearanceMode = appearanceMode
            self.defaultRestSeconds = defaultRestSeconds
            self.bookmarkedExerciseIDs = bookmarkedExerciseIDs
            self.userProfile = userProfile
            self.preferences = preferences
        }

        private enum CodingKeys: String, CodingKey {
            case sessions, gyms, activeGymID, templates, overrides, preferredUnit, customExercises, appearanceMode, defaultRestSeconds, bookmarkedExerciseIDs, userProfile, preferences
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.sessions = try c.decodeIfPresent([WorkoutSession].self, forKey: .sessions) ?? []
            let decodedGyms = try c.decodeIfPresent([GymProfile].self, forKey: .gyms) ?? []
            self.gyms = decodedGyms.isEmpty ? [.commercialGym, .homeDumbbells, .travelBodyweight] : decodedGyms
            self.activeGymID = try c.decodeIfPresent(UUID.self, forKey: .activeGymID) ?? self.gyms[0].id
            self.templates = try c.decodeIfPresent([WorkoutTemplate].self, forKey: .templates) ?? []
            self.overrides = try c.decodeIfPresent([MuscleGroup: MuscleRecoveryOverride].self, forKey: .overrides) ?? [:]
            self.preferredUnit = try c.decodeIfPresent(WeightUnit.self, forKey: .preferredUnit) ?? .kg
            self.customExercises = try c.decodeIfPresent([ExerciseDefinition].self, forKey: .customExercises) ?? []
            self.appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .light
            self.defaultRestSeconds = try c.decodeIfPresent(Int.self, forKey: .defaultRestSeconds) ?? 90
            self.bookmarkedExerciseIDs = try c.decodeIfPresent(Set<String>.self, forKey: .bookmarkedExerciseIDs) ?? []
            self.userProfile = try c.decodeIfPresent(UserProfile.self, forKey: .userProfile) ?? .default
            self.preferences = try c.decodeIfPresent(WorkoutPreferences.self, forKey: .preferences) ?? .default
        }
    }

    private let fileURL: URL
    private var snapshot: Snapshot

    public init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.fileURL = baseDir.appendingPathComponent("openmotra_local_store.json")

        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder.openMotra.decode(Snapshot.self, from: data) {
            self.snapshot = decoded
        } else {
            self.snapshot = Snapshot()
        }
    }

    public func loadSnapshot() -> Snapshot {
        snapshot
    }

    public func saveSnapshot(_ next: Snapshot) throws {
        snapshot = next
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder.openMotra.encode(next)
        try data.write(to: fileURL, options: .atomic)
    }

    public func appendSession(_ session: WorkoutSession) throws -> Snapshot {
        var next = snapshot
        next.sessions.removeAll { $0.id == session.id }
        next.sessions.insert(session, at: 0)
        try saveSnapshot(next)
        return next
    }
}

private extension JSONEncoder {
    static var openMotra: JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        return enc
    }
}

private extension JSONDecoder {
    static var openMotra: JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}
