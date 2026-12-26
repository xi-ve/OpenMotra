import Foundation
import Compression

/// Zero-dependency pure-Swift `.xlsx` (OOXML SpreadsheetML) reader using `Foundation` and `Compression`.
/// Supports stored (method 0) and raw DEFLATE (method 8) ZIP entries, shared strings, inline strings,
/// formula result strings, booleans, numbers, and Excel 1900 serial dates.
public enum XLSXReader {
    public enum XLSXError: Error, LocalizedError {
        case invalidArchive
        case missingWorksheet
        case unsupportedCompression(UInt16)
        case decompressionFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: return "Not a valid .xlsx (ZIP) archive."
            case .missingWorksheet: return "No worksheet XML found inside .xlsx archive."
            case .unsupportedCompression(let method): return "Unsupported ZIP compression method: \(method)."
            case .decompressionFailed(let name): return "Failed to decompress entry '\(name)'."
            }
        }
    }

 /// Reads the first worksheet (`xl/worksheets/sheet1.xml`, or first `sheet*.xml`) into rectangular row arrays.
    public static func readFirstSheetRows(from data: Data) throws -> [[String]] {
        let entries = try extractZIP(data)

        let sharedStrings: [String]
        if let ssData = entries["xl/sharedStrings.xml"] {
            sharedStrings = parseSharedStrings(from: ssData)
        } else {
            sharedStrings = []
        }

        let sheetData: Data
        if let s1 = entries["xl/worksheets/sheet1.xml"] {
            sheetData = s1
        } else if let firstKey = entries.keys.filter({ $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }).sorted().first,
                  let found = entries[firstKey] {
            sheetData = found
        } else {
            throw XLSXError.missingWorksheet
        }

        return parseWorksheet(from: sheetData, sharedStrings: sharedStrings)
    }

 /// Converts an Excel 1900-epoch serial number (including the Lotus 1-2-3 leap-year offset) to a `Date`.
    public static func excelSerialToDate(_ serial: Double) -> Date? {
        guard serial >= 25569.0, serial <= 100000.0 else { return nil }
        let unixSeconds = (serial - 25569.0) * 86400.0
        return Date(timeIntervalSince1970: unixSeconds)
    }

 /// Creates a minimal valid stored `.xlsx` archive from string rows (used for self-tests and offline tooling).
    public static func createMinimalXLSX(rows: [[String]]) -> Data {
        func xmlEsc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func colLetters(_ idx: Int) -> String {
            var n = idx
            var out = ""
            repeat {
                out = String(UnicodeScalar(65 + (n % 26))!) + out
                n = n / 26 - 1
            } while n >= 0
            return out
        }

        var shared: [String] = []
        var sharedIndex: [String: Int] = [:]
        var sheetRowsXML = ""
        for (rIdx, row) in rows.enumerated() {
            sheetRowsXML += "<row r=\"\(rIdx + 1)\">"
            for (cIdx, val) in row.enumerated() {
                let ref = "\(colLetters(cIdx))\(rIdx + 1)"
                if Double(val) != nil, !val.isEmpty, val.trimmingCharacters(in: .whitespaces) == val {
                    sheetRowsXML += "<c r=\"\(ref)\"><v>\(val)</v></c>"
                } else {
                    let sIdx: Int
                    if let existing = sharedIndex[val] {
                        sIdx = existing
                    } else {
                        sIdx = shared.count
                        shared.append(val)
                        sharedIndex[val] = sIdx
                    }
                    sheetRowsXML += "<c r=\"\(ref)\" t=\"s\"><v>\(sIdx)</v></c>"
                }
            }
            sheetRowsXML += "</row>"
        }

        let ssItems = shared.map { "<si><t xml:space=\"preserve\">\(xmlEsc($0))</t></si>" }.joined()
        let sharedStringsXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"\(shared.count)\" uniqueCount=\"\(shared.count)\">\(ssItems)</sst>"
        let sheetXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(sheetRowsXML)</sheetData></worksheet>"
        let workbookXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheets><sheet name=\"Workouts\" sheetId=\"1\" r:id=\"rId1\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"/></sheets></workbook>"
        let rootRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        let wbRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/></Relationships>"
        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/><Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/></Types>"

        return buildStoredZIP(files: [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbookXML.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(wbRels.utf8)),
            ("xl/sharedStrings.xml", Data(sharedStringsXML.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheetXML.utf8)),
        ])
    }

 // MARK: - ZIP Extraction (Central Directory)

    private static func extractZIP(_ data: Data) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw XLSXError.invalidArchive }

 // Locate End of Central Directory (signature 0x06054b50) scanning backwards
        let minOffset = max(0, bytes.count - 65557)
        var eocdOffset: Int?
        var i = bytes.count - 22
        while i >= minOffset {
            if readU32(bytes, i) == 0x06054b50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else { throw XLSXError.invalidArchive }

        let totalEntries = Int(readU16(bytes, eocd + 10))
        let cdOffset = Int(readU32(bytes, eocd + 16))
        guard cdOffset >= 0, cdOffset < bytes.count else { throw XLSXError.invalidArchive }

        var result: [String: Data] = [:]
        var pos = cdOffset

        for _ in 0..<totalEntries {
            guard pos + 46 <= bytes.count, readU32(bytes, pos) == 0x02014b50 else { break }

            let method = readU16(bytes, pos + 10)
            let compressedSize = Int(readU32(bytes, pos + 20))
            let uncompressedSize = Int(readU32(bytes, pos + 24))
            let nameLen = Int(readU16(bytes, pos + 28))
            let extraLen = Int(readU16(bytes, pos + 30))
            let commentLen = Int(readU16(bytes, pos + 32))
            let localHeaderOffset = Int(readU32(bytes, pos + 42))

            guard pos + 46 + nameLen <= bytes.count else { break }
            let name = String(decoding: bytes[(pos + 46)..<(pos + 46 + nameLen)], as: UTF8.self)
            pos += 46 + nameLen + extraLen + commentLen

            guard name.hasSuffix(".xml") else { continue }
            guard localHeaderOffset + 30 <= bytes.count, readU32(bytes, localHeaderOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(readU16(bytes, localHeaderOffset + 26))
            let localExtraLen = Int(readU16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataStart >= 0, dataEnd <= bytes.count else { continue }

            let compSlice = Array(bytes[dataStart..<dataEnd])
            switch method {
            case 0:
                result[name] = Data(compSlice)
            case 8:
                let decoded = try inflateRawDeflate(compSlice, expectedSize: uncompressedSize, entryName: name)
                result[name] = decoded
            default:
                throw XLSXError.unsupportedCompression(method)
            }
        }

        return result
    }

    private static func inflateRawDeflate(_ compressed: [UInt8], expectedSize: Int, entryName: String) throws -> Data {
        guard !compressed.isEmpty else { return Data() }
        var dstSize = max(expectedSize + 64, compressed.count * 4, 4096)

        for _ in 0..<5 {
            var dst = [UInt8](repeating: 0, count: dstSize)
            let decodedCount = compressed.withUnsafeBufferPointer { srcPtr in
                dst.withUnsafeMutableBufferPointer { dstPtr in
                    compression_decode_buffer(
                        dstPtr.baseAddress!,
                        dstSize,
                        srcPtr.baseAddress!,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedCount > 0 && (decodedCount < dstSize || decodedCount == expectedSize) {
                return Data(dst[0..<decodedCount])
            }
            dstSize *= 4
        }
        throw XLSXError.decompressionFailed(entryName)
    }

    private static func buildStoredZIP(files: [(String, Data)]) -> Data {
        var out = Data()
        var cd = Data()
        for (name, content) in files {
            let nameBytes = Array(name.utf8)
            let bodyBytes = [UInt8](content)
            let offset = UInt32(out.count)
            let crc = crc32(bodyBytes)
            let size = UInt32(bodyBytes.count)

 // Local file header
            appendU32(&out, 0x04034b50)
            appendU16(&out, 20)
            appendU16(&out, 0)
            appendU16(&out, 0) // stored
            appendU16(&out, 0)
            appendU16(&out, 0)
            appendU32(&out, crc)
            appendU32(&out, size)
            appendU32(&out, size)
            appendU16(&out, UInt16(nameBytes.count))
            appendU16(&out, 0)
            out.append(contentsOf: nameBytes)
            out.append(contentsOf: bodyBytes)

 // Central directory entry
            appendU32(&cd, 0x02014b50)
            appendU16(&cd, 20)
            appendU16(&cd, 20)
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU32(&cd, crc)
            appendU32(&cd, size)
            appendU32(&cd, size)
            appendU16(&cd, UInt16(nameBytes.count))
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU16(&cd, 0)
            appendU32(&cd, 0)
            appendU32(&cd, offset)
            cd.append(contentsOf: nameBytes)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(cd.count)
        out.append(cd)

 // End of Central Directory
        appendU32(&out, 0x06054b50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(files.count))
        appendU16(&out, UInt16(files.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }

    private static func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    private static func appendU16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xff))
        d.append(UInt8((v >> 8) & 0xff))
    }

    private static func appendU32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xff))
        d.append(UInt8((v >> 8) & 0xff))
        d.append(UInt8((v >> 16) & 0xff))
        d.append(UInt8((v >> 24) & 0xff))
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }

 // MARK: - XML Parsing

    private static func parseSharedStrings(from data: Data) -> [String] {
        let delegate = SharedStringsDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    private static func parseWorksheet(from data: Data, sharedStrings: [String]) -> [[String]] {
        let delegate = WorksheetDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rows
    }

    private static func columnIndex(fromCellRef ref: String) -> Int? {
        var letters = ""
        for ch in ref {
            if ch.isLetter {
                letters.append(ch.uppercased())
            } else {
                break
            }
        }
        guard !letters.isEmpty else { return nil }
        var result = 0
        for scalar in letters.unicodeScalars {
            guard scalar.value >= 65 && scalar.value <= 90 else { return nil }
            result = result * 26 + Int(scalar.value - 64)
        }
        return result - 1
    }

    private final class SharedStringsDelegate: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var inSI = false
        private var inText = false
        private var current = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "si" {
                inSI = true
                current = ""
            } else if inSI && elementName == "t" {
                inText = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inSI && inText {
                current += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "t" {
                inText = false
            } else if elementName == "si" {
                strings.append(current)
                inSI = false
            }
        }
    }

    private final class WorksheetDelegate: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        var rows: [[String]] = []

        private var inRow = false
        private var currentRow: [Int: String] = [:]
        private var maxCol = -1
        private var currentCol = -1
        private var currentType = ""
        private var captureText = false
        private var currentValue = ""

        init(sharedStrings: [String]) {
            self.sharedStrings = sharedStrings
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            switch elementName {
            case "row":
                inRow = true
                currentRow = [:]
                maxCol = -1
                currentCol = -1
            case "c":
                guard inRow else { return }
                currentType = attributeDict["t"] ?? ""
                if let ref = attributeDict["r"], let idx = columnIndex(fromCellRef: ref) {
                    currentCol = idx
                } else {
                    currentCol += 1
                }
                currentValue = ""
            case "v", "t":
                if inRow && currentCol >= 0 {
                    captureText = true
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if captureText {
                currentValue += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            switch elementName {
            case "v", "t":
                captureText = false
            case "c":
                guard inRow && currentCol >= 0 else { return }
                let resolved: String
                switch currentType {
                case "s":
                    if let idx = Int(currentValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                       idx >= 0 && idx < sharedStrings.count {
                        resolved = sharedStrings[idx]
                    } else {
                        resolved = ""
                    }
                case "b":
                    resolved = currentValue == "1" ? "true" : "false"
                default:
                    resolved = currentValue
                }
                currentRow[currentCol] = resolved
                if currentCol > maxCol { maxCol = currentCol }
            case "row":
                if maxCol >= 0 {
                    var dense = Array(repeating: "", count: maxCol + 1)
                    for (c, v) in currentRow {
                        dense[c] = v
                    }
                    if !dense.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                        rows.append(dense)
                    }
                }
                inRow = false
            default:
                break
            }
        }
    }
}
