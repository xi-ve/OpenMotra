import Foundation

public enum TrainingSplitGoal: String, Codable, Sendable, CaseIterable, Identifiable {
    case smartAuto
    case push
    case pull
    case legs
    case upperBody
    case fullBody

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartAuto: return "Auto"
        case .push: return "Push"
        case .pull: return "Pull"
        case .legs: return "Legs"
        case .upperBody: return "Upper Body"
        case .fullBody: return "Full Body"
        }
    }

    public var targetMuscles: [MuscleGroup] {
        switch self {
        case .smartAuto: return MuscleGroup.allCases
        case .push: return [.chest, .frontDelts, .sideDelts, .triceps]
        case .pull: return [.lats, .upperBack, .rearDelts, .biceps, .forearms]
        case .legs: return [.quads, .hamstrings, .glutes, .calves, .core]
        case .upperBody: return [.chest, .lats, .upperBack, .frontDelts, .sideDelts, .biceps, .triceps]
        case .fullBody: return [.quads, .chest, .lats, .hamstrings, .frontDelts, .biceps, .triceps, .core]
        }
    }
}

public struct SmartWeightRecommendation: Sendable, Equatable {
    public let exerciseID: String
    public let recommendedWeightKg: Double
    public let targetRepMin: Int
    public let targetRepMax: Int
    public let rationale: String
    public let previousBest1RMKg: Double?

    public init(
        exerciseID: String,
        recommendedWeightKg: Double,
        targetRepMin: Int,
        targetRepMax: Int,
        rationale: String,
        previousBest1RMKg: Double?
    ) {
        self.exerciseID = exerciseID
        self.recommendedWeightKg = recommendedWeightKg
        self.targetRepMin = targetRepMin
        self.targetRepMax = targetRepMax
        self.rationale = rationale
        self.previousBest1RMKg = previousBest1RMKg
    }
}

public struct ExerciseSuggestion: Sendable, Equatable {
    public let exercise: ExerciseDefinition
    public let reason: String
    public let recommendedWeightKg: Double

    public init(exercise: ExerciseDefinition, reason: String, recommendedWeightKg: Double) {
        self.exercise = exercise
        self.reason = reason
        self.recommendedWeightKg = recommendedWeightKg
    }
}

/// 100% local, offline deterministic workout generator and progressive-overload ("Smart Weights") engine.
public enum AdaptiveWorkoutPlanner {

 /// Suggests one fresh next exercise based on currently recovered muscles and active gym equipment.
    public static func suggestNextExercise(
        excluding exerciseIDs: Set<String>,
        recovery: [MuscleGroup: MuscleRecoveryStatus],
        gym: GymProfile = .commercialGym,
        history: [WorkoutSession] = [],
        catalog: ExerciseCatalog = .shared,
        offset: Int = 0
    ) -> ExerciseSuggestion? {
        let freshMuscles = MuscleGroup.allCases
            .sorted { (recovery[$0]?.readinessPercent ?? 100) > (recovery[$1]?.readinessPercent ?? 100) }
        let available = catalog.allExercises.filter {
            gym.availableEquipment.contains($0.equipment) && !exerciseIDs.contains($0.id)
        }
        let historyIDs = Set(history.flatMap { $0.exercises.map(\.exerciseID) })

        var ranked: [ExerciseDefinition] = []
        var seen: Set<String> = []
        for muscle in freshMuscles {
            let candidates = available
                .filter { $0.primaryMuscles.contains(muscle) && !seen.contains($0.id) }
                .sorted { lhs, rhs in
                    let lScore = exerciseSelectionScore(lhs, gym: gym, historyIDs: historyIDs)
                    let rScore = exerciseSelectionScore(rhs, gym: gym, historyIDs: historyIDs)
                    if lScore != rScore { return lScore > rScore }
                    return lhs.name < rhs.name
                }
            if let pick = candidates.first {
                ranked.append(pick)
                seen.insert(pick.id)
            }
        }
        guard !ranked.isEmpty else { return nil }
        let pick = ranked[abs(offset) % ranked.count]
        let targetText = pick.primaryMuscles.prefix(2).map { $0.displayName.lowercased() }.joined(separator: " & ")
        let rec = suggestSmartWeight(for: pick, history: history, gym: gym)
        return ExerciseSuggestion(
            exercise: pick,
            reason: "Targets \(targetText)",
            recommendedWeightKg: rec.recommendedWeightKg
        )
    }

