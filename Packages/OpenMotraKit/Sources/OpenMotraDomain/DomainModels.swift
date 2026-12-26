import Foundation
import OpenKineticCore

public enum AppAppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case light
    case dark
    case system

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }
}

public enum BodyRegion: String, Codable, Sendable, CaseIterable {
    case upperPush
    case upperPull
    case lower
    case core

    public var displayName: String {
        switch self {
        case .upperPush: return "Upper Push"
        case .upperPull: return "Upper Pull"
        case .lower: return "Lower Body"
        case .core: return "Core"
        }
    }
}

public enum MuscleGroup: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case chest
    case upperBack
    case lats
    case frontDelts
    case sideDelts
    case rearDelts
    case biceps
    case triceps
    case forearms
    case quads
    case hamstrings
    case glutes
    case calves
    case core

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chest: return "Chest"
        case .upperBack: return "Upper Back"
        case .lats: return "Lats"
        case .frontDelts: return "Front Delts"
        case .sideDelts: return "Side Delts"
        case .rearDelts: return "Rear Delts"
        case .biceps: return "Biceps"
        case .triceps: return "Triceps"
        case .forearms: return "Forearms"
        case .quads: return "Quads"
        case .hamstrings: return "Hamstrings"
        case .glutes: return "Glutes"
        case .calves: return "Calves"
        case .core: return "Core"
        }
    }

    public var region: BodyRegion {
        switch self {
        case .chest, .frontDelts, .sideDelts, .triceps:
            return .upperPush
        case .upperBack, .lats, .rearDelts, .biceps, .forearms:
            return .upperPull
        case .quads, .hamstrings, .glutes, .calves:
            return .lower
        case .core:
            return .core
        }
    }

 /// Typical recovery time constant (hours to recover ~63% of acute fatigue).
    public var recoveryTauHours: Double {
        switch self {
        case .quads, .hamstrings, .glutes: return 48.0
        case .chest, .lats, .upperBack: return 38.0
        case .frontDelts, .triceps, .biceps: return 30.0
        case .sideDelts, .rearDelts, .forearms, .calves, .core: return 24.0
        }
    }
}

public enum EquipmentType: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case barbell
    case dumbbell
    case kettlebell
    case cable
    case machine
    case smithMachine
    case bodyweight
    case pullUpBar
    case dipBars
    case resistanceBand
    case ezBar
    case trapBar

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .barbell: return "Barbell"
        case .dumbbell: return "Dumbbells"
        case .kettlebell: return "Kettlebells"
        case .cable: return "Cable Machine"
        case .machine: return "Machines"
        case .smithMachine: return "Smith Machine"
        case .bodyweight: return "Bodyweight"
        case .pullUpBar: return "Pull-Up Bar"
        case .dipBars: return "Dip Bars"
        case .resistanceBand: return "Resistance Bands"
        case .ezBar: return "EZ-Bar"
        case .trapBar: return "Trap Bar"
        }
    }

    public var defaultIncrementKg: Double {
        switch self {
        case .barbell, .trapBar, .smithMachine: return 2.5
        case .dumbbell, .kettlebell: return 2.0
        case .cable, .machine, .ezBar: return 2.5
        case .bodyweight, .pullUpBar, .dipBars, .resistanceBand: return 2.5
        }
    }
}

public enum MovementPattern: String, Codable, Sendable, CaseIterable {
    case horizontalPush
    case verticalPush
    case horizontalPull
    case verticalPull
    case squat
    case hinge
    case lunge
    case isolationCurl
    case isolationExtension
    case lateralRaise
    case core
    case carry
}

