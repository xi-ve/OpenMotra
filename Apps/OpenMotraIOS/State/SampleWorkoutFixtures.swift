import Foundation
import OpenMotraDomain

enum SampleWorkoutFixtures {
    static func defaultTemplates() -> [WorkoutTemplate] {
        [
            WorkoutTemplate(
                name: "Push Foundations",
                focusSummary: "Chest, Shoulders & Triceps",
                exercises: [
                    TemplateExercise(exerciseID: "barbell_bench_press", exerciseName: "Barbell Bench Press", targetSets: 4, targetRepMin: 6, targetRepMax: 10, suggestedWeightKg: 70),
                    TemplateExercise(exerciseID: "machine_chest_press", exerciseName: "Machine Chest Press", targetSets: 3, targetRepMin: 10, targetRepMax: 12, suggestedWeightKg: 60),
                    TemplateExercise(exerciseID: "lateral_raise", exerciseName: "Dumbbell Lateral Raise", targetSets: 3, targetRepMin: 12, targetRepMax: 15, suggestedWeightKg: 8),
                    TemplateExercise(exerciseID: "tricep_pushdown", exerciseName: "Cable Tricep Pushdown", targetSets: 3, targetRepMin: 10, targetRepMax: 14, suggestedWeightKg: 25),
                ],
                estimatedMinutes: 45
            ),
            WorkoutTemplate(
                name: "Pull Foundations",
                focusSummary: "Lats, Upper Back & Biceps",
                exercises: [
                    TemplateExercise(exerciseID: "barbell_row", exerciseName: "Barbell Bent-Over Row", targetSets: 4, targetRepMin: 6, targetRepMax: 10, suggestedWeightKg: 65),
                    TemplateExercise(exerciseID: "lat_pulldown", exerciseName: "Lat Pulldown", targetSets: 3, targetRepMin: 8, targetRepMax: 12, suggestedWeightKg: 50),
                    TemplateExercise(exerciseID: "chest_supported_row", exerciseName: "Chest-Supported Machine Row", targetSets: 3, targetRepMin: 10, targetRepMax: 12, suggestedWeightKg: 45),
                    TemplateExercise(exerciseID: "dumbbell_bicep_curl", exerciseName: "Dumbbell Bicep Curl", targetSets: 3, targetRepMin: 10, targetRepMax: 14, suggestedWeightKg: 12),
                ],
                estimatedMinutes: 45
            ),
            WorkoutTemplate(
                name: "Lower Strength",
                focusSummary: "Quads, Hamstrings & Glutes",
                exercises: [
                    TemplateExercise(exerciseID: "barbell_back_squat", exerciseName: "Barbell Back Squat", targetSets: 4, targetRepMin: 5, targetRepMax: 8, suggestedWeightKg: 85),
                    TemplateExercise(exerciseID: "hack_squat", exerciseName: "Hack Squat Machine", targetSets: 3, targetRepMin: 8, targetRepMax: 12, suggestedWeightKg: 90),
                    TemplateExercise(exerciseID: "romanian_deadlift", exerciseName: "Romanian Deadlift (RDL)", targetSets: 3, targetRepMin: 8, targetRepMax: 12, suggestedWeightKg: 75),
                    TemplateExercise(exerciseID: "hanging_leg_raise", exerciseName: "Hanging Leg Raise", targetSets: 3, targetRepMin: 10, targetRepMax: 15, suggestedWeightKg: 0),
                ],
                estimatedMinutes: 50
            ),
        ]
    }

    #if DEBUG
    static func sampleHistory(gymID: UUID) -> [WorkoutSession] {
        let now = Date()
        let day: TimeInterval = 24 * 3600
        return [
            WorkoutSession(
                title: "Upper Push",
                startedAt: now.addingTimeInterval(-18 * 3600),
                endedAt: now.addingTimeInterval(-17 * 3600),
                gymProfileID: gymID,
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "barbell_bench_press",
                        exerciseName: "Barbell Bench Press",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 10, setType: .warmup, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 82.5, reps: 10, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 3, weightKg: 82.5, reps: 9, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 4, weightKg: 82.5, reps: 8, detectedAutomatically: true),
                        ]
                    ),
                    WorkoutExerciseLog(
                        exerciseID: "machine_chest_press",
                        exerciseName: "Machine Chest Press",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 70, reps: 12, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 70, reps: 11, detectedAutomatically: true),
                        ]
                    ),
                    WorkoutExerciseLog(
                        exerciseID: "lateral_raise",
                        exerciseName: "Dumbbell Lateral Raise",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 10, reps: 15, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 10, reps: 15, detectedAutomatically: true),
                        ]
                    ),
                ],
                averageHeartRateBPM: 132,
                activeCalories: 355,
                sourceWearable: "Apple Watch"
            ),
            WorkoutSession(
                title: "Lower Strength",
                startedAt: now.addingTimeInterval(-2.3 * day),
                endedAt: now.addingTimeInterval(-2.3 * day + 3800),
                gymProfileID: gymID,
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "barbell_back_squat",
                        exerciseName: "Barbell Back Squat",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 100, reps: 8, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 100, reps: 8, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 3, weightKg: 100, reps: 8, detectedAutomatically: true),
                        ]
                    ),
                    WorkoutExerciseLog(
                        exerciseID: "romanian_deadlift",
                        exerciseName: "Romanian Deadlift (RDL)",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 90, reps: 10, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 90, reps: 10, detectedAutomatically: true),
                        ]
                    ),
                ],
                averageHeartRateBPM: 141,
                activeCalories: 420,
                sourceWearable: "Apple Watch"
            ),
            WorkoutSession(
                title: "Pull Foundations",
                startedAt: now.addingTimeInterval(-7.2 * day),
                endedAt: now.addingTimeInterval(-7.2 * day + 3400),
                gymProfileID: gymID,
                exercises: [
                    WorkoutExerciseLog(
                        exerciseID: "lat_pulldown",
                        exerciseName: "Lat Pulldown",
                        sets: [
                            WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 12, detectedAutomatically: true),
                            WorkoutSetLog(setIndex: 2, weightKg: 60, reps: 11, detectedAutomatically: true),
                        ]
                    ),
                ],
                averageHeartRateBPM: 126,
                activeCalories: 310,
                sourceWearable: "Apple Watch"
            ),
        ]
    }
    #endif
}
