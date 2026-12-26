import Foundation

public struct MotraImportSummary: Sendable, Equatable {
    public let sessions: [WorkoutSession]
    public let totalRowsParsed: Int
    public let matchedExerciseCount: Int
    public let customExerciseNames: [String]
    public let warnings: [String]

    public init(
        sessions: [WorkoutSession],
        totalRowsParsed: Int,
        matchedExerciseCount: Int,
        customExerciseNames: [String],
        warnings: [String]
    ) {
        self.sessions = sessions
        self.totalRowsParsed = totalRowsParsed
        self.matchedExerciseCount = matchedExerciseCount
        self.customExerciseNames = customExerciseNames
        self.warnings = warnings
    }
}

/// Imports workout history exported from Motra (`You -> Settings -> Export Workout data`),
/// as well as compatible Strong / Hevy / OpenMotra CSV exports, completely locally on-device.
public enum MotraCSVImporter {

    public static func importCSV(
        _ csvText: String,
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared
    ) -> MotraImportSummary {
        switch ExternalWorkoutCSVImporter.detectFormat(csvText: csvText) {
        case .hevy:
            return ExternalWorkoutCSVImporter.importHevyCSV(csvText, defaultUnit: defaultUnit, catalog: catalog)
        case .strong:
            return ExternalWorkoutCSVImporter.importStrongCSV(csvText, defaultUnit: defaultUnit, catalog: catalog)
        case .generic:
            let rows = parseRFC4180(csvText)
            return importRows(rows, defaultUnit: defaultUnit, catalog: catalog, sourceLabel: "Imported (Motra CSV)")
        }
    }

    public static func importXLSX(
        _ data: Data,
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared
    ) -> MotraImportSummary {
        do {
            let rows = try XLSXReader.readFirstSheetRows(from: data)
            if isMotraBlockFormat(rows) {
                return parseMotraBlockWorkbook(rows, defaultUnit: defaultUnit, catalog: catalog)
            }
            return importRows(rows, defaultUnit: defaultUnit, catalog: catalog, sourceLabel: "Imported (Motra XLSX)")
        } catch {
            return MotraImportSummary(
                sessions: [],
                totalRowsParsed: 0,
                matchedExerciseCount: 0,
                customExerciseNames: [],
                warnings: ["Failed to parse .xlsx file: \(error.localizedDescription)"]
            )
        }
    }

 /// Detects Motra's official multi-workout block `.xlsx` format (`Workout Start` metadata rows).
    public static func isMotraBlockFormat(_ rows: [[String]]) -> Bool {
        rows.prefix(40).contains { row in
            row.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "workout start"
        }
    }

