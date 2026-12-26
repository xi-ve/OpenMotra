import Foundation

/// Heart rate time-in-zone distribution imported from Motra `.xlsx` exports or live sessions.
public struct HeartRateZones: Codable, Sendable, Equatable, Hashable {
    public var zone1Seconds: TimeInterval
    public var zone2Seconds: TimeInterval
    public var zone3Seconds: TimeInterval
    public var zone4Seconds: TimeInterval
    public var zone5Seconds: TimeInterval

    public init(
        zone1Seconds: TimeInterval = 0,
        zone2Seconds: TimeInterval = 0,
        zone3Seconds: TimeInterval = 0,
        zone4Seconds: TimeInterval = 0,
        zone5Seconds: TimeInterval = 0
    ) {
        self.zone1Seconds = max(0, zone1Seconds)
        self.zone2Seconds = max(0, zone2Seconds)
        self.zone3Seconds = max(0, zone3Seconds)
        self.zone4Seconds = max(0, zone4Seconds)
        self.zone5Seconds = max(0, zone5Seconds)
    }

    public var zonesArray: [TimeInterval] {
        [zone1Seconds, zone2Seconds, zone3Seconds, zone4Seconds, zone5Seconds]
    }

    public var totalSeconds: TimeInterval {
        zone1Seconds + zone2Seconds + zone3Seconds + zone4Seconds + zone5Seconds
    }

    public var hasData: Bool {
        totalSeconds > 0
    }

    public static func zoneIndex(bpm: Double, maxHeartRateBPM: Int) -> Int {
        guard bpm > 0 else { return 1 }
        let ratio = bpm / Double(max(140, maxHeartRateBPM))
        if ratio < 0.60 { return 1 }
        if ratio < 0.70 { return 2 }
        if ratio < 0.80 { return 3 }
        if ratio < 0.90 { return 4 }
        return 5
    }

    public mutating func add(seconds: TimeInterval, bpm: Double, maxHeartRateBPM: Int) {
        guard seconds > 0, bpm > 0 else { return }
        switch Self.zoneIndex(bpm: bpm, maxHeartRateBPM: maxHeartRateBPM) {
        case 1: zone1Seconds += seconds
        case 2: zone2Seconds += seconds
        case 3: zone3Seconds += seconds
        case 4: zone4Seconds += seconds
        default: zone5Seconds += seconds
        }
    }

 /// Parses Motra duration strings like `"0s"`, `"1m 36s"`, `"31m 49s"`, `"1h 2m 10s"`, or raw seconds `"120"`.
    public static func parseDuration(_ raw: String) -> TimeInterval {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return 0 }
        if let secs = Double(trimmed) { return max(0, secs) }

        var total: TimeInterval = 0
        var numberBuffer = ""
        for ch in trimmed {
            if ch.isNumber || ch == "." {
                numberBuffer.append(ch)
            } else if ch == "h", let val = Double(numberBuffer) {
                total += val * 3600
                numberBuffer = ""
            } else if ch == "m", let val = Double(numberBuffer) {
                total += val * 60
                numberBuffer = ""
            } else if ch == "s", let val = Double(numberBuffer) {
                total += val
                numberBuffer = ""
            } else if ch.isWhitespace {
                continue
            }
        }
        return max(0, total)
    }

    private static let enUSLocale = Locale(identifier: "en_US")

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0s" }
        let clamped = min(Double(Int.max / 2), max(0, seconds))
        let s = Int(clamped.rounded())
        let h = s / 3600
        let m = (s % 3600) / 60
        let rem = s % 60
        if h > 0 {
            let hoursStr = h >= 1000 ? h.formatted(.number.locale(enUSLocale)) : "\(h)"
            return "\(hoursStr)h \(m)m"
        }
        if m > 0 && rem > 0 { return "\(m)m \(rem)s" }
        if m > 0 { return "\(m)m" }
        return "\(rem)s"
    }

 /// Formats elapsed or countdown clock durations as `MM:SS`, `H:MM:SS`, or `HH:MM:SS`.
    public static func formatClock(_ seconds: TimeInterval, alwaysShowHours: Bool = false) -> String {
        guard seconds.isFinite else { return alwaysShowHours ? "00:00:00" : "00:00" }
        let clamped = min(Double(Int.max / 2), max(0, seconds))
        let total = Int(clamped)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if alwaysShowHours { return String(format: "%02d:%02d:%02d", h, m, s) }
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

public enum UserTrainingGoal: String, Codable, Sendable, CaseIterable, Identifiable {
    case hypertrophy
    case strength
    case generalFitness
    case fatLoss

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .hypertrophy: return "Build Muscle"
        case .strength: return "Gain Strength"
        case .generalFitness: return "General Fitness"
        case .fatLoss: return "Cut / Conditioning"
        }
    }
}