    public static func templateReadinessPercent(
        for template: WorkoutTemplate,
        recovery: [MuscleGroup: MuscleRecoveryStatus],
        catalog: ExerciseCatalog = .shared
    ) -> Int {
        var muscles: Set<MuscleGroup> = []
        for item in template.exercises {
            if let def = catalog.exercise(id: item.exerciseID) {
                muscles.formUnion(def.primaryMuscles)
            }
        }
        guard !muscles.isEmpty else { return 100 }
        let sum = muscles.reduce(0.0) { $0 + (recovery[$1]?.readinessPercent ?? 100) }
        return Int((sum / Double(muscles.count)).rounded())
    }

    public static func lastHitRelativeText(
        for template: WorkoutTemplate,
        history: [WorkoutSession],
        now: Date = Date()
    ) -> String? {
        let tplIDs = Set(template.exercises.map(\.exerciseID))
        let match = history
            .sorted { $0.startedAt > $1.startedAt }
            .first { session in
                if session.title.caseInsensitiveCompare(template.name) == .orderedSame { return true }
                guard !tplIDs.isEmpty else { return false }
                let overlap = Set(session.exercises.map(\.exerciseID)).intersection(tplIDs)
                return overlap.count >= max(1, min(2, tplIDs.count))
            }
        guard let found = match else { return nil }
        let days = max(0, Calendar.current.dateComponents([.day], from: found.startedAt, to: now).day ?? 0)
        if days == 0 { return "Last hit today" }
        if days == 1 { return "Last hit yesterday" }
        if days >= 365 {
            let years = days / 365
            return years == 1 ? "Last hit 1 year ago" : "Last hit \(years) years ago"
        }
        return "Last hit \(days) days ago"
    }

 /// Generates 3 progressive warm-up sets (50% × 10, 70% × 6, 85% × 3) snapped to the active gym.
    public static func warmupSets(
        for workingWeightKg: Double,
        exercise: ExerciseDefinition,
        gym: GymProfile = .commercialGym
    ) -> [WorkoutSetLog] {
        guard workingWeightKg > 0 else { return [] }
        let tiers: [(Double, Int)] = [(0.50, 10), (0.70, 6), (0.85, 3)]
        return tiers.enumerated().map { idx, tier in
            let snapped = gym.snapWeightKg(max(exercise.equipment == .barbell ? gym.barbellWeightKg : 2.0, workingWeightKg * tier.0), for: exercise)
            return WorkoutSetLog(
                setIndex: idx + 1,
                weightKg: snapped,
                reps: tier.1,
                setType: .warmup,
                restSeconds: 45,
                detectedAutomatically: false,
                isCompleted: false
            )
        }
    }

 /// Returns ranked same-muscle alternatives available in the active Gym Builder profile.
    public static func swapAlternatives(
        for exercise: ExerciseDefinition,
        gym: GymProfile = .commercialGym,
        catalog: ExerciseCatalog = .shared,
        limit: Int = 10
    ) -> [ExerciseDefinition] {
        let primarySet = Set(exercise.primaryMuscles)
        return catalog.allExercises
            .filter {
                $0.id != exercise.id &&
                gym.availableEquipment.contains($0.equipment) &&
                !Set($0.primaryMuscles).isDisjoint(with: primarySet)
            }
            .sorted { lhs, rhs in
                let lSamePattern = lhs.movementPattern == exercise.movementPattern ? 1 : 0
                let rSamePattern = rhs.movementPattern == exercise.movementPattern ? 1 : 0
                if lSamePattern != rSamePattern { return lSamePattern > rSamePattern }
                if lhs.supportsAutoDetect != rhs.supportsAutoDetect { return lhs.supportsAutoDetect && !rhs.supportsAutoDetect }
                return lhs.name < rhs.name
            }
            .prefix(limit)
            .map { $0 }
    }