 /// Parses Motra's official multi-workout block `.xlsx` export (strength + cardio walks + HR Zones + Effort + timed sets).
    public static func parseMotraBlockWorkbook(
        _ rows: [[String]],
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared
    ) -> MotraImportSummary {
        var sessions: [WorkoutSession] = []
        var matchedNames: Set<String> = []
        var customNames: Set<String> = []
        var totalSetRows = 0
        let warnings: [String] = []

 // Locate every block start index (title row sits immediately above "Workout Start")
        var blockStarts: [Int] = []
        for i in 0..<(rows.count - 1) {
            if let cell0 = rows[i + 1].first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               cell0 == "workout start" {
                blockStarts.append(i)
            }
        }

        for (bIdx, startRow) in blockStarts.enumerated() {
            let endRow = (bIdx + 1 < blockStarts.count) ? blockStarts[bIdx + 1] : rows.count
            let title = value(at: 0, in: rows[startRow]).isEmpty ? "Motra Workout" : value(at: 0, in: rows[startRow])

            var startedAt = Date()
            var endedAt: Date?
            var durationSeconds: TimeInterval = 0
            var burnedCalories: Double?
            var avgHR: Double?
            var sessionNote: String?
            var reportedVolumeKg: Double?
            var effortRPE: Int?
            var hrZones: HeartRateZones?
            var inZonesHeader = false
            var inSetsTable = false
            var setTypeColIdx: Int?
            var autoDetectedColIdx: Int?
            var weightUnit: WeightUnit = defaultUnit
            var exOrder: [String] = []
            var exMap: [String: WorkoutExerciseLog] = [:]

            for rIdx in (startRow + 1)..<endRow {
                let row = rows[rIdx]
                let c0 = value(at: 0, in: row)
                let c0Low = c0.lowercased()
                let c1 = value(at: 1, in: row)

                if c0.isEmpty {
                    if inSetsTable { inSetsTable = false }
                    continue
                }

                if inZonesHeader {
                    let z1 = HeartRateZones.parseDuration(value(at: 0, in: row))
                    let z2 = HeartRateZones.parseDuration(value(at: 1, in: row))
                    let z3 = HeartRateZones.parseDuration(value(at: 2, in: row))
                    let z4 = HeartRateZones.parseDuration(value(at: 3, in: row))
                    let z5 = HeartRateZones.parseDuration(value(at: 4, in: row))
                    let zones = HeartRateZones(zone1Seconds: z1, zone2Seconds: z2, zone3Seconds: z3, zone4Seconds: z4, zone5Seconds: z5)
                    if zones.hasData { hrZones = zones }
                    inZonesHeader = false
                    continue
                }

                if c0Low == "workout start" {
                    if let d = parseDate(c1) { startedAt = d }
                } else if c0Low == "workout end" {
                    endedAt = parseDate(c1)
                } else if c0Low.hasPrefix("total duration") {
                    durationSeconds = Double(c1) ?? 0
                } else if c0Low.hasPrefix("burned calories") {
                    burnedCalories = Double(c1)
                } else if c0Low.hasPrefix("total tvl") {
                    let rawVol = Double(c1) ?? 0
                    reportedVolumeKg = c0Low.contains("lb") ? WeightUnit.lbs.toKilograms(rawVol) : rawVol
                } else if c0Low == "effort" {
                    if let val = Double(c1), val > 0 { effortRPE = Int(val.rounded()) }
                } else if c0Low == "avg hr" || c0Low == "average heart rate" {
                    avgHR = Double(c1)
                } else if c0Low == "note" {
                    if !c1.isEmpty { sessionNote = c1 }
                } else if c0Low == "zone 1" {
                    inZonesHeader = true
                } else if c0Low == "all sets" || c0Low == "heart rate zones" || c0Low.hasPrefix("total sets") {
                    continue
                } else if c0Low == "exercise" && row.count >= 3 {
                    let wHeader = value(at: 1, in: row).lowercased()
                    weightUnit = wHeader.contains("lb") ? .lbs : .kg
                    if let stIdx = row.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "set type" }) {
                        setTypeColIdx = stIdx
                    }
                    if let adIdx = row.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "auto detected" }) {
                        autoDetectedColIdx = adIdx
                    }
                    inSetsTable = true
                } else if inSetsTable {
                    let rawWeight = Double(value(at: 1, in: row).replacingOccurrences(of: ",", with: ".")) ?? 0
                    let weightKg = weightUnit.toKilograms(rawWeight)
                    let reps = Int((Double(value(at: 2, in: row)) ?? 0).rounded())
                    let timeSec = Double(value(at: 3, in: row)) ?? 0
                    let distM = Double(value(at: 4, in: row)) ?? 0
                    let restSec = Double(value(at: 5, in: row)) ?? 0
                    let setEffort = Double(value(at: 6, in: row))
                    let rawMuscles = value(at: 7, in: row)
                    let note = value(at: 8, in: row)

                    let resolved = resolveOrRegisterExercise(
                        rawName: c0,
                        rawMuscles: rawMuscles,
                        catalog: catalog,
                        matched: &matchedNames,
                        custom: &customNames
                    )
                    let resolvedID = resolved.id
                    let resolvedName = resolved.name

                    let parsedSetType: SetType = setTypeColIdx.flatMap { SetType(rawValue: value(at: $0, in: row).lowercased()) } ?? .working
                    let parsedAuto: Bool = autoDetectedColIdx.map { value(at: $0, in: row).lowercased() != "false" } ?? true
                    let nextIdx = (exMap[resolvedID]?.sets.count ?? 0) + 1
                    let setLog = WorkoutSetLog(
                        setIndex: nextIdx,
                        weightKg: weightKg,
                        reps: reps,
                        setType: parsedSetType,
                        restSeconds: restSec > 0 ? restSec : nil,
                        detectedAutomatically: parsedAuto,
                        rpe: setEffort,
                        notes: note.isEmpty ? nil : note,
                        completedAt: startedAt,
                        isCompleted: true,
                        durationSeconds: timeSec > 0 ? timeSec : nil,
                        distanceMeters: distM > 0 ? distM : nil
                    )
                    if exMap[resolvedID] == nil {
                        exOrder.append(resolvedID)
                        exMap[resolvedID] = WorkoutExerciseLog(exerciseID: resolvedID, exerciseName: resolvedName, sets: [setLog])
                    } else {
                        exMap[resolvedID]?.sets.append(setLog)
                    }
                    totalSetRows += 1
                }
            }

            if endedAt == nil && durationSeconds > 0 {
                endedAt = startedAt.addingTimeInterval(durationSeconds)
            }

            let session = WorkoutSession(
                title: title,
                startedAt: startedAt,
                endedAt: endedAt,
                exercises: exOrder.compactMap { exMap[$0] },
                averageHeartRateBPM: avgHR,
                activeCalories: burnedCalories,
                sourceWearable: "Imported (Motra XLSX)",
                notes: sessionNote,
                perceivedExertion: effortRPE,
                heartRateZones: hrZones,
                reportedTotalVolumeKg: reportedVolumeKg
            )
            sessions.append(session)
        }

        return MotraImportSummary(
            sessions: sessions.sorted { $0.startedAt > $1.startedAt },
            totalRowsParsed: totalSetRows,
            matchedExerciseCount: matchedNames.count,
            customExerciseNames: Array(customNames).sorted(),
            warnings: warnings
        )
    }

    private static func parseMotraMuscles(_ raw: String) -> [MuscleGroup] {
        var result: [MuscleGroup] = []
        for token in raw.split(separator: ",") {
            switch token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "chest": result.append(.chest)
            case "lats": result.append(.lats)
            case "traps", "upperback", "back": result.append(.upperBack)
            case "shoulders", "frontdelts": result.append(.frontDelts)
            case "sidedelts": result.append(.sideDelts)
            case "reardelts": result.append(.rearDelts)
            case "biceps": result.append(.biceps)
            case "triceps": result.append(.triceps)
            case "forearms": result.append(.forearms)
            case "quads", "hipflexors": result.append(.quads)
            case "hamstrings": result.append(.hamstrings)
            case "glutes": result.append(.glutes)
            case "calves": result.append(.calves)
            case "abs", "core": result.append(.core)
            default: break
            }
        }
        return Array(Set(result))
    }

    public static func importJSON(_ data: Data) -> MotraImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sessions = try? decoder.decode([WorkoutSession].self, from: data) else {
            return MotraImportSummary(
                sessions: [],
                totalRowsParsed: 0,
                matchedExerciseCount: 0,
                customExerciseNames: [],
                warnings: ["JSON file does not match OpenMotra backup format."]
            )
        }
        let totalSets = sessions.reduce(0) { $0 + $1.totalSets }
        let uniqueEx = Set(sessions.flatMap { $0.exercises.map(\.exerciseID) })
        return MotraImportSummary(
            sessions: sessions,
            totalRowsParsed: totalSets,
            matchedExerciseCount: uniqueEx.count,
            customExerciseNames: [],
            warnings: []
        )
    }

    public static func deduplicate(
        _ incoming: [WorkoutSession],
        against existing: [WorkoutSession]
    ) -> (unique: [WorkoutSession], skippedCount: Int) {
        let isoDay = ISO8601DateFormatter()
        isoDay.formatOptions = [.withFullDate]

        func signature(_ s: WorkoutSession) -> String {
            let day = isoDay.string(from: s.startedAt)
            let durBucket = Int((s.durationSeconds / 60.0).rounded())
            return "\(day)|\(s.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(s.totalSets)|\(s.totalReps)|\(durBucket)"
        }

        var seen = Set(existing.map(signature))
        var unique: [WorkoutSession] = []
        var skipped = 0
        for s in incoming {
            let sig = signature(s)
            if seen.contains(sig) {
                skipped += 1
            } else {
                seen.insert(sig)
                unique.append(s)
            }
        }
        return (unique, skipped)
    }

    public static func importRows(
        _ rows: [[String]],
        defaultUnit: WeightUnit = .kg,
        catalog: ExerciseCatalog = .shared,
        sourceLabel: String = "Imported (Motra CSV)"
    ) -> MotraImportSummary {
        guard rows.count >= 2 else {
            return MotraImportSummary(
                sessions: [],
                totalRowsParsed: 0,
                matchedExerciseCount: 0,
                customExerciseNames: [],
                warnings: ["File contains no data rows."]
            )
        }

        let headers = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        let dateCol = columnIndex(in: headers, matching: ["date", "start_time", "start time", "workout date", "timestamp"])
        let titleCol = columnIndex(in: headers, matching: ["workout name", "workout_name", "workout", "title", "routine"])
        let exerciseCol = columnIndex(in: headers, matching: ["exercise name", "exercise_name", "exercise", "movement"])
        let setCol = columnIndex(in: headers, matching: ["set order", "set_index", "set number", "set", "set_order"])
        let weightCol = columnIndex(in: headers, matching: ["weight", "weight_kg", "weight (kg)", "weight_lbs", "weight (lbs)", "load"])
        let unitCol = columnIndex(in: headers, matching: ["weight unit", "unit", "units"])
        let repsCol = columnIndex(in: headers, matching: ["reps", "repetitions", "rep count"])
        let setTypeCol = columnIndex(in: headers, matching: ["set type", "set_type", "type"])
        let restCol = columnIndex(in: headers, matching: ["rest", "rest_seconds", "rest time"])
        let rpeCol = columnIndex(in: headers, matching: ["rpe", "effort", "perceived exertion"])
        let notesCol = columnIndex(in: headers, matching: ["notes", "workout notes", "exercise notes", "comment"])
        let autoCol = columnIndex(in: headers, matching: ["auto_detected", "auto detected", "detection", "source"])

 // Detect unit from weight header if explicitly labeled (e.g. "Weight (lbs)")
        let headerUnit: WeightUnit
        if let wIdx = weightCol, headers[wIdx].contains("lb") {
            headerUnit = .lbs
        } else if let wIdx = weightCol, headers[wIdx].contains("kg") {
            headerUnit = .kg
        } else {
            headerUnit = defaultUnit
        }

        var warnings: [String] = []
        guard let exIdx = exerciseCol else {
            return MotraImportSummary(
                sessions: [],
                totalRowsParsed: 0,
                matchedExerciseCount: 0,
                customExerciseNames: [],
                warnings: ["Could not find an 'Exercise' column in CSV headers: \(headers.joined(separator: ", "))"]
            )
        }

        struct SessionKey: Hashable {
            let dayBucket: String
            let title: String
        }

        var sessionOrder: [SessionKey] = []
        var sessionsByKey: [SessionKey: WorkoutSession] = [:]
        var matchedNames: Set<String> = []
        var customNames: Set<String> = []
        var parsedRows = 0

        for (rowOffset, cols) in rows.dropFirst().enumerated() {
            let rawExercise = value(at: exIdx, in: cols)
            guard !rawExercise.isEmpty else { continue }
            parsedRows += 1

            let rawDate = dateCol.map { value(at: $0, in: cols) } ?? ""
            let parsedDate = parseDate(rawDate) ?? Date()
            let dayBucket = ISO8601DateFormatter().string(from: parsedDate).prefix(10).description
            let title = {
                let raw = titleCol.map { value(at: $0, in: cols) } ?? ""
                return raw.isEmpty ? "Imported Motra Workout" : raw
            }()

            let key = SessionKey(dayBucket: dayBucket, title: title)
            if sessionsByKey[key] == nil {
                sessionOrder.append(key)
                sessionsByKey[key] = WorkoutSession(
                    title: title,
                    startedAt: parsedDate,
                    endedAt: parsedDate.addingTimeInterval(45 * 60),
                    sourceWearable: sourceLabel
                )
            }

            let resolved = resolveOrRegisterExercise(
                rawName: rawExercise,
                catalog: catalog,
                matched: &matchedNames,
                custom: &customNames
            )
            let resolvedID = resolved.id
            let resolvedName = resolved.name

            let unitForRow: WeightUnit
            if let uIdx = unitCol {
                let u = value(at: uIdx, in: cols).lowercased()
                unitForRow = u.contains("lb") ? .lbs : (u.contains("kg") ? .kg : headerUnit)
            } else {
                unitForRow = headerUnit
            }

            let rawWeight = weightCol.flatMap { Double(value(at: $0, in: cols).replacingOccurrences(of: ",", with: ".")) } ?? 0
            let weightKg = unitForRow.toKilograms(rawWeight)
            let reps = repsCol.flatMap { Int(Double(value(at: $0, in: cols)) ?? 0) } ?? 0
            if reps == 0 && rawWeight == 0 {
                warnings.append("Row \(rowOffset + 2): '\(rawExercise)' had 0 reps and 0 weight.")
            }

            let setTypeStr = setTypeCol.map { value(at: $0, in: cols).lowercased() } ?? ""
            let setType: SetType
            if setTypeStr.contains("warm") || setTypeStr == "w" {
                setType = .warmup
            } else if setTypeStr.contains("drop") || setTypeStr == "d" {
                setType = .dropset
            } else if setTypeStr.contains("fail") || setTypeStr == "f" {
                setType = .failure
            } else {
                setType = .working
            }

            let restSeconds = restCol.flatMap { Double(value(at: $0, in: cols)) }
            let rpeValue = rpeCol.flatMap { Double(value(at: $0, in: cols)) }
            let notes = notesCol.map { value(at: $0, in: cols) }.flatMap { $0.isEmpty ? nil : $0 }
            let autoDetected = autoCol.map {
                let v = value(at: $0, in: cols).lowercased()
                return v == "true" || v == "1" || v.contains("auto") || v.contains("watch")
            } ?? false

            var session = sessionsByKey[key]!
            if let existingExIdx = session.exercises.firstIndex(where: { $0.exerciseID == resolvedID }) {
                let nextSetIdx = setCol.flatMap { Int(value(at: $0, in: cols)) } ?? (session.exercises[existingExIdx].sets.count + 1)
                session.exercises[existingExIdx].sets.append(
                    WorkoutSetLog(
                        setIndex: nextSetIdx,
                        weightKg: weightKg,
                        reps: reps,
                        setType: setType,
                        restSeconds: restSeconds,
                        detectedAutomatically: autoDetected,
                        rpe: rpeValue,
                        notes: notes,
                        completedAt: parsedDate
                    )
                )
            } else {
                let firstSetIdx = setCol.flatMap { Int(value(at: $0, in: cols)) } ?? 1
                session.exercises.append(
                    WorkoutExerciseLog(
                        exerciseID: resolvedID,
                        exerciseName: resolvedName,
                        sets: [
                            WorkoutSetLog(
                                setIndex: firstSetIdx,
                                weightKg: weightKg,
                                reps: reps,
                                setType: setType,
                                restSeconds: restSeconds,
                                detectedAutomatically: autoDetected,
                                rpe: rpeValue,
                                notes: notes,
                                completedAt: parsedDate
                            )
                        ]
                    )
                )
            }
            sessionsByKey[key] = session
        }

        let orderedSessions = sessionOrder.compactMap { sessionsByKey[$0] }
        return MotraImportSummary(
            sessions: orderedSessions,
            totalRowsParsed: parsedRows,
            matchedExerciseCount: matchedNames.count,
            customExerciseNames: Array(customNames).sorted(),
            warnings: warnings
        )
    }

    private static func columnIndex(in headers: [String], matching aliases: [String]) -> Int? {
        for alias in aliases {
            if let exact = headers.firstIndex(of: alias) {
                return exact
            }
        }
        for alias in aliases {
            if let partial = headers.firstIndex(where: { $0.contains(alias) }) {
                return partial
            }
        }
        return nil
    }

    static func resolveOrRegisterExercise(
        rawName: String,
        rawMuscles: String = "",
        catalog: ExerciseCatalog,
        matched: inout Set<String>,
        custom: inout Set<String>
    ) -> (id: String, name: String) {
        if let match = catalog.matchImportedName(rawName) {
            matched.insert(match.name)
            return (match.id, match.name)
        }
        let id = ExerciseCatalog.slugify(rawName)
        custom.insert(rawName)
        let low = rawName.lowercased()
        let parsedMuscles = parseMotraMuscles(rawMuscles)
        let equip: EquipmentType = low.contains("machine") ? .machine
            : (low.contains("cable") ? .cable
            : (low.contains("dumbbell") ? .dumbbell
            : (low.contains("barbell") ? .barbell : .bodyweight)))
        catalog.registerCustomExercise(
            ExerciseDefinition(
                id: id,
                name: rawName,
                primaryMuscles: parsedMuscles.isEmpty ? [.core] : parsedMuscles,
                equipment: equip,
                movementPattern: .core,
                supportsAutoDetect: true
            )
        )
        return (id, rawName)
    }

    private static func value(at index: Int, in row: [String]) -> String {
        guard index >= 0, index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        if let serial = Double(raw), serial >= 30000.0 && serial <= 70000.0,
           let excelDate = XLSXReader.excelSerialToDate(serial) {
            return excelDate
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: raw) { return d }

        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
            "MM/dd/yyyy HH:mm:ss",
            "MM/dd/yyyy",
            "dd/MM/yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for fmt in formats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: raw) { return d }
        }
        return nil
    }

 /// RFC-4180 compliant CSV parser handling quoted fields, escaped quotes, UTF-8 BOM, and custom delimiters.
    public static func parseRFC4180(_ text: String, delimiter: Character = ",") -> [[String]] {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(cleaned)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(c)
                }
            } else {
                if c == "\"" {
                    inQuotes = true
                } else if c == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if c == "\r" {
 // handle CRLF
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else if c == "\n" {
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(c)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(currentRow)
            }
        }
        return rows
    }
}

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case xlsx
    case csv
    case json

    public var id: String { rawValue }
    public var label: String { rawValue.uppercased() }
}

