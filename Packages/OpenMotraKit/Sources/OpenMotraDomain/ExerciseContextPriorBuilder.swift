import Foundation
import OpenKineticCore

/// Builds a calibrated `ExerciseContextPrior` from the athlete's active `GymProfile`,
/// historical `[WorkoutSession]` frequencies, and current session muscle-group focus.
public enum ExerciseContextPriorBuilder {
    public static func build(
        gym: GymProfile?,
        history: [WorkoutSession],
        activeWorkout: WorkoutSession?,
        catalog: ExerciseCatalog = .shared,
        priorStrength: Double = 0.35
    ) -> ExerciseContextPrior {
 // 1. Exercises supported by the active gym's available equipment.
 // When a gym has all equipment types (e.g., Commercial Gym), leave unconstrained
 // so custom/aliased IDs never receive a false missing-equipment penalty.
        var availableIDs = Set<String>()
        if let gym,
           !gym.availableEquipment.isEmpty,
           gym.availableEquipment.count < EquipmentType.allCases.count {
            for ex in catalog.allExercises where gym.availableEquipment.contains(ex.equipment) {
                availableIDs.insert(ex.id)
            }
        }

 // 2. Normalized exercise frequency from local workout history (smoothed across all sessions)
        var countsByID: [String: Int] = [:]
        var maxCount = 0
        for session in history {
            for ex in session.exercises {
                let completedSets = ex.sets.filter(\.isCompleted).count
                guard completedSets > 0 else { continue }
                let next = (countsByID[ex.exerciseID] ?? 0) + completedSets
                countsByID[ex.exerciseID] = next
                if next > maxCount { maxCount = next }
            }
        }
        var freqByID: [String: Double] = [:]
        if maxCount > 0 {
            let denom = Double(maxCount)
            for (exID, count) in countsByID {
                freqByID[exID] = min(1.0, Double(count) / denom)
            }
        }

 // 3. Session muscle-group affinity & planned exercise membership
        var affinityByID: [String: Double] = [:]
        if let active = activeWorkout, !active.exercises.isEmpty {
            var activeMuscles = Set<MuscleGroup>()
            var activeRegions = Set<BodyRegion>()
            var activeIDs = Set<String>()

            for exLog in active.exercises {
                activeIDs.insert(exLog.exerciseID)
                if let def = catalog.exercise(id: exLog.exerciseID) {
                    for m in def.primaryMuscles {
                        activeMuscles.insert(m)
                        activeRegions.insert(m.region)
                    }
                }
            }

            for ex in catalog.allExercises {
                if activeIDs.contains(ex.id) {
                    affinityByID[ex.id] = 1.0
                } else if !activeMuscles.isEmpty {
                    let sharesPrimary = ex.primaryMuscles.contains(where: { activeMuscles.contains($0) })
                    let sharesRegion = ex.primaryMuscles.contains(where: { activeRegions.contains($0.region) })
                    if sharesPrimary {
                        affinityByID[ex.id] = 0.65
                    } else if sharesRegion {
                        affinityByID[ex.id] = 0.30
                    }
                }
            }
        }

        return ExerciseContextPrior(
            availableExerciseIDs: availableIDs,
            historyFrequencyByID: freqByID,
            sessionAffinityByID: affinityByID,
            priorStrength: priorStrength
        )
    }

 /// Builds a compact gym + top-N history prior (<2 KB JSON) suitable for `WatchSyncPreferencesPayload`.
    public static func buildCompactForWatch(
        gym: GymProfile?,
        history: [WorkoutSession],
        catalog: ExerciseCatalog = .shared,
        maxHistoryEntries: Int = 40,
        priorStrength: Double = 0.35
    ) -> ExerciseContextPrior {
        let full = build(gym: gym, history: history, activeWorkout: nil, catalog: catalog, priorStrength: priorStrength)
        let topHistory = full.historyFrequencyByID
            .sorted { $0.value > $1.value }
            .prefix(maxHistoryEntries)
        return ExerciseContextPrior(
            availableExerciseIDs: full.availableExerciseIDs,
            historyFrequencyByID: Dictionary(uniqueKeysWithValues: topHistory.map { ($0.key, ($0.value * 1000).rounded() / 1000) }),
            sessionAffinityByID: [:],
            priorStrength: full.priorStrength
        )
    }
}
