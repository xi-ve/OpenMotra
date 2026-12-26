import Foundation

public enum ExternalCSVFormat: String, Sendable, Equatable {
    case hevy
    case strong
    case generic
}

/// Dedicated, finite-validated parsers for Hevy CSV and Strong CSV exports (including European
/// semicolon-delimited exports with decimal commas), sharing RFC-4180 parsing and exercise resolution
/// with `MotraCSVImporter`.
public enum ExternalWorkoutCSVImporter {

    private static let cachedDateFormats: [String] = [
        "d MMM yyyy, HH:mm",
        "dd MMM yyyy, HH:mm",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "MM/dd/yyyy HH:mm:ss",
        "dd/MM/yyyy HH:mm:ss",
    ]

    public static func detectFormat(csvText: String) -> ExternalCSVFormat {
        let trimmed = csvText.hasPrefix("\u{FEFF}") ? String(csvText.dropFirst()) : csvText
        guard let firstLine = trimmed.split(whereSeparator: \.isNewline).first else { return .generic }
        let low = firstLine.lowercased()
        if low.contains("exercise_title") && low.contains("start_time") {
            return .hevy
        }
        let isOpenMotraOrMotra = low.contains("auto detected") || low.contains("auto_detected") || low.contains("set type")
        if !isOpenMotraOrMotra
            && ((low.contains("workout name") && low.contains("set order") && (low.contains("duration") || low.contains("workout notes") || low.contains("seconds")))
                || (low.contains("exercise name") && low.contains("workout notes"))) {
            return .strong
        }
        return .generic
    }

    public static func importHevyCSV(
        _ csvText: String,
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared
    ) -> MotraImportSummary {
        let delimiter = detectDelimiter(csvText)
        let rows = MotraCSVImporter.parseRFC4180(csvText, delimiter: delimiter)
        guard rows.count >= 2 else {
            return MotraImportSummary(sessions: [], totalRowsParsed: 0, matchedExerciseCount: 0, customExerciseNames: [], warnings: ["Hevy CSV has no rows."])
        }
        let headers = normalizedHeaders(rows[0])
        let cols = (
            title: exactColumn(["title"], in: headers),
            start: exactColumn(["start_time"], in: headers),
            end: exactColumn(["end_time"], in: headers),
            desc: exactColumn(["description"], in: headers),
            ex: exactColumn(["exercise_title"], in: headers),
            superset: exactColumn(["superset_id"], in: headers),
            exNotes: exactColumn(["exercise_notes"], in: headers),
            setIdx: exactColumn(["set_index"], in: headers),
            setType: exactColumn(["set_type"], in: headers),
            weightKg: exactColumn(["weight_kg"], in: headers),
            weightLbs: exactColumn(["weight_lbs"], in: headers),
            reps: exactColumn(["reps"], in: headers),
            distKm: exactColumn(["distance_km"], in: headers),
            distMi: exactColumn(["distance_miles"], in: headers),
            dur: exactColumn(["duration_seconds"], in: headers),
            rpe: exactColumn(["rpe"], in: headers)
        )
        guard let exIdx = cols.ex else {
            return MotraImportSummary(sessions: [], totalRowsParsed: 0, matchedExerciseCount: 0, customExerciseNames: [], warnings: ["Missing Hevy exercise_title column."])
        }

        let dateParser = CachedDateParser()
        var acc = SessionAccumulator()
        var supersetUUIDMap: [String: UUID] = [:]

        for row in rows.dropFirst() {
            let rawEx = cell(exIdx, row)
            guard !rawEx.isEmpty else { continue }
            acc.parsedRows += 1

            let title = cols.title.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Hevy Workout"
            let startRaw = cols.start.map { cell($0, row) } ?? ""
            let endRaw = cols.end.map { cell($0, row) } ?? ""
            let startedAt = dateParser.parse(startRaw) ?? Date()
            let endedAt = max(startedAt, dateParser.parse(endRaw) ?? startedAt.addingTimeInterval(45 * 60))
            let desc = cols.desc.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 }

            let weightKg: Double
            if let col = cols.weightKg, let val = parseFiniteDouble(cell(col, row)) {
                weightKg = clamp(val, min: 0, max: 2_000)
            } else if let col = cols.weightLbs, let val = parseFiniteDouble(cell(col, row)) {
                weightKg = clamp(WeightUnit.lbs.toKilograms(val), min: 0, max: 2_000)
            } else {
                weightKg = 0
            }

            let reps = cols.reps.map { parseClampedReps(cell($0, row)) } ?? 0
            let durSec = cols.dur.flatMap { parseFiniteDouble(cell($0, row)) }.flatMap { $0 > 0 ? clamp($0, min: 0, max: 86_400) : nil }
            let distMeters: Double? = {
                if let col = cols.distKm, let km = parseFiniteDouble(cell(col, row)), km > 0 {
                    return clamp(km * 1000.0, min: 0, max: 1_000_000)
                }
                if let col = cols.distMi, let mi = parseFiniteDouble(cell(col, row)), mi > 0 {
                    return clamp(mi * 1609.344, min: 0, max: 1_000_000)
                }
                return nil
            }()
            let rpe = cols.rpe.flatMap { parseFiniteDouble(cell($0, row)) }.map { clamp($0, min: 0, max: 10) }
            let exNote = cols.exNotes.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 }