public struct ExerciseDefinition: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let primaryMuscles: [MuscleGroup]
    public let secondaryMuscles: [MuscleGroup]
    public let equipment: EquipmentType
    public let movementPattern: MovementPattern
    public let isUnilateral: Bool
    public let isBodyweight: Bool
    public let defaultIncrementKg: Double
    public let supportsAutoDetect: Bool
    public let aliases: [String]

    public init(
        id: String,
        name: String,
        primaryMuscles: [MuscleGroup],
        secondaryMuscles: [MuscleGroup] = [],
        equipment: EquipmentType,
        movementPattern: MovementPattern,
        isUnilateral: Bool = false,
        isBodyweight: Bool = false,
        defaultIncrementKg: Double? = nil,
        supportsAutoDetect: Bool = true,
        aliases: [String] = []
    ) {
        self.id = id
        self.name = name
        self.primaryMuscles = primaryMuscles
        self.secondaryMuscles = secondaryMuscles
        self.equipment = equipment
        self.movementPattern = movementPattern
        self.isUnilateral = isUnilateral
        self.isBodyweight = isBodyweight
        self.defaultIncrementKg = defaultIncrementKg ?? equipment.defaultIncrementKg
        self.supportsAutoDetect = supportsAutoDetect
        self.aliases = aliases
    }

    public func isPerHandDumbbell(mode: DumbbellWeightMode) -> Bool {
        equipment == .dumbbell && mode == .perHand
    }

    public var isCompound: Bool {
        if secondaryMuscles.count >= 2 { return true }
        switch movementPattern {
        case .horizontalPush, .verticalPush, .horizontalPull, .verticalPull, .squat, .hinge, .lunge:
            return true
        case .isolationCurl, .isolationExtension, .lateralRaise, .core, .carry:
            return false
        }
    }

    public func defaultRestSeconds(preferences: WorkoutPreferences) -> Int {
        isCompound ? preferences.compoundRestSeconds : preferences.isolationRestSeconds
    }
}

/// Gym Builder profile capturing available equipment and exact weight increments.
public struct GymProfile: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var availableEquipment: Set<EquipmentType>
    public var barbellWeightKg: Double
    public var customIncrementsKg: [EquipmentType: Double]
    public var perExerciseIncrementsKg: [String: Double]
    public var isDefault: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        availableEquipment: Set<EquipmentType>,
        barbellWeightKg: Double = 20.0,
        customIncrementsKg: [EquipmentType: Double] = [:],
        perExerciseIncrementsKg: [String: Double] = [:],
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.availableEquipment = availableEquipment
        self.barbellWeightKg = barbellWeightKg
        self.customIncrementsKg = customIncrementsKg
        self.perExerciseIncrementsKg = perExerciseIncrementsKg
        self.isDefault = isDefault
    }

    public func incrementKg(for exercise: ExerciseDefinition) -> Double {
        if let specific = perExerciseIncrementsKg[exercise.id] {
            return max(0.5, specific)
        }
        if let equipInc = customIncrementsKg[exercise.equipment] {
            return max(0.5, equipInc)
        }
        return exercise.defaultIncrementKg
    }

    public func snapWeightKg(_ rawWeightKg: Double, for exercise: ExerciseDefinition) -> Double {
        let inc = incrementKg(for: exercise)
        guard inc > 0 else { return max(0, rawWeightKg) }
        return max(0, (rawWeightKg / inc).rounded() * inc)
    }

    public static let commercialGym = GymProfile(
        name: "Commercial Gym",
        availableEquipment: Set(EquipmentType.allCases),
        barbellWeightKg: 20.0,
        isDefault: true
    )

    public static let homeDumbbells = GymProfile(
        name: "Home Dumbbells",
        availableEquipment: [.dumbbell, .bodyweight, .pullUpBar, .resistanceBand],
        barbellWeightKg: 20.0,
        customIncrementsKg: [.dumbbell: 2.0]
    )

    public static let travelBodyweight = GymProfile(
        name: "Travel / Bodyweight",
        availableEquipment: [.bodyweight, .resistanceBand],
        barbellWeightKg: 0.0
    )
}

public enum SetType: String, Codable, Sendable, CaseIterable {
    case warmup
    case working
    case dropset
    case failure

    public var shortLabel: String {
        switch self {
        case .warmup: return "W"
        case .working: return "S"
        case .dropset: return "D"
        case .failure: return "F"
        }
    }
}

