import Foundation
import Testing
@testable import OpenMotraDomain

@Suite("7D & 6-Axis Muscle Radar Tests")
struct TrainingStatsRadarTests {

    @Test("TrainingStatsEngine 7D range and 6-axis MuscleRadarBucket aggregation")
    func testSevenDayAndRadarBuckets() throws {
        let catalog = ExerciseCatalog.shared
        let now = Date()
        let recent = WorkoutSession(
            title: "Upper Push",
            startedAt: now.addingTimeInterval(-2 * 86400),
            endedAt: now.addingTimeInterval(-2 * 86400 + 3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 80, reps: 10, setType: .working, isCompleted: true),
                        WorkoutSetLog(setIndex: 2, weightKg: 80, reps: 8, setType: .working, isCompleted: true)
                    ]
                ),
                WorkoutExerciseLog(
                    exerciseID: "barbell_back_squat",
                    exerciseName: "Barbell Back Squat",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 100, reps: 5, setType: .working, isCompleted: true)
                    ]
                )
            ]
        )
        let old = WorkoutSession(
            title: "Old Back Day",
            startedAt: now.addingTimeInterval(-25 * 86400),
            endedAt: now.addingTimeInterval(-25 * 86400 + 3600),
            exercises: [
                WorkoutExerciseLog(
                    exerciseID: "lat_pulldown",
                    exerciseName: "Lat Pulldown",
                    sets: [
                        WorkoutSetLog(setIndex: 1, weightKg: 60, reps: 12, setType: .working, isCompleted: true)
                    ]
                )
            ]
        )

        let stats7D = TrainingStatsEngine.compute(
            sessions: [recent, old],
            range: .sevenDays,
            dumbbellMode: .perHand,
            catalog: catalog,
            now: now
        )
        #expect(stats7D.totalWorkouts == 1)
        #expect(stats7D.volumeTrendGranularity == .daily)
        #expect(stats7D.muscleRadar.count == 6)

        let chest = try #require(stats7D.muscleRadar.first(where: { $0.axis == .chest }))
        let legs = try #require(stats7D.muscleRadar.first(where: { $0.axis == .legs }))
        let back = try #require(stats7D.muscleRadar.first(where: { $0.axis == .back }))
        #expect(chest.sets == 2)
        #expect(chest.reps == 18)
        #expect(abs(chest.volumeKg - 1440) < 0.01)
        #expect(legs.sets == 1)
        #expect(back.sets == 0)

        let statsAll = TrainingStatsEngine.compute(
            sessions: [recent, old],
            range: .allTime,
            dumbbellMode: .perHand,
            catalog: catalog,
            now: now
        )
        #expect(statsAll.allExerciseStats.count == 3)
        let backAll = try #require(statsAll.muscleRadar.first(where: { $0.axis == .back }))
        #expect(backAll.sets == 1)
    }
}