            let rawSetType = cols.setType.map { cell($0, row).lowercased() } ?? ""
            let setType: SetType = rawSetType.contains("warm") ? .warmup
                : (rawSetType.contains("drop") ? .dropset
                : (rawSetType.contains("fail") ? .failure : .working))

            var supersetUUID: UUID?
            if let ssCol = cols.superset {
                let ssRaw = cell(ssCol, row)
                if !ssRaw.isEmpty {
                    let ssKey = "\(startRaw)|\(ssRaw)"
                    if let existing = supersetUUIDMap[ssKey] {
                        supersetUUID = existing
                    } else {
                        let created = UUID()
                        supersetUUIDMap[ssKey] = created
                        supersetUUID = created
                    }
                }
            }

            let explicitIdx = cols.setIdx.flatMap { Int(cell($0, row)) }.map { max(1, min(200, $0 + 1)) }
            let resolved = MotraCSVImporter.resolveOrRegisterExercise(
                rawName: rawEx,
                catalog: catalog,
                matched: &acc.matchedNames,
                custom: &acc.customNames
            )
            acc.append(
                sessionKey: "\(title)|\(startRaw)",
                title: title,
                startedAt: startedAt,
                endedAt: endedAt,
                sourceLabel: "Imported (Hevy CSV)",
                sessionNote: desc,
                exerciseID: resolved.id,
                exerciseName: resolved.name,
                exerciseNote: exNote,
                supersetGroupID: supersetUUID,
                explicitSetIndex: explicitIdx,
                weightKg: weightKg,
                reps: reps,
                setType: setType,
                rpe: rpe,
                setNote: exNote,
                durationSeconds: durSec,
                distanceMeters: distMeters
            )
        }
        return acc.finalize()
    }

    public static func importStrongCSV(
        _ csvText: String,
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared
    ) -> MotraImportSummary {
 // Parse directly with detected delimiter (',' or ';') so European decimal commas ("82,5") are preserved intact!
        let delimiter = detectDelimiter(csvText)
        let rows = MotraCSVImporter.parseRFC4180(csvText, delimiter: delimiter)
        guard rows.count >= 2 else {
            return MotraImportSummary(sessions: [], totalRowsParsed: 0, matchedExerciseCount: 0, customExerciseNames: [], warnings: ["Strong CSV has no rows."])
        }
        let headers = normalizedHeaders(rows[0])

        let dateCol = exactColumn(["date"], in: headers)
        let titleCol = exactColumn(["workout name"], in: headers)
        let durationCol = exactColumn(["duration", "workout duration"], in: headers)
        let exCol = exactColumn(["exercise name"], in: headers)
        let setOrderCol = exactColumn(["set order"], in: headers)
        let weightCol = exactOrPartialColumn(["weight", "weight (kg)", "weight (lbs)"], in: headers)
        let repsCol = exactColumn(["reps"], in: headers)
        let distCol = exactOrPartialColumn(["distance"], in: headers)
        let secCol = exactColumn(["seconds"], in: headers)
 // Exact match on "notes" so missing "notes" never falls back onto "workout notes"
        let notesCol = exactColumn(["notes", "set notes", "exercise notes"], in: headers)
        let workoutNotesCol = exactColumn(["workout notes"], in: headers)
        let rpeCol = exactColumn(["rpe"], in: headers)

        guard let exIdx = exCol else {
            return MotraImportSummary(sessions: [], totalRowsParsed: 0, matchedExerciseCount: 0, customExerciseNames: [], warnings: ["Missing Strong Exercise Name column."])
        }

        let weightUnit: WeightUnit
        if let wIdx = weightCol, headers[wIdx].contains("lb") {
            weightUnit = .lbs
        } else if let wIdx = weightCol, headers[wIdx].contains("kg") {
            weightUnit = .kg
        } else {
            weightUnit = defaultUnit
        }

        let distMultiplierMeters: Double = {
            guard let dIdx = distCol else { return 1.0 }
            let h = headers[dIdx]
            if h.contains("mi") { return 1609.344 }
            if h.contains("km") { return 1000.0 }
            return 1.0
        }()

        let dateParser = CachedDateParser()
        var acc = SessionAccumulator()

        for row in rows.dropFirst() {
            let rawEx = cell(exIdx, row)
            guard !rawEx.isEmpty else { continue }
            let rawOrder = setOrderCol.map { cell($0, row).uppercased() } ?? ""
            if rawOrder.contains("REST") { continue }
            acc.parsedRows += 1

            let dateRaw = dateCol.map { cell($0, row) } ?? ""
            let title = titleCol.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Strong Workout"
            let startedAt = dateParser.parse(dateRaw) ?? Date()
            let durSec = durationCol.map { clamp(HeartRateZones.parseDuration(cell($0, row)), min: 0, max: 86_400) } ?? 0
            let endedAt = durSec > 0 ? startedAt.addingTimeInterval(durSec) : startedAt.addingTimeInterval(45 * 60)
            let wNotes = workoutNotesCol.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 }

            let setType: SetType = rawOrder == "W" ? .warmup
                : (rawOrder == "D" ? .dropset : (rawOrder == "F" ? .failure : .working))

            let rawWeight = weightCol.flatMap { parseFiniteDouble(cell($0, row)) } ?? 0
            let weightKg = clamp(weightUnit.toKilograms(rawWeight), min: 0, max: 2_000)
            let reps = repsCol.map { parseClampedReps(cell($0, row)) } ?? 0
            let setSec = secCol.flatMap { parseFiniteDouble(cell($0, row)) }.flatMap { $0 > 0 ? clamp($0, min: 0, max: 86_400) : nil }
            let distM = distCol.flatMap { parseFiniteDouble(cell($0, row)) }.flatMap { $0 > 0 ? clamp($0 * distMultiplierMeters, min: 0, max: 1_000_000) : nil }
            let rpe = rpeCol.flatMap { parseFiniteDouble(cell($0, row)) }.map { clamp($0, min: 0, max: 10) }
            let note = notesCol.map { cell($0, row) }.flatMap { $0.isEmpty ? nil : $0 }

            let resolved = MotraCSVImporter.resolveOrRegisterExercise(
                rawName: rawEx,
                catalog: catalog,
                matched: &acc.matchedNames,
                custom: &acc.customNames
            )
            acc.append(
                sessionKey: "\(dateRaw)|\(title)",
                title: title,
                startedAt: startedAt,
                endedAt: endedAt,
                sourceLabel: "Imported (Strong CSV)",
                sessionNote: wNotes,
                exerciseID: resolved.id,
                exerciseName: resolved.name,
                exerciseNote: nil,
                supersetGroupID: nil,
                explicitSetIndex: nil,
                weightKg: weightKg,
                reps: reps,
                setType: setType,
                rpe: rpe,
                setNote: note,
                durationSeconds: setSec,
                distanceMeters: distM
            )
        }
        return acc.finalize()
    }

 // MARK: - Shared Private Helpers

    private struct SessionAccumulator {
        var order: [String] = []
        var sessionsMap: [String: WorkoutSession] = [:]
        var matchedNames: Set<String> = []
        var customNames: Set<String> = []
        var parsedRows: Int = 0

        mutating func append(
            sessionKey: String,
            title: String,
            startedAt: Date,
            endedAt: Date,
            sourceLabel: String,
            sessionNote: String?,
            exerciseID: String,
            exerciseName: String,
            exerciseNote: String?,
            supersetGroupID: UUID?,
            explicitSetIndex: Int?,
            weightKg: Double,
            reps: Int,
            setType: SetType,
            rpe: Double?,
            setNote: String?,
            durationSeconds: TimeInterval?,
            distanceMeters: Double?
        ) {
            if sessionsMap[sessionKey] == nil {
                order.append(sessionKey)
                sessionsMap[sessionKey] = WorkoutSession(
                    title: title,
                    startedAt: startedAt,
                    endedAt: max(startedAt, endedAt),
                    sourceWearable: sourceLabel,
                    notes: sessionNote
                )
            }
            var session = sessionsMap[sessionKey]!
            if let exPos = session.exercises.firstIndex(where: { $0.exerciseID == exerciseID }) {
                let nextIdx = explicitSetIndex ?? (session.exercises[exPos].sets.count + 1)
                session.exercises[exPos].sets.append(
                    WorkoutSetLog(
                        setIndex: nextIdx,
                        weightKg: weightKg,
                        reps: reps,
                        setType: setType,
                        rpe: rpe,
                        notes: setNote,
                        completedAt: startedAt,
                        isCompleted: true,
                        durationSeconds: durationSeconds,
                        distanceMeters: distanceMeters
                    )
                )
                if session.exercises[exPos].supersetGroupID == nil {
                    session.exercises[exPos].supersetGroupID = supersetGroupID
                }
            } else {
                session.exercises.append(
                    WorkoutExerciseLog(
                        exerciseID: exerciseID,
                        exerciseName: exerciseName,
                        sets: [
                            WorkoutSetLog(
                                setIndex: explicitSetIndex ?? 1,
                                weightKg: weightKg,
                                reps: reps,
                                setType: setType,
                                rpe: rpe,
                                notes: setNote,
                                completedAt: startedAt,
                                isCompleted: true,
                                durationSeconds: durationSeconds,
                                distanceMeters: distanceMeters
                            )
                        ],
                        notes: exerciseNote,
                        supersetGroupID: supersetGroupID
                    )
                )
            }
            sessionsMap[sessionKey] = session
        }

        func finalize() -> MotraImportSummary {
            let sessions = order.compactMap { sessionsMap[$0] }.sorted { $0.startedAt > $1.startedAt }
            return MotraImportSummary(
                sessions: sessions,
                totalRowsParsed: parsedRows,
                matchedExerciseCount: matchedNames.count,
                customExerciseNames: Array(customNames).sorted(),
                warnings: []
            )
        }
    }

    private final class CachedDateParser {
        private let formatters: [DateFormatter]
        private let iso = ISO8601DateFormatter()

        init() {
            self.formatters = ExternalWorkoutCSVImporter.cachedDateFormats.map { fmt in
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = fmt
                return df
            }
        }

        func parse(_ raw: String) -> Date? {
            guard !raw.isEmpty else { return nil }
            for df in formatters {
                if let d = df.date(from: raw) { return d }
            }
            return iso.date(from: raw)
        }
    }

    private static func detectDelimiter(_ csvText: String) -> Character {
        let trimmed = csvText.hasPrefix("\u{FEFF}") ? String(csvText.dropFirst()) : csvText
        guard let firstLine = trimmed.split(whereSeparator: \.isNewline).first else { return "," }
        let semicolons = firstLine.filter { $0 == ";" }.count
        let commas = firstLine.filter { $0 == "," }.count
        return (semicolons >= 3 && semicolons > commas) ? ";" : ","
    }

    private static func normalizedHeaders(_ rawRow: [String]) -> [String] {
        rawRow.map {
            let s = $0.hasPrefix("\u{FEFF}") ? String($0.dropFirst()) : $0
            return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private static func exactColumn(_ names: [String], in headers: [String]) -> Int? {
        for n in names { if let i = headers.firstIndex(of: n) { return i } }
        return nil
    }

    private static func exactOrPartialColumn(_ names: [String], in headers: [String]) -> Int? {
        if let exact = exactColumn(names, in: headers) { return exact }
        for n in names { if let i = headers.firstIndex(where: { $0.contains(n) }) { return i } }
        return nil
    }

    private static func cell(_ index: Int, _ row: [String]) -> String {
        guard index >= 0, index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseFiniteDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private static func parseClampedReps(_ raw: String) -> Int {
        guard let val = parseFiniteDouble(raw) else { return 0 }
        let bounded = clamp(val, min: 0, max: 10_000)
        return Int(bounded.rounded())
    }

    private static func clamp(_ v: Double, min lo: Double, max hi: Double) -> Double {
        guard v.isFinite else { return lo }
        return Swift.min(hi, Swift.max(lo, v))
    }
}