/// Lossless local exporter (XLSX + CSV + JSON) so users permanently own their training data.
public enum OpenMotraExporter {
    public static func writeExportFile(
        sessions: [WorkoutSession],
        unit: WeightUnit = .kg,
        dumbbellMode: DumbbellWeightMode = .perHand,
        format: ExportFormat
    ) throws -> URL {
        let fm = FileManager.default
        let url: URL
        switch format {
        case .xlsx:
            let data = exportXLSX(sessions: sessions, unit: unit, dumbbellMode: dumbbellMode)
            url = fm.temporaryDirectory.appendingPathComponent("OpenMotra_Export.xlsx")
            try data.write(to: url, options: .atomic)
        case .csv:
            let text = exportCSV(sessions: sessions, unit: unit)
            url = fm.temporaryDirectory.appendingPathComponent("OpenMotra_Export.csv")
            try text.write(to: url, atomically: true, encoding: .utf8)
        case .json:
            let data = try exportJSON(sessions: sessions)
            url = fm.temporaryDirectory.appendingPathComponent("OpenMotra_Backup.json")
            try data.write(to: url, options: .atomic)
        }
        return url
    }

    public static func exportCSV(sessions: [WorkoutSession], unit: WeightUnit = .kg) -> String {
        let iso = ISO8601DateFormatter()
        var lines: [String] = [
            "Date,Workout Name,Exercise Name,Set Order,Weight (\(unit.label)),Reps,Set Type,Rest Seconds,RPE,Auto Detected,Notes"
        ]

        for session in sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            let dateStr = iso.string(from: session.startedAt)
            for ex in session.exercises {
                for set in ex.sets {
                    let weightVal = unit.fromKilograms(set.weightKg)
                    let weightStr = String(format: "%.2f", weightVal)
                    let restStr = set.restSeconds.map { String(Int($0.rounded())) } ?? ""
                    let rpeStr = (set.rpe ?? session.perceivedExertion.map(Double.init)).map { String(format: "%.1f", $0) } ?? ""
                    let cols = [
                        csvEscape(dateStr),
                        csvEscape(session.title),
                        csvEscape(ex.exerciseName),
                        "\(set.setIndex)",
                        weightStr,
                        "\(set.reps)",
                        set.setType.rawValue,
                        restStr,
                        rpeStr,
                        set.detectedAutomatically ? "true" : "false",
                        csvEscape(set.notes ?? "")
                    ]
                    lines.append(cols.joined(separator: ","))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func exportXLSX(
        sessions: [WorkoutSession],
        unit: WeightUnit = .kg,
        dumbbellMode: DumbbellWeightMode = .perHand
    ) -> Data {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var rows: [[String]] = []
        let unitLabel = unit == .kg ? "kgs" : "lbs"

        for (idx, session) in sessions.sorted(by: { $0.startedAt < $1.startedAt }).enumerated() {
            if idx > 0 { rows.append([""]) }
            rows.append([session.title])
            rows.append(["Workout Start", df.string(from: session.startedAt)])
            if let end = session.endedAt {
                rows.append(["Workout End", df.string(from: end)])
            }
            rows.append(["Total Duration (seconds)", "\(Int(session.durationSeconds.rounded()))"])
            rows.append(["Total Sets", "\(session.totalSets)"])
            rows.append(["Burned Calories", "\(Int((session.activeCalories ?? 0).rounded()))"])
            if let hr = session.averageHeartRateBPM, hr > 0 {
                rows.append(["Avg HR", "\(Int(hr.rounded()))"])
            }
            let volKg = session.effectiveVolumeKg(dumbbellMode: dumbbellMode)
            rows.append(["Total TVL (\(unitLabel))", String(format: "%.1f", unit.fromKilograms(volKg))])
            if let rpe = session.perceivedExertion {
                rows.append(["Effort", "\(rpe)"])
            }
            if let note = session.notes, !note.isEmpty {
                rows.append(["Note", note])
            }
            if let zones = session.heartRateZones, zones.hasData {
                rows.append([""])
                rows.append(["Heart Rate Zones"])
                rows.append(["Zone 1", "Zone 2", "Zone 3", "Zone 4", "Zone 5"])
                rows.append(zones.zonesArray.map { HeartRateZones.formatDuration($0) })
            }
            if !session.exercises.isEmpty {
                rows.append([""])
                rows.append(["All Sets"])
                rows.append(["Exercise", "Weight (\(unitLabel))", "Reps", "Time (seconds)", "Distance (m)", "Rest Time (seconds)", "Effort", "Primary Muscle Groups", "Note", "Set Type", "Auto Detected"])
                for ex in session.exercises {
                    let muscles = ExerciseCatalog.shared.exercise(id: ex.exerciseID)?
                        .primaryMuscles.map(\.displayName).joined(separator: ", ") ?? ""
                    for set in ex.sets {
                        rows.append([
                            ex.exerciseName,
                            String(format: "%.2f", unit.fromKilograms(set.weightKg)),
                            "\(set.reps)",
                            set.durationSeconds.map { "\(Int($0.rounded()))" } ?? "",
                            set.distanceMeters.map { String(format: "%.1f", $0) } ?? "",
                            set.restSeconds.map { "\(Int($0.rounded()))" } ?? "",
                            set.rpe.map { String(format: "%.1f", $0) } ?? "",
                            muscles,
                            set.notes ?? "",
                            set.setType.rawValue,
                            set.detectedAutomatically ? "true" : "false"
                        ])
                    }
                }
            }
        }
        return XLSXReader.createMinimalXLSX(rows: rows)
    }

    public static func exportJSON(sessions: [WorkoutSession]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(sessions)
    }

    private static func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}