public enum UserExperienceLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case beginner
    case intermediate
    case advanced

    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public struct BodyWeightEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public let weightKg: Double

    public init(id: UUID = UUID(), date: Date = Date(), weightKg: Double) {
        self.id = id
        self.date = date
        self.weightKg = max(20, weightKg)
    }
}

public struct UserProfile: Codable, Sendable, Equatable {
    public var displayName: String
    public var trainingGoal: UserTrainingGoal
    public var experienceLevel: UserExperienceLevel
    public var weeklyWorkoutTarget: Int
    public var bodyWeightKg: Double
    public var heightCm: Double
    public var birthYear: Int
    public var maxHeartRateBPM: Int
    public var bodyWeightHistory: [BodyWeightEntry]

    public init(
        displayName: String = "Athlete",
        trainingGoal: UserTrainingGoal = .hypertrophy,
        experienceLevel: UserExperienceLevel = .intermediate,
        weeklyWorkoutTarget: Int = 4,
        bodyWeightKg: Double = 78.0,
        heightCm: Double = 178.0,
        birthYear: Int = 1995,
        maxHeartRateBPM: Int = 190,
        bodyWeightHistory: [BodyWeightEntry] = []
    ) {
        self.displayName = displayName
        self.trainingGoal = trainingGoal
        self.experienceLevel = experienceLevel
        self.weeklyWorkoutTarget = max(1, min(7, weeklyWorkoutTarget))
        self.bodyWeightKg = bodyWeightKg
        self.heightCm = heightCm
        self.birthYear = birthYear
        self.maxHeartRateBPM = maxHeartRateBPM
        self.bodyWeightHistory = bodyWeightHistory
    }

    public static let `default` = UserProfile()

    public static func defaultMaxHeartRate(birthYear: Int, now: Date = Date()) -> Int {
        let currentYear = Calendar.current.component(.year, from: now)
        let age = max(14, min(95, currentYear - birthYear))
        return max(140, min(220, 220 - age))
    }

    public static func formattedHeight(cm: Double, imperial: Bool) -> String {
        guard imperial else { return "\(Int(cm.rounded())) cm" }
        let totalInches = Int((cm / 2.54).rounded())
        return "\(totalInches / 12)'\(totalInches % 12)\""
    }
}

public enum ProgressionStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case conservative
    case standard
    case aggressive

    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum DumbbellWeightMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case perHand
    case combined

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .perHand: return "Per Hand (×2)"
        case .combined: return "Combined Total"
        }
    }
}

public enum DistanceUnit: String, Codable, Sendable, CaseIterable, Identifiable {
    case km
    case mi

    public var id: String { rawValue }
    public var label: String { rawValue }
}

public enum DetectionEngineMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case neuralAndMotion
    case motionOnly

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .neuralAndMotion: return "Neural + Motion"
        case .motionOnly: return "Motion Only"
        }
    }
}

public enum AppAccentColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case amber
    case blue
    case emerald
    case coral
    case bronze
    case graphite

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .amber: return "Amber"
        case .blue: return "Blue"
        case .emerald: return "Emerald"
        case .coral: return "Coral"
        case .bronze: return "Bronze"
        case .graphite: return "Graphite"
        }
    }
}

