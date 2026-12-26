import Foundation
import Testing
@testable import OpenMotraDomain

@Suite("HealthKit Sync Mapper & Domain Tests")
struct HealthKitSyncTests {
    @Test("HR zone bucketing with gap clamping, average BPM, and validity filter")
    func testHeartRateZonesAndValidity() throws {
        #expect(HealthHeartRateSample.isValidBPM(140))
        #expect(!HealthHeartRateSample.isValidBPM(15))
        #expect(!HealthHeartRateSample.isValidBPM(300))

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let hrSamples = [
            HealthHeartRateSample(timestamp: base, bpm: 100),                     // Z1 (10s)
            HealthHeartRateSample(timestamp: base.addingTimeInterval(10), bpm: 125), // Z2 (clamped 60s)
            HealthHeartRateSample(timestamp: base.addingTimeInterval(300), bpm: 145), // Z3 (20s)
            HealthHeartRateSample(timestamp: base.addingTimeInterval(320), bpm: 165), // Z4 (10s)
            HealthHeartRateSample(timestamp: base.addingTimeInterval(330), bpm: 185), // Z5 (trailing 15s)
            HealthHeartRateSample(timestamp: base.addingTimeInterval(340), bpm: 999), // ignored invalid
        ]
        let zones = try #require(HealthSyncMapper.computeHeartRateZones(samples: hrSamples, maxHeartRateBPM: 190))
        #expect(zones.zone1Seconds == 10)
        #expect(zones.zone2Seconds == 60)
        #expect(zones.zone3Seconds == 20)
        #expect(zones.zone4Seconds == 10)
        #expect(zones.zone5Seconds == 15)
        #expect(HeartRateZones.zoneIndex(bpm: 185, maxHeartRateBPM: 190) == 5)
    }

    @Test("Workout category classification and slugified exercise IDs")
    func testExternalWorkoutClassification() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        let strengthDTO = ExternalHealthWorkoutDTO(
            healthKitUUID: UUID(),
            activityName: "Strength Training",
            isStrength: true,
            startedAt: base,
            endedAt: base.addingTimeInterval(2400),
            activeCalories: 260
        )
        let strength = HealthSyncMapper.toWorkoutSession(strengthDTO, maxHeartRateBPM: 190)
        #expect(strength.workoutCategory == .strength)
        #expect(!strength.isCardioOnly)

        let cycleDTO = ExternalHealthWorkoutDTO(
            healthKitUUID: UUID(),
            activityName: "Cycling",
            isStrength: false,
            startedAt: base,
            endedAt: base.addingTimeInterval(1800),
            activeCalories: 310,
            distanceMeters: 9500
        )
        let cycle = HealthSyncMapper.toWorkoutSession(cycleDTO, maxHeartRateBPM: 190)
        #expect(cycle.workoutCategory == .cardio)
        #expect(cycle.isCardioOnly)
        #expect(cycle.exercises.first?.exerciseID == "custom_cycling")
    }

    @Test("Deduplication filters HK UUID, dismissed UUID, session ID, and overlap")
    func testDeduplicationWithDismissedTombstones() {
        let now = Date()
        let base = now.addingTimeInterval(-3600)
        let dismissedUUID = UUID()
        let existing = WorkoutSession(
            id: UUID(),
            title: "Existing Lift",
            startedAt: base.addingTimeInterval(60),
            endedAt: base.addingTimeInterval(1860),
            healthKitUUID: UUID()
        )
        let dupHK = WorkoutSession(id: UUID(), title: "Dup HK", startedAt: now, endedAt: now.addingTimeInterval(600), healthKitUUID: existing.healthKitUUID)
        let dupDismissed = WorkoutSession(id: UUID(), title: "Deleted External", startedAt: now.addingTimeInterval(-12000), endedAt: now.addingTimeInterval(-10000), healthKitUUID: dismissedUUID)
        let dupID = WorkoutSession(id: existing.id, title: "Dup ID", startedAt: now.addingTimeInterval(-9000), endedAt: now.addingTimeInterval(-8000))
        let dupOverlap = WorkoutSession(id: UUID(), title: "Dup Overlap", startedAt: base.addingTimeInterval(90), endedAt: base.addingTimeInterval(1900))
        let unique = WorkoutSession(id: UUID(), title: "Fresh Run", startedAt: now.addingTimeInterval(-7200), endedAt: now.addingTimeInterval(-5400), healthKitUUID: UUID())

        let deduped = HealthSyncMapper.deduplicateExternalWorkouts(
            [dupHK, dupDismissed, dupID, dupOverlap, unique, unique],
            against: [existing],
            dismissedHKUUIDs: [dismissedUUID]
        )
        #expect(deduped.count == 1)
        #expect(deduped.first?.title == "Fresh Run")
    }

    @Test("Biometrics update default UserProfile in 2026+ and preserve manual edits & custom maxHR")
    func testBiometricsApplyRules() {
        let now = Date()
        let currentYear = Calendar.current.component(.year, from: now)

 // Default profile (1995 / 190) updates birthYear, height, weight, and maxHR
        var defaultProfile = UserProfile.default
        let bio = HealthBiometricsSnapshot(bodyWeightKg: 81.5, bodyWeightDate: now, heightCm: 184, birthYear: currentYear - 35)
        let changed = HealthSyncMapper.applyBiometrics(bio, to: &defaultProfile, now: now)
        #expect(changed)
        #expect(defaultProfile.heightCm == 184)
        #expect(defaultProfile.bodyWeightKg == 81.5)
        #expect(defaultProfile.maxHeartRateBPM == 185)

 // Manual height/birthYear edits are never overwritten by HealthKit
        var manualProfile = UserProfile(bodyWeightKg: 78, heightCm: 172, birthYear: 1990, maxHeartRateBPM: 202)
        let manualChanged = HealthSyncMapper.applyBiometrics(
            HealthBiometricsSnapshot(heightCm: 190, birthYear: 1985),
            to: &manualProfile,
            now: now
        )
        #expect(!manualChanged)
        #expect(manualProfile.heightCm == 172)
        #expect(manualProfile.birthYear == 1990)
        #expect(manualProfile.maxHeartRateBPM == 202)

 // Shared height formatter
        #expect(UserProfile.formattedHeight(cm: 183, imperial: false) == "183 cm")
        #expect(UserProfile.formattedHeight(cm: 183, imperial: true) == "6'0\"")
    }

    @Test("Legacy WorkoutPreferences and WorkoutSession JSON decode backward-compatibly")
    func testLegacyDecode() throws {
        let prefs = try JSONDecoder().decode(WorkoutPreferences.self, from: Data(#"{"smartWeightsEnabled":false}"#.utf8))
        #expect(!prefs.smartWeightsEnabled)
        #expect(!prefs.hasCompletedHealthSetup)
        #expect(prefs.dismissedHealthKitUUIDs.isEmpty)
        #expect(prefs.syncHealthWorkouts)

        let session = try JSONDecoder().decode(WorkoutSession.self, from: Data(#"{"title":"Legacy"}"#.utf8))
        #expect(session.healthKitUUID == nil)
        #expect(session.workoutCategory == nil)
        #expect(session.isCardioOnly)
    }
}