 /// Suggests the next working weight using double progression snapped to the active Gym Builder profile.
    public static func suggestSmartWeight(
        for exercise: ExerciseDefinition,
        history: [WorkoutSession],
        gym: GymProfile = .commercialGym,
        targetRepMin: Int = 8,
        targetRepMax: Int = 12,
        progressionStyle: ProgressionStyle = .standard,
        enabled: Bool = true
    ) -> SmartWeightRecommendation {
        let sortedSessions = history.sorted { ($0.endedAt ?? $0.startedAt) > ($1.endedAt ?? $1.startedAt) }
        let matchingSessionSets: [[WorkoutSetLog]] = sortedSessions.compactMap { session in
            let completed = session.exercises
                .filter { $0.exerciseID == exercise.id }
                .flatMap(\.sets)
                .filter(\.isCompleted)
            return completed.isEmpty ? nil : completed
        }

        let best1RM = matchingSessionSets
            .flatMap { $0 }
            .map(\.estimated1RMKg)
            .max()
        let isEffectivelyBodyweight = exercise.isBodyweight || exercise.equipment == .bodyweight || exercise.equipment == .resistanceBand

        guard let lastCompletedSets = matchingSessionSets.first else {
            if isEffectivelyBodyweight {
                return SmartWeightRecommendation(
                    exerciseID: exercise.id,
                    recommendedWeightKg: 0,
                    targetRepMin: targetRepMin,
                    targetRepMax: targetRepMax,
                    rationale: "",
                    previousBest1RMKg: nil
                )
            }
            let starter = starterWeightKg(for: exercise, gym: gym)
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: starter,
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: nil
            )
        }

        let workingSets = lastCompletedSets.filter { $0.setType != .warmup && $0.reps > 0 }
        guard !workingSets.isEmpty else {
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: isEffectivelyBodyweight ? 0 : starterWeightKg(for: exercise, gym: gym),
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        }

        let lastMaxWeight = workingSets.map(\.weightKg).max() ?? 0
        if isEffectivelyBodyweight && lastMaxWeight <= 0.001 {
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: 0,
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        }

        if !enabled {
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: gym.snapWeightKg(lastMaxWeight, for: exercise),
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        }

        let avgRepsAtMaxWeight = {
            let atTop = workingSets.filter { abs($0.weightKg - lastMaxWeight) <= 0.5 }
            guard !atTop.isEmpty else { return 0.0 }
            return Double(atTop.map(\.reps).reduce(0, +)) / Double(atTop.count)
        }()

        let increment = gym.incrementKg(for: exercise)
        let repThreshold: Double
        let stepSize: Double
        switch progressionStyle {
        case .conservative:
            repThreshold = Double(targetRepMax + 1)
            stepSize = max(0.5, increment * 0.5)
        case .standard:
            repThreshold = Double(targetRepMax)
            stepSize = increment
        case .aggressive:
            repThreshold = Double(max(targetRepMin, targetRepMax - 1))
            stepSize = increment * 1.5
        }