public struct WorkoutSetLog: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var setIndex: Int
    public var weightKg: Double
    public var reps: Int
    public var setType: SetType
    public var restSeconds: TimeInterval?
    public var detectedAutomatically: Bool
    public var averageHeartRateBPM: Double?
    public var rpe: Double?
    public var notes: String?
    public var completedAt: Date
    public var isCompleted: Bool
    public var durationSeconds: TimeInterval?
    public var distanceMeters: Double?
    public var velocityMetrics: SetVelocityMetrics?

    public init(
        id: UUID = UUID(),
        setIndex: Int,
        weightKg: Double,
        reps: Int,
        setType: SetType = .working,
        restSeconds: TimeInterval? = nil,
        detectedAutomatically: Bool = false,
        averageHeartRateBPM: Double? = nil,
        rpe: Double? = nil,
        notes: String? = nil,
        completedAt: Date = Date(),
        isCompleted: Bool = true,
        durationSeconds: TimeInterval? = nil,
        distanceMeters: Double? = nil,
        velocityMetrics: SetVelocityMetrics? = nil
    ) {
        self.id = id
        self.setIndex = setIndex
        self.weightKg = max(0, weightKg)
        self.reps = max(0, reps)
        self.setType = setType
        self.restSeconds = restSeconds
        self.detectedAutomatically = detectedAutomatically
        self.averageHeartRateBPM = averageHeartRateBPM
        self.rpe = rpe
        self.notes = notes
        self.completedAt = completedAt
        self.isCompleted = isCompleted
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.velocityMetrics = velocityMetrics
    }

    private enum CodingKeys: String, CodingKey {
        case id, setIndex, weightKg, reps, setType, restSeconds, detectedAutomatically, averageHeartRateBPM, rpe, notes, completedAt, isCompleted, durationSeconds, distanceMeters, velocityMetrics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.setIndex = try c.decode(Int.self, forKey: .setIndex)
        self.weightKg = max(0, try c.decode(Double.self, forKey: .weightKg))
        self.reps = max(0, try c.decode(Int.self, forKey: .reps))
        self.setType = try c.decodeIfPresent(SetType.self, forKey: .setType) ?? .working
        self.restSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .restSeconds)
        self.detectedAutomatically = try c.decodeIfPresent(Bool.self, forKey: .detectedAutomatically) ?? false
        self.averageHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .averageHeartRateBPM)
        self.rpe = try c.decodeIfPresent(Double.self, forKey: .rpe)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt) ?? Date()
        self.isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? true
        self.durationSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .durationSeconds)
        self.distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        self.velocityMetrics = try c.decodeIfPresent(SetVelocityMetrics.self, forKey: .velocityMetrics)
    }

 /// Returns a compact copy with per-rep velocity arrays stripped for WatchConnectivity payloads.
    public func compactForWatchSync() -> WorkoutSetLog {
        guard let vbt = velocityMetrics, !vbt.repVelocitiesMPS.isEmpty else { return self }
        var copy = self
        copy.velocityMetrics = SetVelocityMetrics(
            meanConcentricVelocityMPS: vbt.meanConcentricVelocityMPS,
            peakConcentricVelocityMPS: vbt.peakConcentricVelocityMPS,
            velocityLossPercent: vbt.velocityLossPercent,
            estimatedRIR: vbt.estimatedRIR,
            meanEccentricSeconds: vbt.meanEccentricSeconds,
            meanConcentricSeconds: vbt.meanConcentricSeconds,
            tempoNotation: vbt.tempoNotation,
            romConsistencyPercent: vbt.romConsistencyPercent,
            repVelocitiesMPS: [],
            meanROMCm: vbt.meanROMCm,
            usedZUPT: vbt.usedZUPT
        )
        return copy
    }

    public var volumeKg: Double {
        weightKg * Double(reps)
    }

 /// Estimated 1RM using Epley formula (caps reps at 15 for stability).
    public var estimated1RMKg: Double {
        guard weightKg > 0, reps > 0 else { return 0 }
        if reps == 1 { return weightKg }
        let cappedReps = min(reps, 15)
        return weightKg * (1.0 + Double(cappedReps) / 30.0)
    }
}

