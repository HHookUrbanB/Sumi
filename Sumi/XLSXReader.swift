import Compression
import Foundation

/// Reads the first worksheet of an .xlsx file into CSV text, with no
/// third-party code: a minimal ZIP reader (stored + deflate entries) and the
/// sheet / shared-string XML. Enough for platform statement exports; not a
/// general spreadsheet engine (no formulas, styles or merged cells).
enum XLSXReader {
    /// Refuse archives that would inflate beyond this, whatever the header says.
    static let maximumInflatedBytes = 200 * 1_048_576

    static func isXLSX(_ data: Data) -> Bool {
        data.count > 4 && data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    static func firstSheetCSV(_ data: Data) throws -> String {
        let rows = try firstSheetRows(data)
        return rows.map { $0.map(quote).joined(separator: ",") }.joined(separator: "\n")
    }

    static func firstSheetRows(_ data: Data) throws -> [[String]] {
        let archive = try ZipArchive(data)
        let shared = try archive.entry(named: "xl/sharedStrings.xml").map(SharedStringsParser.parse) ?? []
        guard let sheetPath = try firstSheetPath(in: archive), let sheet = try archive.entry(named: sheetPath) else {
            throw StatementImportError.unreadableSpreadsheet
        }
        return try SheetParser.parse(sheet, sharedStrings: shared)
    }

    /// Follows workbook.xml → its relationships to the first sheet; falls
    /// back to sheet1.xml.
    private static func firstSheetPath(in archive: ZipArchive) throws -> String? {
        if let workbook = try archive.entry(named: "xl/workbook.xml"),
           let rels = try archive.entry(named: "xl/_rels/workbook.xml.rels"),
           let relID = AttributeScanner.firstAttribute("r:id", ofElement: "sheet", in: workbook),
           let target = AttributeScanner.relationshipTarget(id: relID, in: rels) {
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            if archive.contains(path) { return path }
        }
        return archive.contains("xl/worksheets/sheet1.xml") ? "xl/worksheets/sheet1.xml" : nil
    }

    private static func quote(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - ZIP

    struct ZipArchive {
        private struct Entry { let method: UInt16; let compressedSize: Int; let size: Int; let localHeaderOffset: Int }
        private let data: Data
        private var entries: [String: Entry] = [:]

        init(_ data: Data) throws {
            self.data = data
            let bytes = [UInt8](data)
            // End of central directory: last 0x06054b50 within the final 64 KiB + 22 bytes.
            let lowest = max(0, bytes.count - 65_557)
            var eocd: Int?
            var i = bytes.count - 22
            while i >= lowest {
                if Self.u32(bytes, i) == 0x0605_4B50 { eocd = i; break }
                i -= 1
            }
            guard let eocd else { throw StatementImportError.unreadableSpreadsheet }
            let count = Int(Self.u16(bytes, eocd + 10))
            var offset = Int(Self.u32(bytes, eocd + 16))
            for _ in 0..<count {
                guard offset + 46 <= bytes.count, Self.u32(bytes, offset) == 0x0201_4B50 else {
                    throw StatementImportError.unreadableSpreadsheet
                }
                let method = Self.u16(bytes, offset + 10)
                let compressed = Int(Self.u32(bytes, offset + 20))
                let size = Int(Self.u32(bytes, offset + 24))
                let nameLength = Int(Self.u16(bytes, offset + 28))
                let extraLength = Int(Self.u16(bytes, offset + 30))
                let commentLength = Int(Self.u16(bytes, offset + 32))
                let local = Int(Self.u32(bytes, offset + 42))
                guard offset + 46 + nameLength <= bytes.count else { throw StatementImportError.unreadableSpreadsheet }
                let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
                entries[name] = Entry(method: method, compressedSize: compressed, size: size, localHeaderOffset: local)
                offset += 46 + nameLength + extraLength + commentLength
            }
        }

        func contains(_ name: String) -> Bool { entries[name] != nil }

        func entry(named name: String) throws -> Data? {
            guard let entry = entries[name] else { return nil }
            let bytes = data
            let base = bytes.startIndex + entry.localHeaderOffset
            guard entry.localHeaderOffset + 30 <= bytes.count,
                  bytes[base] == 0x50, bytes[base + 1] == 0x4B, bytes[base + 2] == 0x03, bytes[base + 3] == 0x04 else {
                throw StatementImportError.unreadableSpreadsheet
            }
            let nameLength = Int(bytes[base + 26]) | Int(bytes[base + 27]) << 8
            let extraLength = Int(bytes[base + 28]) | Int(bytes[base + 29]) << 8
            let start = entry.localHeaderOffset + 30 + nameLength + extraLength
            guard start + entry.compressedSize <= bytes.count, entry.size <= XLSXReader.maximumInflatedBytes else {
                throw StatementImportError.unreadableSpreadsheet
            }
            let payload = bytes.subdata(in: (bytes.startIndex + start)..<(bytes.startIndex + start + entry.compressedSize))
            switch entry.method {
            case 0: return payload
            case 8: return try Self.inflate(payload, expectedSize: entry.size)
            default: throw StatementImportError.unreadableSpreadsheet
            }
        }

        /// Raw DEFLATE (what ZIP stores) via the Compression framework.
        private static func inflate(_ payload: Data, expectedSize: Int) throws -> Data {
            guard expectedSize > 0 else { return Data() }
            var output = Data(count: expectedSize)
            let written = output.withUnsafeMutableBytes { out in
                payload.withUnsafeBytes { input in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, expectedSize,
                                              input.bindMemory(to: UInt8.self).baseAddress!, payload.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            guard written == expectedSize else { throw StatementImportError.unreadableSpreadsheet }
            return output
        }

        private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
            guard i + 1 < b.count else { return 0 }
            return UInt16(b[i]) | UInt16(b[i + 1]) << 8
        }
        private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
            guard i >= 0, i + 3 < b.count else { return 0 }
            return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
    }

    // MARK: - XML

    private enum AttributeScanner {
        /// First `attribute` of the first `element` in a small XML document.
        static func firstAttribute(_ attribute: String, ofElement element: String, in data: Data) -> String? {
            let finder = Finder { name, attributes in name == element ? attributes[attribute] : nil }
            return finder.run(data)
        }

        static func relationshipTarget(id: String, in data: Data) -> String? {
            let finder = Finder { name, attributes in
                name == "Relationship" && attributes["Id"] == id ? attributes["Target"] : nil
            }
            return finder.run(data)
        }

        private final class Finder: NSObject, XMLParserDelegate {
            let match: (String, [String: String]) -> String?
            var result: String?
            init(_ match: @escaping (String, [String: String]) -> String?) { self.match = match }
            func run(_ data: Data) -> String? {
                let parser = XMLParser(data: data)
                parser.delegate = self
                parser.parse()
                return result
            }
            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String]) {
                if result == nil, let found = match(elementName, attributes) { result = found; parser.abortParsing() }
            }
        }
    }

    private final class SharedStringsParser: NSObject, XMLParserDelegate {
        private var strings: [String] = []
        private var current = ""
        private var inItem = false
        private var inText = false
        private var inPhonetic = false

        static func parse(_ data: Data) throws -> [String] {
            let delegate = SharedStringsParser()
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            guard parser.parse() else { throw StatementImportError.unreadableSpreadsheet }
            return delegate.strings
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            switch elementName {
            case "si": inItem = true; current = ""
            case "rPh": inPhonetic = true
            case "t": inText = inItem && !inPhonetic
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { current += string } }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            switch elementName {
            case "si": strings.append(current); inItem = false
            case "rPh": inPhonetic = false
            case "t": inText = false
            default: break
            }
        }
    }

    private final class SheetParser: NSObject, XMLParserDelegate {
        private let shared: [String]
        private var rows: [[String]] = []
        private var row: [String] = []
        private var cellColumn = 0
        private var cellType = ""
        private var value = ""
        private var inValue = false
        private var failed = false

        init(shared: [String]) { self.shared = shared }

        static func parse(_ data: Data, sharedStrings: [String]) throws -> [[String]] {
            let delegate = SheetParser(shared: sharedStrings)
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            guard parser.parse(), !delegate.failed else { throw StatementImportError.unreadableSpreadsheet }
            return delegate.rows
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            switch elementName {
            case "row": row = []
            case "c":
                cellType = attributes["t"] ?? ""
                cellColumn = attributes["r"].map(Self.columnIndex) ?? row.count
                value = ""
            case "v", "t": inValue = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inValue { value += string } }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            switch elementName {
            case "v", "t": inValue = false
            case "c":
                var text = value
                if cellType == "s" {
                    guard let index = Int(value), shared.indices.contains(index) else { failed = true; return }
                    text = shared[index]
                } else if cellType == "b" {
                    text = value == "1" ? "TRUE" : "FALSE"
                }
                while row.count < cellColumn { row.append("") }
                if row.count == cellColumn { row.append(text) } else { row[cellColumn] = text }
            case "row": rows.append(row)
            default: break
            }
        }

        /// "C12" → 2.
        static func columnIndex(_ reference: String) -> Int {
            var index = 0
            for scalar in reference.unicodeScalars {
                guard scalar.value >= 65 && scalar.value <= 90 else { break }
                index = index * 26 + Int(scalar.value - 64)
            }
            return max(index - 1, 0)
        }
    }

    /// Excel serial date (days since 1899-12-30, as wall-clock time) read in
    /// the given time zone.
    static func date(fromSerial text: String, timeZone: TimeZone) -> Date? {
        guard let serial = Double(text), serial > 1, serial < 2_958_466 else { return nil }
        // 1899-12-30 00:00 UTC; the serial is local wall-clock time.
        let wallClock = Date(timeIntervalSince1970: -2_209_161_600 + (serial * 86_400).rounded())
        return wallClock.addingTimeInterval(-Double(timeZone.secondsFromGMT(for: wallClock)))
    }
}
