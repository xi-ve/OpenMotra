import Foundation

/// On-device local store for user-confirmed 50 Hz labeled IMU set CSV traces.
/// Preserves canonical exercise IDs (no `"custom_"` prefix), uses collision-proof UUID filenames,
/// caps disk retention, and performs bundling off `@MainActor`.
public final class LabeledIMUTraceStore: Sendable {
    public static let maxRetainedTraces = 200
    public let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = docs.appendingPathComponent("LabeledIMU", isDirectory: true)
        }
    }

    public func currentTraceCount() -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        return files.filter { $0.pathExtension.lowercased() == "csv" }.count
    }

 /// Saves a labeled IMU CSV trace, sanitizing the canonical exercise ID without altering it
 /// (e.g. `"barbell_bench_press"` stays `"barbell_bench_press"`) and enforcing the retention cap.
    @discardableResult
    public func saveTrace(exerciseID: String, csv: String) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let safeID = Self.sanitizeExerciseIDForFilename(exerciseID)
        let stamp = Int(Date().timeIntervalSince1970)
        let shortUUID = String(UUID().uuidString.prefix(8)).lowercased()
        let normalizedCSV = Self.ensureExerciseHeader(csv: csv, exerciseID: safeID)
        let file = directoryURL.appendingPathComponent("\(safeID)__\(stamp)_\(shortUUID).csv")
        try? normalizedCSV.write(to: file, atomically: true, encoding: .utf8)
        pruneIfNeeded(using: fm)
        return currentTraceCount()
    }

    public func exportBundleURL() throws -> URL {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        let csvFiles = files
            .filter { $0.pathExtension.lowercased() == "csv" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        struct LabeledTraceEntry: Codable {
            let filename: String
            let exerciseID: String
            let csv: String
        }

        let entries: [LabeledTraceEntry] = csvFiles.compactMap { url in
            guard let csv = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let exID = Self.extractExerciseID(fromCSV: csv, filename: url.lastPathComponent)
            return LabeledTraceEntry(filename: url.lastPathComponent, exerciseID: exID, csv: csv)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        let outURL = fm.temporaryDirectory.appendingPathComponent("OpenMotra_Labeled_IMU_Traces.json")
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    public func clearAll() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension.lowercased() == "csv" {
            try? fm.removeItem(at: f)
        }
    }

    private func pruneIfNeeded(using fm: FileManager) {
        guard let files = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let csvs = files.filter { $0.pathExtension.lowercased() == "csv" }
        guard csvs.count > Self.maxRetainedTraces else { return }
        let sorted = csvs.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for old in sorted.prefix(csvs.count - Self.maxRetainedTraces) {
            try? fm.removeItem(at: old)
        }
    }

    public static func sanitizeExerciseIDForFilename(_ exerciseID: String) -> String {
        let scalars = exerciseID.lowercased().unicodeScalars.map { sc -> Character in
            (CharacterSet.alphanumerics.contains(sc) || sc == "_") ? Character(sc) : "_"
        }
        let collapsed = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return collapsed.isEmpty ? "unlabeled" : String(collapsed.prefix(64))
    }

    private static func ensureExerciseHeader(csv: String, exerciseID: String) -> String {
        if csv.hasPrefix("# exercise_id=") {
 // Rewrite header exercise_id to the user's confirmed exerciseID (in case user swapped prediction)
            if let nl = csv.firstIndex(of: "\n") {
                let firstLine = String(csv[..<nl])
                let rest = String(csv[nl...])
                if let commaIdx = firstLine.firstIndex(of: ",") {
                    return "# exercise_id=\(exerciseID)\(firstLine[commaIdx...])\(rest)"
                }
                return "# exercise_id=\(exerciseID)\(rest)"
            }
        }
        return "# exercise_id=\(exerciseID)\n\(csv)"
    }

    private static func extractExerciseID(fromCSV csv: String, filename: String) -> String {
        if let firstLine = csv.split(whereSeparator: \.isNewline).first,
           firstLine.hasPrefix("# exercise_id=") {
            let afterPrefix = firstLine.dropFirst("# exercise_id=".count)
            let token = afterPrefix.split(separator: ",").first.map(String.init) ?? ""
            if !token.isEmpty { return token }
        }
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        if let range = stem.range(of: "__") {
            return String(stem[..<range.lowerBound])
        }
        return stem
    }
}