/// Complete Motra-parity local workout & coaching preferences.
public struct WorkoutPreferences: Codable, Sendable, Equatable {
    public var accentColor: AppAccentColor
    public var smartWeightsEnabled: Bool
    public var progressionStyle: ProgressionStyle
    public var autoDetectEnabled: Bool
    public var detectionEngineMode: DetectionEngineMode
    public var autoStartRestTimer: Bool
    public var compoundRestSeconds: Int
    public var isolationRestSeconds: Int
    public var restSoundAndHaptics: Bool
    public var autoWarmupSets: Bool
    public var promptPerceivedExertion: Bool
    public var keepScreenAwake: Bool
    public var dumbbellDisplayMode: DumbbellWeightMode
    public var distanceUnit: DistanceUnit
    public var availablePlatesKg: [Double]
    public var availablePlatesLbs: [Double]
    public var kinematicDemoSpeed: Double
    public var hasCompletedHealthSetup: Bool
    public var syncHealthWorkouts: Bool
    public var writeHealthWorkouts: Bool
    public var syncBodyMetricsWithHealth: Bool
    public var dismissedHealthKitUUIDs: [UUID]
    public var captureLabeledIMU: Bool
    public var headphoneMotionEnabled: Bool
    public var pocketMotionEnabled: Bool