public struct WorkoutExerciseLog: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var exerciseID: String
    public var exerciseName: String
    public var sets: [WorkoutSetLog]
    public var notes: String?
    public var supersetGroupID: UUID?

    public init(
        id: UUID = UUID(),
        exerciseID: String,
        exerciseName: String,
        sets: [WorkoutSetLog] = [],
        notes: String? = nil,
        supersetGroupID: UUID? = nil
    ) {
        self.id = id
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.sets = sets
        self.notes = notes
        self.supersetGroupID = supersetGroupID
    }

    private enum CodingKeys: String, CodingKey {
        case id, exerciseID, exerciseName, sets, notes, supersetGroupID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.exerciseID = try c.decode(String.self, forKey: .exerciseID)
        self.exerciseName = try c.decode(String.self, forKey: .exerciseName)
        self.sets = try c.decodeIfPresent([WorkoutSetLog].self, forKey: .sets) ?? []
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.supersetGroupID = try c.decodeIfPresent(UUID.self, forKey: .supersetGroupID)
    }

    public var totalVolumeKg: Double {
        sets.reduce(0) { $0 + $1.volumeKg }
    }

    public func effectiveVolumeKg(dumbbellMode: DumbbellWeightMode, catalog: ExerciseCatalog = .shared) -> Double {
        let isDBPerHand = dumbbellMode == .perHand && catalog.exercise(id: exerciseID)?.equipment == .dumbbell
        let multiplier = isDBPerHand ? 2.0 : 1.0
        return sets.reduce(0) { $0 + $1.volumeKg * multiplier }
    }

 /// Effective volume across completed sets only, guarding against non-finite weights
 /// and honoring the user's dumbbell display mode.
    public func completedEffectiveVolumeKg(dumbbellMode: DumbbellWeightMode, catalog: ExerciseCatalog = .shared) -> Double {
        let isDBPerHand = dumbbellMode == .perHand && catalog.exercise(id: exerciseID)?.equipment == .dumbbell
        let multiplier = isDBPerHand ? 2.0 : 1.0
        return sets.reduce(0) { total, set in
            guard set.isCompleted else { return total }
            let safeWeight = (set.weightKg.isFinite && set.weightKg >= 0) ? set.weightKg : 0.0
            let safeReps = max(0, set.reps)
            return total + safeWeight * Double(safeReps) * multiplier
        }
    }

    public var workingSetCount: Int {
        sets.filter { $0.setType != .warmup }.count
    }

    public var bestEstimated1RMKg: Double {
        sets.map(\.estimated1RMKg).max() ?? 0
    }

    public func compactForWatchSync() -> WorkoutExerciseLog {
        var copy = self
        copy.sets = sets.map { $0.compactForWatchSync() }
        return copy
    }
}

public extension Array where Element == WorkoutExerciseLog {
 /// Returns the next exercise ID in the same `supersetGroupID` (cycling cleanly through pairs/circuits),
 /// or `nil` when `exerciseID` is not part of a multi-exercise superset.
    func nextSupersetPartnerExerciseID(after exerciseID: String) -> String? {
        guard let cur = first(where: { $0.exerciseID == exerciseID }),
              let groupID = cur.supersetGroupID else {
            return nil
        }
        let members = filter { $0.supersetGroupID == groupID }
        guard members.count >= 2,
              let pos = members.firstIndex(where: { $0.exerciseID == exerciseID }) else {
            return nil
        }
        let next = members[(pos + 1) % members.count]
        return next.exerciseID == exerciseID ? nil : next.exerciseID
    }
}