        if avgRepsAtMaxWeight >= repThreshold {
            var bumped = gym.snapWeightKg(lastMaxWeight + stepSize, for: exercise)
            if bumped <= lastMaxWeight {
                bumped = gym.snapWeightKg(lastMaxWeight + increment, for: exercise)
            }
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: bumped,
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        } else if avgRepsAtMaxWeight < Double(max(1, targetRepMin - 2)) && lastMaxWeight > increment {
            let deload = gym.snapWeightKg(lastMaxWeight - increment, for: exercise)
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: deload,
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        } else {
            let hold = gym.snapWeightKg(lastMaxWeight, for: exercise)
            return SmartWeightRecommendation(
                exerciseID: exercise.id,
                recommendedWeightKg: hold,
                targetRepMin: targetRepMin,
                targetRepMax: targetRepMax,
                rationale: "",
                previousBest1RMKg: best1RM
            )
        }
    }

 /// Generates an adaptive local workout tailored to recovery status, Gym Builder equipment, goal, experience, and preferences.
    public static func generateWorkout(
        goal: TrainingSplitGoal = .smartAuto,
        durationMinutes: Int = 45,
        recovery: [MuscleGroup: MuscleRecoveryStatus],
        gym: GymProfile = .commercialGym,
        history: [WorkoutSession] = [],
        catalog: ExerciseCatalog = .shared,
        preferences: WorkoutPreferences = .default,
        trainingGoal: UserTrainingGoal = .hypertrophy,
        experienceLevel: UserExperienceLevel = .intermediate,
        seedOffset: Int = 0
    ) -> WorkoutTemplate {
        let chosenSplit: TrainingSplitGoal
        if goal == .smartAuto {
            let candidates: [TrainingSplitGoal] = [.push, .pull, .legs]
            chosenSplit = candidates.max { lhs, rhs in
                avgReadiness(for: lhs.targetMuscles, recovery: recovery) < avgReadiness(for: rhs.targetMuscles, recovery: recovery)
            } ?? .fullBody
        } else {
            chosenSplit = goal
        }

        let targetCount = max(3, min(8, durationMinutes / 8))
        let available = catalog.allExercises.filter { gym.availableEquipment.contains($0.equipment) }
        let historyIDs = Set(history.flatMap { $0.exercises.map(\.exerciseID) })

        let rankedMuscles = chosenSplit.targetMuscles.sorted { m1, m2 in
            (recovery[m1]?.readinessPercent ?? 100) > (recovery[m2]?.readinessPercent ?? 100)
        }

        var selected: [ExerciseDefinition] = []
        var usedPatterns: Set<MovementPattern> = []

 // Pass 1: Multi-joint compounds first across fresh target muscles
        for muscle in rankedMuscles {
            guard selected.count < targetCount else { break }
            let readiness = recovery[muscle]?.readinessPercent ?? 100
            if readiness < 35 && goal == .smartAuto { continue }

            let candidates = available
                .filter { ex in
                    ex.primaryMuscles.contains(muscle) &&
                    !selected.contains(where: { $0.id == ex.id }) &&
                    !usedPatterns.contains(ex.movementPattern)
                }
                .sorted { lhs, rhs in
                    let lScore = exerciseSelectionScore(lhs, gym: gym, historyIDs: historyIDs)
                    let rScore = exerciseSelectionScore(rhs, gym: gym, historyIDs: historyIDs)
                    if lScore != rScore { return lScore > rScore }
                    return lhs.name < rhs.name
                }
            if !candidates.isEmpty {
                let topPool = min(candidates.count, 3)
                let pick = candidates[abs(seedOffset) % topPool]
                selected.append(pick)
                usedPatterns.insert(pick.movementPattern)
            }
        }

 // Pass 2: Fill remaining slots with accessories / isolations
        if selected.count < targetCount {
            for muscle in rankedMuscles {
                guard selected.count < targetCount else { break }
                let candidates = available
                    .filter { ex in
                        ex.primaryMuscles.contains(muscle) &&
                        !selected.contains(where: { $0.id == ex.id })
                    }
                    .sorted { lhs, rhs in
                        exerciseSelectionScore(lhs, gym: gym, historyIDs: historyIDs) > exerciseSelectionScore(rhs, gym: gym, historyIDs: historyIDs)
                    }
                if !candidates.isEmpty {
                    let topPool = min(candidates.count, 3)
                    selected.append(candidates[abs(seedOffset) % topPool])
                }
            }
        }

        let templateExercises: [TemplateExercise] = selected.map { ex in
            let isCompound = ex.isCompound
            let repMin: Int
            let repMax: Int
            switch trainingGoal {
            case .strength:
                repMin = isCompound ? 4 : 6
                repMax = isCompound ? 6 : 10
            case .hypertrophy:
                repMin = isCompound ? 6 : 10
                repMax = isCompound ? 10 : 15
            case .generalFitness, .fatLoss:
                repMin = isCompound ? 10 : 12
                repMax = isCompound ? 15 : 18
            }
            let sets: Int
            switch experienceLevel {
            case .beginner: sets = isCompound ? 3 : 2
            case .intermediate: sets = isCompound ? 4 : 3
            case .advanced: sets = isCompound ? 5 : 3
            }
            let rest = TimeInterval(ex.defaultRestSeconds(preferences: preferences))
            let smart = suggestSmartWeight(
                for: ex,
                history: history,
                gym: gym,
                targetRepMin: repMin,
                targetRepMax: repMax,
                progressionStyle: preferences.progressionStyle,
                enabled: preferences.smartWeightsEnabled
            )
            let suggestedWeight: Double
            if smart.previousBest1RMKg == nil && smart.recommendedWeightKg > 0 {
                let mult: Double = experienceLevel == .beginner ? 0.8 : (experienceLevel == .advanced ? 1.2 : 1.0)
                suggestedWeight = gym.snapWeightKg(smart.recommendedWeightKg * mult, for: ex)
            } else {
                suggestedWeight = smart.recommendedWeightKg
            }
            return TemplateExercise(
                exerciseID: ex.id,
                exerciseName: ex.name,
                targetSets: sets,
                targetRepMin: repMin,
                targetRepMax: repMax,
                suggestedWeightKg: suggestedWeight,
                restSeconds: rest
            )
        }

        let focusLabel = chosenSplit == .push ? "Push Focus" :
            chosenSplit == .pull ? "Pull Focus" :
            chosenSplit == .legs ? "Lower & Core" :
            chosenSplit.displayName

        let primaryMusclesList = Array(Set(selected.flatMap(\.primaryMuscles)))
            .sorted { $0.displayName < $1.displayName }
        let muscleSummary: String
        if primaryMusclesList.count > 2 {
            muscleSummary = "\(primaryMusclesList[0].displayName), \(primaryMusclesList[1].displayName) & more"
        } else {
            muscleSummary = primaryMusclesList.map(\.displayName).joined(separator: ", ")
        }
        let equipmentList = Array(Set(selected.compactMap { ex -> String? in
            if let def = catalog.exercise(id: ex.id) { return def.equipment.displayName }
            return nil
        })).prefix(2).joined(separator: ", ")
        let summary = [muscleSummary, equipmentList].filter { !$0.isEmpty }.joined(separator: " • ")

        return WorkoutTemplate(
            name: focusLabel,
            focusSummary: summary,
            exercises: templateExercises,
            estimatedMinutes: durationMinutes
        )
    }

    private static func exerciseSelectionScore(_ ex: ExerciseDefinition, gym: GymProfile, historyIDs: Set<String>) -> Int {
        var score = 0
        let hasLoadedEquipment = !gym.availableEquipment.isDisjoint(with: [.barbell, .machine, .dumbbell, .cable, .smithMachine])
        if hasLoadedEquipment {
            switch ex.equipment {
            case .barbell, .machine: score += 30
            case .dumbbell, .cable, .smithMachine, .ezBar, .trapBar: score += 25
            case .kettlebell: score += 18
            case .pullUpBar, .dipBars: score += 10
            case .bodyweight, .resistanceBand: score += 0
            }
        }
        if historyIDs.contains(ex.id) { score += 12 }
        if ex.isCompound { score += 10 }
        score += min(3, ex.secondaryMuscles.count) * 3
        if ex.supportsAutoDetect { score += 4 }
        return score
    }

    private static func avgReadiness(for muscles: [MuscleGroup], recovery: [MuscleGroup: MuscleRecoveryStatus]) -> Double {
        guard !muscles.isEmpty else { return 100 }
        let sum = muscles.reduce(0.0) { $0 + (recovery[$1]?.readinessPercent ?? 100) }
        return sum / Double(muscles.count)
    }

    private static func starterWeightKg(for exercise: ExerciseDefinition, gym: GymProfile) -> Double {
        let base: Double
        switch exercise.equipment {
        case .barbell, .trapBar: base = max(gym.barbellWeightKg, 20.0)
        case .dumbbell, .kettlebell: base = exercise.movementPattern == .lateralRaise ? 6.0 : 12.0
        case .cable, .machine, .smithMachine: base = 25.0
        case .ezBar: base = 15.0
        case .bodyweight, .pullUpBar, .dipBars, .resistanceBand: base = 0.0
        }
        return gym.snapWeightKg(base, for: exercise)
    }
}
