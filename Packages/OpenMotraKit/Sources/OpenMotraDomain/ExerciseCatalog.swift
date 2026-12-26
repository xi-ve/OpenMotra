import Foundation

/// Loads and indexes the open-source OpenMotra exercise taxonomy, supporting custom user exercises
/// and fuzzy alias matching for Motra/Strong/Hevy CSV imports.
public final class ExerciseCatalog: @unchecked Sendable {
    public static let shared = ExerciseCatalog()

    private let lock = NSLock()
    private var exercisesByID: [String: ExerciseDefinition] = [:]
    private var orderedExercises: [ExerciseDefinition] = []

    public init(customExercises: [ExerciseDefinition] = []) {
        let bundled = Self.loadBundledExercises()
        for ex in bundled + customExercises {
            exercisesByID[ex.id] = ex
            orderedExercises.append(ex)
        }
    }

    private static func loadBundledExercises() -> [ExerciseDefinition] {
        guard let url = Bundle.module.url(forResource: "exercises", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ExerciseDefinition].self, from: data)
        else {
            return []
        }
        return decoded
    }

    public var allExercises: [ExerciseDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return orderedExercises
    }

    public func exercise(id: String) -> ExerciseDefinition? {
        lock.lock()
        defer { lock.unlock() }
        return exercisesByID[id]
    }

    public func registerCustomExercise(_ exercise: ExerciseDefinition) {
        lock.lock()
        defer { lock.unlock() }
        if let idx = orderedExercises.firstIndex(where: { $0.id == exercise.id }) {
            orderedExercises[idx] = exercise
        } else {
            orderedExercises.append(exercise)
        }
        exercisesByID[exercise.id] = exercise
    }

    public func removeCustomExercise(id: String) {
        lock.lock()
        defer { lock.unlock() }
        exercisesByID.removeValue(forKey: id)
        orderedExercises.removeAll { $0.id == id }
    }

 /// Searches by name, alias, muscle group, or equipment.
    public func search(query: String, muscle: MuscleGroup? = nil, equipment: EquipmentType? = nil) -> [ExerciseDefinition] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allExercises.filter { ex in
            if let m = muscle, !ex.primaryMuscles.contains(m) && !ex.secondaryMuscles.contains(m) {
                return false
            }
            if let e = equipment, ex.equipment != e {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if ex.name.lowercased().contains(trimmed) { return true }
            if ex.aliases.contains(where: { $0.lowercased().contains(trimmed) }) { return true }
            if ex.primaryMuscles.contains(where: { $0.displayName.lowercased().contains(trimmed) }) { return true }
            return false
        }
    }

 /// Resolves an imported exercise name (e.g., from a Motra CSV export) to a catalog entry.
    public func matchImportedName(_ rawName: String) -> ExerciseDefinition? {
        let normalized = Self.normalizeName(rawName)
        guard !normalized.isEmpty else { return nil }

        let all = allExercises
 // 1. Exact ID or normalized name match
        if let exact = all.first(where: { Self.normalizeName($0.name) == normalized || $0.id == normalized }) {
            return exact
        }
 // 2. Exact alias match
        if let aliasMatch = all.first(where: { ex in
            ex.aliases.contains(where: { Self.normalizeName($0) == normalized })
        }) {
            return aliasMatch
        }
 // 3. Token overlap best match (requires >= 0.72 Jaccard similarity to avoid false merges)
        let queryTokens = Set(normalized.split(separator: " ").map(String.init))
        var best: (ExerciseDefinition, Double)?
        for ex in all {
            let candidates = [ex.name] + ex.aliases
            for cand in candidates {
                let candTokens = Set(Self.normalizeName(cand).split(separator: " ").map(String.init))
                let union = queryTokens.union(candTokens)
                guard !union.isEmpty else { continue }
                let score = Double(queryTokens.intersection(candTokens).count) / Double(union.count)
                if score >= 0.72, (best == nil || score > best!.1) {
                    best = (ex, score)
                }
            }
        }
        return best?.0
    }

    public func recommendedTempo(for exercise: ExerciseDefinition) -> String {
        switch exercise.movementPattern {
        case .horizontalPush, .verticalPush, .squat, .hinge, .lunge:
            return "3:0:2:1"
        case .horizontalPull, .verticalPull, .isolationCurl, .isolationExtension, .lateralRaise:
            return "2:1:2:1"
        case .core, .carry:
            return "2:2:2:0"
        }
    }

    public func instructions(for exercise: ExerciseDefinition) -> [String] {
        let setup: String
        switch exercise.equipment {
        case .barbell, .trapBar:
            setup = "Set the bar securely at the right height, brace your core, and lock in an even grip."
        case .dumbbell, .kettlebell:
            setup = "Stand or sit tall with shoulders packed down and a firm, neutral or pronated grip."
        case .cable:
            setup = "Adjust the pulley height, step into tension before starting, and keep constant cable load."
        case .machine, .smithMachine:
            setup = "Adjust the seat and pads so the pivot aligns with your working joint before unlatching."
        case .bodyweight, .pullUpBar, .dipBars, .resistanceBand:
            setup = "Maintain full-body tension from head to toe with controlled joint alignment."
        case .ezBar:
            setup = "Take a comfortable angled grip on the EZ-bar with elbows tucked close to your torso."
        }

        let action: String
        switch exercise.movementPattern {
        case .horizontalPush:
            action = "Press smoothly away from your torso to near lockout, then lower slowly toward your mid-chest."
        case .verticalPush:
            action = "Drive overhead along a straight path without arching your lower back; control the descent."
        case .horizontalPull:
            action = "Pull through your elbows while squeezing your shoulder blades together, then stretch forward under control."
        case .verticalPull:
            action = "Draw your elbows down toward your ribcage, pause briefly at peak contraction, and return slowly."
        case .squat:
            action = "Descend with hips and knees tracking smoothly over toes while keeping your chest tall, then drive up."
        case .hinge:
            action = "Push your hips back with a neutral spine until you feel a strong stretch, then drive hips forward."
        case .lunge:
            action = "Lower straight down keeping your front knee aligned over mid-foot, then push up through the full foot."
        case .isolationCurl:
            action = "Keep your upper arms pinned and curl with strict form, pausing briefly at the top squeeze."
        case .isolationExtension:
            action = "Anchor your elbows, extend fully to contract the target muscle, and return without swinging."
        case .lateralRaise:
            action = "Sweep out smoothly with soft elbows to shoulder height, avoiding shrug or momentum."
        case .core:
            action = "Exhale firmly as you contract your abs and prevent your lower back from arching off neutral."
        case .carry:
            action = "Brace your trunk, keep shoulders level, and walk with steady, controlled steps."
        }

        let cue = exercise.isUnilateral
            ? "Complete equal repetitions on both sides and pause briefly at the bottom to match range of motion."
            : "Exhale as you lift, pause briefly at the top, and lower under steady control."

        return [setup, action, cue]
    }

    public static func slugify(_ name: String) -> String {
        let cleaned = normalizeName(name).replacingOccurrences(of: " ", with: "_")
        return cleaned.isEmpty ? "custom_exercise" : "custom_\(cleaned)"
    }

    private static func normalizeName(_ name: String) -> String {
        let lowered = name.lowercased()
        let allowed = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(allowed)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