public struct WorkoutSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var gymProfileID: UUID?
    public var exercises: [WorkoutExerciseLog]
    public var averageHeartRateBPM: Double?
    public var activeCalories: Double?
    public var sourceWearable: String?
    public var notes: String?
    public var perceivedExertion: Int?
    public var heartRateZones: HeartRateZones?
    public var photoFilenames: [String]
    public var reportedTotalVolumeKg: Double?
    public var healthKitUUID: UUID?
    public var workoutCategory: WorkoutCategory?

    public init(
        id: UUID = UUID(),
        title: String,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        gymProfileID: UUID? = nil,
        exercises: [WorkoutExerciseLog] = [],
        averageHeartRateBPM: Double? = nil,
        activeCalories: Double? = nil,
        sourceWearable: String? = nil,
        notes: String? = nil,
        perceivedExertion: Int? = nil,
        heartRateZones: HeartRateZones? = nil,
        photoFilenames: [String] = [],
        reportedTotalVolumeKg: Double? = nil,
        healthKitUUID: UUID? = nil,
        workoutCategory: WorkoutCategory? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.gymProfileID = gymProfileID
        self.exercises = exercises
        self.averageHeartRateBPM = averageHeartRateBPM
        self.activeCalories = activeCalories
        self.sourceWearable = sourceWearable
        self.notes = notes
        self.perceivedExertion = perceivedExertion
        self.heartRateZones = heartRateZones
        self.photoFilenames = photoFilenames
        self.reportedTotalVolumeKg = reportedTotalVolumeKg
        self.healthKitUUID = healthKitUUID
        self.workoutCategory = workoutCategory
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, startedAt, endedAt, gymProfileID, exercises, averageHeartRateBPM, activeCalories, sourceWearable, notes, perceivedExertion, heartRateZones, photoFilenames, reportedTotalVolumeKg, healthKitUUID, workoutCategory
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try c.decode(String.self, forKey: .title)
        self.startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        self.endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        self.gymProfileID = try c.decodeIfPresent(UUID.self, forKey: .gymProfileID)
        self.exercises = try c.decodeIfPresent([WorkoutExerciseLog].self, forKey: .exercises) ?? []
        self.averageHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .averageHeartRateBPM)
        self.activeCalories = try c.decodeIfPresent(Double.self, forKey: .activeCalories)
        self.sourceWearable = try c.decodeIfPresent(String.self, forKey: .sourceWearable)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.perceivedExertion = try c.decodeIfPresent(Int.self, forKey: .perceivedExertion)
        self.heartRateZones = try c.decodeIfPresent(HeartRateZones.self, forKey: .heartRateZones)
        self.photoFilenames = try c.decodeIfPresent([String].self, forKey: .photoFilenames) ?? []
        self.reportedTotalVolumeKg = try c.decodeIfPresent(Double.self, forKey: .reportedTotalVolumeKg)
        self.healthKitUUID = try c.decodeIfPresent(UUID.self, forKey: .healthKitUUID)
        self.workoutCategory = try c.decodeIfPresent(WorkoutCategory.self, forKey: .workoutCategory)
    }

    public var isCardioOnly: Bool {
        if let category = workoutCategory {
            return category == .cardio
        }
        return exercises.isEmpty || exercises.allSatisfy { ex in
            ex.sets.allSatisfy { $0.weightKg <= 0.001 && $0.reps == 0 }
        }
    }

    public var durationSeconds: TimeInterval {
        max(0, (endedAt ?? Date()).timeIntervalSince(startedAt))
    }

 /// Safely bounded completed session duration (`nil` when unclosed or invalid, capped at 12 hours).
    public var completedDurationSeconds: TimeInterval? {
        guard let end = endedAt, end > startedAt else { return nil }
        let dur = end.timeIntervalSince(startedAt)
        guard dur.isFinite, dur > 0 else { return nil }
        return min(12 * 3600, dur)
    }

    public var totalVolumeKg: Double {
        exercises.reduce(0) { $0 + $1.totalVolumeKg }
    }

    public func effectiveVolumeKg(dumbbellMode: DumbbellWeightMode, catalog: ExerciseCatalog = .shared) -> Double {
        exercises.reduce(0) { $0 + $1.effectiveVolumeKg(dumbbellMode: dumbbellMode, catalog: catalog) }
    }

 /// Effective volume across completed sets only, matching `TrainingStatsEngine` totals.
    public func completedEffectiveVolumeKg(dumbbellMode: DumbbellWeightMode, catalog: ExerciseCatalog = .shared) -> Double {
        exercises.reduce(0) { $0 + $1.completedEffectiveVolumeKg(dumbbellMode: dumbbellMode, catalog: catalog) }
    }

    public var completedSetsCount: Int {
        exercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
    }

    public var totalSets: Int {
        exercises.reduce(0) { $0 + $1.sets.count }
    }

    public var totalReps: Int {
        exercises.reduce(0) { total, ex in
            total + ex.sets.reduce(0) { $0 + $1.reps }
        }
    }

 /// Estimates active energy expenditure (kcal) using Mifflin-St Jeor BMR scaled for strength training MET.
    public static func estimateWorkoutCalories(durationSeconds: TimeInterval, profile: UserProfile, now: Date = Date()) -> Double {
        let mins = max(1.0, durationSeconds / 60.0)
        let currentYear = Calendar.current.component(.year, from: now)
        let age = Double(max(14, min(95, currentYear - profile.birthYear)))
        let bmr = 10.0 * profile.bodyWeightKg + 6.25 * profile.heightCm - 5.0 * age + 5.0
        let kcalPerMin = max(2.5, (bmr / 1440.0) * 4.5)
        return (mins * kcalPerMin).rounded()
    }
}