    public init(
        accentColor: AppAccentColor = .amber,
        smartWeightsEnabled: Bool = true,
        progressionStyle: ProgressionStyle = .standard,
        autoDetectEnabled: Bool = true,
        detectionEngineMode: DetectionEngineMode = .neuralAndMotion,
        autoStartRestTimer: Bool = true,
        compoundRestSeconds: Int = 120,
        isolationRestSeconds: Int = 90,
        restSoundAndHaptics: Bool = true,
        autoWarmupSets: Bool = false,
        promptPerceivedExertion: Bool = true,
        keepScreenAwake: Bool = true,
        dumbbellDisplayMode: DumbbellWeightMode = .perHand,
        distanceUnit: DistanceUnit = .km,
        availablePlatesKg: [Double] = [25, 20, 15, 10, 5, 2.5, 1.25],
        availablePlatesLbs: [Double] = [45, 35, 25, 10, 5, 2.5],
        kinematicDemoSpeed: Double = 1.0,
        hasCompletedHealthSetup: Bool = false,
        syncHealthWorkouts: Bool = true,
        writeHealthWorkouts: Bool = true,
        syncBodyMetricsWithHealth: Bool = true,
        dismissedHealthKitUUIDs: [UUID] = [],
        captureLabeledIMU: Bool = false,
        headphoneMotionEnabled: Bool = false,
        pocketMotionEnabled: Bool = false
    ) {
        self.accentColor = accentColor
        self.smartWeightsEnabled = smartWeightsEnabled
        self.progressionStyle = progressionStyle
        self.autoDetectEnabled = autoDetectEnabled
        self.detectionEngineMode = detectionEngineMode
        self.autoStartRestTimer = autoStartRestTimer
        self.compoundRestSeconds = compoundRestSeconds
        self.isolationRestSeconds = isolationRestSeconds
        self.restSoundAndHaptics = restSoundAndHaptics
        self.autoWarmupSets = autoWarmupSets
        self.promptPerceivedExertion = promptPerceivedExertion
        self.keepScreenAwake = keepScreenAwake
        self.dumbbellDisplayMode = dumbbellDisplayMode
        self.distanceUnit = distanceUnit
        self.availablePlatesKg = availablePlatesKg
        self.availablePlatesLbs = availablePlatesLbs
        self.kinematicDemoSpeed = kinematicDemoSpeed
        self.hasCompletedHealthSetup = hasCompletedHealthSetup
        self.syncHealthWorkouts = syncHealthWorkouts
        self.writeHealthWorkouts = writeHealthWorkouts
        self.syncBodyMetricsWithHealth = syncBodyMetricsWithHealth
        self.dismissedHealthKitUUIDs = dismissedHealthKitUUIDs
        self.captureLabeledIMU = captureLabeledIMU
        self.headphoneMotionEnabled = headphoneMotionEnabled
        self.pocketMotionEnabled = pocketMotionEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case accentColor
        case smartWeightsEnabled, progressionStyle, autoDetectEnabled, detectionEngineMode, autoStartRestTimer
        case compoundRestSeconds, isolationRestSeconds, restSoundAndHaptics, autoWarmupSets
        case promptPerceivedExertion, keepScreenAwake, dumbbellDisplayMode, distanceUnit
        case availablePlatesKg, availablePlatesLbs, kinematicDemoSpeed
        case hasCompletedHealthSetup, syncHealthWorkouts, writeHealthWorkouts, syncBodyMetricsWithHealth, dismissedHealthKitUUIDs
        case captureLabeledIMU, headphoneMotionEnabled, pocketMotionEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WorkoutPreferences.default
        self.accentColor = try c.decodeIfPresent(AppAccentColor.self, forKey: .accentColor) ?? d.accentColor
        self.smartWeightsEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartWeightsEnabled) ?? d.smartWeightsEnabled
        self.progressionStyle = try c.decodeIfPresent(ProgressionStyle.self, forKey: .progressionStyle) ?? d.progressionStyle
        self.autoDetectEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDetectEnabled) ?? d.autoDetectEnabled
        self.detectionEngineMode = try c.decodeIfPresent(DetectionEngineMode.self, forKey: .detectionEngineMode) ?? d.detectionEngineMode
        self.autoStartRestTimer = try c.decodeIfPresent(Bool.self, forKey: .autoStartRestTimer) ?? d.autoStartRestTimer
        self.compoundRestSeconds = try c.decodeIfPresent(Int.self, forKey: .compoundRestSeconds) ?? d.compoundRestSeconds
        self.isolationRestSeconds = try c.decodeIfPresent(Int.self, forKey: .isolationRestSeconds) ?? d.isolationRestSeconds
        self.restSoundAndHaptics = try c.decodeIfPresent(Bool.self, forKey: .restSoundAndHaptics) ?? d.restSoundAndHaptics
        self.autoWarmupSets = try c.decodeIfPresent(Bool.self, forKey: .autoWarmupSets) ?? d.autoWarmupSets
        self.promptPerceivedExertion = try c.decodeIfPresent(Bool.self, forKey: .promptPerceivedExertion) ?? d.promptPerceivedExertion
        self.keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? d.keepScreenAwake
        self.dumbbellDisplayMode = try c.decodeIfPresent(DumbbellWeightMode.self, forKey: .dumbbellDisplayMode) ?? d.dumbbellDisplayMode
        self.distanceUnit = try c.decodeIfPresent(DistanceUnit.self, forKey: .distanceUnit) ?? d.distanceUnit
        self.availablePlatesKg = try c.decodeIfPresent([Double].self, forKey: .availablePlatesKg) ?? d.availablePlatesKg
        self.availablePlatesLbs = try c.decodeIfPresent([Double].self, forKey: .availablePlatesLbs) ?? d.availablePlatesLbs
        self.kinematicDemoSpeed = try c.decodeIfPresent(Double.self, forKey: .kinematicDemoSpeed) ?? d.kinematicDemoSpeed
        self.hasCompletedHealthSetup = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedHealthSetup) ?? d.hasCompletedHealthSetup
        self.syncHealthWorkouts = try c.decodeIfPresent(Bool.self, forKey: .syncHealthWorkouts) ?? d.syncHealthWorkouts
        self.writeHealthWorkouts = try c.decodeIfPresent(Bool.self, forKey: .writeHealthWorkouts) ?? d.writeHealthWorkouts
        self.syncBodyMetricsWithHealth = try c.decodeIfPresent(Bool.self, forKey: .syncBodyMetricsWithHealth) ?? d.syncBodyMetricsWithHealth
        self.dismissedHealthKitUUIDs = try c.decodeIfPresent([UUID].self, forKey: .dismissedHealthKitUUIDs) ?? d.dismissedHealthKitUUIDs
        self.captureLabeledIMU = try c.decodeIfPresent(Bool.self, forKey: .captureLabeledIMU) ?? d.captureLabeledIMU
        self.headphoneMotionEnabled = try c.decodeIfPresent(Bool.self, forKey: .headphoneMotionEnabled) ?? d.headphoneMotionEnabled
        self.pocketMotionEnabled = try c.decodeIfPresent(Bool.self, forKey: .pocketMotionEnabled) ?? d.pocketMotionEnabled
    }

    public static let `default` = WorkoutPreferences()
}