public struct TemplateExercise: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var exerciseID: String
    public var exerciseName: String
    public var targetSets: Int
    public var targetRepMin: Int
    public var targetRepMax: Int
    public var suggestedWeightKg: Double?
    public var restSeconds: TimeInterval

    public init(
        id: UUID = UUID(),
        exerciseID: String,
        exerciseName: String,
        targetSets: Int = 3,
        targetRepMin: Int = 8,
        targetRepMax: Int = 12,
        suggestedWeightKg: Double? = nil,
        restSeconds: TimeInterval = 90
    ) {
        self.id = id
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.targetSets = targetSets
        self.targetRepMin = targetRepMin
        self.targetRepMax = targetRepMax
        self.suggestedWeightKg = suggestedWeightKg
        self.restSeconds = restSeconds
    }
}

public struct WorkoutTemplate: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var focusSummary: String
    public var exercises: [TemplateExercise]
    public var estimatedMinutes: Int
    public var tags: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        focusSummary: String = "",
        exercises: [TemplateExercise],
        estimatedMinutes: Int = 45,
        tags: [String] = []
    ) {
        self.id = id
        self.name = name
        self.focusSummary = focusSummary
        self.exercises = exercises
        self.estimatedMinutes = estimatedMinutes
        self.tags = tags
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, focusSummary, exercises, estimatedMinutes, tags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.focusSummary = try c.decodeIfPresent(String.self, forKey: .focusSummary) ?? ""
        self.exercises = try c.decodeIfPresent([TemplateExercise].self, forKey: .exercises) ?? []
        self.estimatedMinutes = try c.decodeIfPresent(Int.self, forKey: .estimatedMinutes) ?? 45
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    }

 /// Expands a template's planned exercises into initial uncompleted `WorkoutExerciseLog` rows
 /// shared consistently between iPhone and Apple Watch.
    public func makeInitialExerciseLogs(
        weightForExercise: (TemplateExercise) -> Double = { $0.suggestedWeightKg ?? 0 },
        restSecondsForExercise: (TemplateExercise) -> TimeInterval = { $0.restSeconds > 0 ? $0.restSeconds : 90 },
        warmupSetsForExercise: (TemplateExercise, Double) -> [WorkoutSetLog] = { _, _ in [] }
    ) -> [WorkoutExerciseLog] {
        exercises.map { item in
            let weight = weightForExercise(item)
            let rest = item.restSeconds > 0 ? item.restSeconds : restSecondsForExercise(item)
            var sets = warmupSetsForExercise(item, weight)
            let workingStart = sets.count + 1
            for idx in 0..<max(1, item.targetSets) {
                sets.append(
                    WorkoutSetLog(
                        setIndex: workingStart + idx,
                        weightKg: weight,
                        reps: item.targetRepMax,
                        setType: .working,
                        restSeconds: rest,
                        detectedAutomatically: false,
                        isCompleted: false
                    )
                )
            }
            return WorkoutExerciseLog(exerciseID: item.exerciseID, exerciseName: item.exerciseName, sets: sets)
        }
    }

    public var targetSetsByExerciseID: [String: Int] {
        Dictionary(exercises.map { ($0.exerciseID, $0.targetSets) }, uniquingKeysWith: +)
    }
}
