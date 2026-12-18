import CoreGraphics
import CoreText
import Foundation

/// Pulls ruled tables out of generated PDF statements using only Core
/// Graphics' content-stream scanner (no third-party code).
///
/// Some statement PDFs (e.g. WeChat Pay's 交易明细证明) ship an identity
/// ToUnicode map, so PDFKit returns no text at all. Their Identity-H codes
/// are the UTF-16 code units themselves, so this decodes strings directly
/// and keeps each piece's position. Others (e.g. ICBC's 历史明细) use glyph
/// numbers with a real ToUnicode map, which is applied when present. Text is then assigned to the stroked
/// cell rectangles (`re`) it sits in, which keeps wrapped cell text
/// together and rows apart, across pages.
enum PDFTableExtractor {
    struct TextPiece: Equatable {
        let x: Double
        let y: Double
        let text: String
        /// Advance width in page units; 0 when the font gives no widths
        /// (two-byte fonts).
        var width: Double = 0
    }

    struct Cell: Equatable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        var text: String
        /// Half-open on both axes, so text starting exactly on a shared
        /// border belongs to the cell on its right / above it.
        func contains(_ piece: TextPiece) -> Bool {
            piece.x >= x - 0.5 && piece.x < x + width - 0.5 && piece.y >= y - 0.5 && piece.y < y + height - 0.5
        }
    }

    struct Page {
        var pieces: [TextPiece] = []
        var rects: [Cell] = []
    }

    /// Every page's text pieces and cell rectangles, in drawing order.
    static func pages(from data: Data) throws -> [Page] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
            throw StatementImportError.unreadablePDF
        }
        guard !document.isEncrypted || document.unlockWithPassword("") else { throw StatementImportError.unreadablePDF }
        var pages: [Page] = []
        let unicodeMaps = UnicodeMapCache()
        for number in 1...max(document.numberOfPages, 1) {
            // A missing page or a content stream the scanner cannot read to the
            // end would give a partial table; refuse the whole file instead.
            guard let page = document.page(at: number), let scanned = scan(page, unicodeMaps: unicodeMaps) else {
                throw StatementImportError.unreadablePDF
            }
            pages.append(scanned)
        }
        return pages
    }

    /// Rows of cell texts: rectangles grouped by their vertical position
    /// (top to bottom, page by page), cells ordered left to right. Text
    /// outside any cell is returned separately as plain lines.
    static func table(from pages: [Page]) -> (rows: [[Cell]], looseLines: [String]) {
        var rows: [[Cell]] = []
        var loose: [String] = []
        for page in pages {
            var cells = page.rects.filter { $0.width > 4 && $0.height > 4 }
            var unplaced: [TextPiece] = []
            for piece in page.pieces {
                // Smallest enclosing rectangle wins (nested borders).
                let index = cells.indices.filter { cells[$0].contains(piece) }
                    .min { cells[$0].width * cells[$0].height < cells[$1].width * cells[$1].height }
                if let index {
                    cells[index].text += (cells[index].text.isEmpty ? "" : "\n") + piece.text
                } else {
                    unplaced.append(piece)
                }
            }
            let grouped = Dictionary(grouping: cells) { ($0.y * 2).rounded() / 2 }
            for key in grouped.keys.sorted(by: >) {
                rows.append(grouped[key]!.sorted { $0.x < $1.x })
            }
            let lines = Dictionary(grouping: unplaced) { $0.y.rounded() }
            for key in lines.keys.sorted(by: >) {
                loose.append(lines[key]!.sorted { $0.x < $1.x }.map(\.text).joined(separator: " "))
            }
        }
        return (rows, loose)
    }

    // MARK: - ToUnicode

    /// Parsed ToUnicode maps by font, shared by a document's pages.
    private final class UnicodeMapCache {
        private var maps: [CGPDFDictionaryRef: [UInt16: String]?] = [:]

        func map(for font: CGPDFDictionaryRef) -> [UInt16: String]? {
            if let cached = maps[font] { return cached }
            var stream: CGPDFStreamRef?
            var result: [UInt16: String]?
            if CGPDFDictionaryGetStream(font, "ToUnicode", &stream), let stream {
                var format = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(stream, &format) {
                    let parsed = PDFTableExtractor.unicodeMap(String(decoding: data as Data, as: UTF8.self))
                    if !parsed.isEmpty { result = parsed }
                }
            }
            maps[font] = .some(result)
            return result
        }
    }

    /// The `bfchar` and `bfrange` entries of a ToUnicode CMap with two-byte
    /// codes.
    static func unicodeMap(_ cmap: String) -> [UInt16: String] {
        enum Token: Equatable { case hex([UInt16]), open, close, word(String) }
        var tokens: [Token] = []
        var rest = Substring(cmap)
        while let character = rest.first {
            if character == "<", rest.dropFirst().first != "<", let end = rest.firstIndex(of: ">") {
                let digits = rest[rest.index(after: rest.startIndex)..<end].filter(\.isHexDigit)
                var units: [UInt16] = []
                var start = digits.startIndex
                while start < digits.endIndex {
                    let next = digits.index(start, offsetBy: 4, limitedBy: digits.endIndex) ?? digits.endIndex
                    units.append(UInt16(digits[start..<next], radix: 16) ?? 0)
                    start = next
                }
                tokens.append(.hex(units))
                rest = rest[rest.index(after: end)...]
            } else if character == "[" || character == "]" {
                tokens.append(character == "[" ? .open : .close)
                rest = rest.dropFirst()
            } else if character.isLetter {
                let word = rest.prefix { $0.isLetter }
                tokens.append(.word(String(word)))
                rest = rest.dropFirst(word.count)
            } else {
                rest = rest.dropFirst()
            }
        }
        var result: [UInt16: String] = [:]
        func text(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }
        // The destination counts up as one number (4EFF, then 4F00), or by
        // character when it ends in a surrogate pair.
        func advance(_ units: [UInt16], by offset: UInt16) -> [UInt16] {
            let scalars = text(units).unicodeScalars
            if let last = scalars.last, last.value > 0xFFFF {
                guard let next = Unicode.Scalar(last.value + UInt32(offset)) else { return [0xFFFD] }
                return units.dropLast(2) + Array(String(next).utf16)
            }
            var units = units
            var carry = UInt32(offset)
            for position in units.indices.reversed() where carry > 0 {
                let sum = UInt32(units[position]) + carry
                units[position] = UInt16(truncatingIfNeeded: sum)
                carry = sum >> 16
            }
            return carry == 0 ? units : [0xFFFD]
        }
        func code(_ index: Int) -> UInt16? {
            guard index < tokens.count, case .hex(let units) = tokens[index], units.count == 1 else { return nil }
            return units[0]
        }
        var index = 0
        while index < tokens.count {
            let section = tokens[index]
            index += 1
            if section == .word("beginbfchar") {
                while let source = code(index), index + 1 < tokens.count, case .hex(let target) = tokens[index + 1] {
                    result[source] = text(target)
                    index += 2
                }
            } else if section == .word("beginbfrange") {
                while let first = code(index), let last = code(index + 1), first <= last, index + 2 < tokens.count {
                    index += 2
                    if case .hex(let target) = tokens[index], !target.isEmpty {
                        for offset in 0...(last - first) {
                            result[first + offset] = text(advance(target, by: offset))
                        }
                        index += 1
                    } else if tokens[index] == .open {
                        index += 1
                        var source = Int(first)
                        while index < tokens.count, case .hex(let target) = tokens[index] {
                            if source <= Int(last) { result[UInt16(source)] = text(target) }
                            source += 1
                            index += 1
                        }
                        index += 1
                    } else {
                        break
                    }
                }
            }
        }
        return result
    }

    // MARK: - Scanning

    private final class State {
        var page = Page()
        var leading = 0.0
        var lineMatrix = CGAffineTransform.identity
        var textMatrix = CGAffineTransform.identity
        var ctm = CGAffineTransform.identity
        var ctmStack: [CGAffineTransform] = []
        var twoByteFont = true
        var fontSize = 0.0
        /// Glyph widths (thousandths of the font size) by code: one-byte codes
        /// for simple fonts, two-byte CIDs for Identity-H fonts.
        var widths: [UInt16: Double] = [:]
        var defaultWidth = 0.0
        /// Inside BT … ET; still true at the end means the stream was cut off.
        var inTextObject = false
        var fonts: CGPDFDictionaryRef?
        let unicodeMaps: UnicodeMapCache
        /// The current font's ToUnicode entries; nil when codes are already
        /// UTF-16 units.
        var unicodeMap: [UInt16: String]?

        init(unicodeMaps: UnicodeMapCache) { self.unicodeMaps = unicodeMaps }

        func moveLine(_ tx: Double, _ ty: Double) {
            lineMatrix = CGAffineTransform(translationX: tx, y: ty).concatenating(lineMatrix)
            textMatrix = lineMatrix
        }

        func show(_ string: CGPDFStringRef) {
            let length = CGPDFStringGetLength(string)
            guard let bytes = CGPDFStringGetBytePtr(string), length > 0 else { return }
            let buffer = UnsafeBufferPointer(start: bytes, count: length)
            let text: String
            if twoByteFont && length % 2 == 0 {
                var units: [UInt16] = []
                units.reserveCapacity(length / 2)
                var i = 0
                while i + 1 < length { units.append(UInt16(buffer[i]) << 8 | UInt16(buffer[i + 1])); i += 2 }
                if let unicodeMap {
                    // A glyph the map leaves out becomes U+FFFD, so the value
                    // fails to parse instead of reading as another character.
                    text = units.map { unicodeMap[$0] ?? "\u{FFFD}" }.joined()
                } else {
                    text = String(decoding: units, as: UTF16.self)
                }
            } else {
                text = String(decoding: buffer, as: UTF8.self)
            }
            let transform = textMatrix.concatenating(ctm)
            let point = CGPoint.zero.applying(transform)
            // Text space advance, then moved on like a PDF renderer does.
            var codes: [UInt16] = []
            if twoByteFont {
                var i = 0
                while i + 1 < length { codes.append(UInt16(buffer[i]) << 8 | UInt16(buffer[i + 1])); i += 2 }
            } else {
                codes = buffer.map(UInt16.init)
            }
            let advance = codes.reduce(0.0) { $0 + (widths[$1] ?? defaultWidth) } / 1000 * fontSize
            textMatrix = CGAffineTransform(translationX: advance, y: 0).concatenating(textMatrix)
            let end = CGPoint(x: advance, y: 0).applying(transform)
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                page.pieces.append(TextPiece(x: point.x, y: point.y, text: cleaned, width: Double(end.x - point.x)))
            }
        }
    }

    /// Printable ASCII advance widths (thousandths of an em) of a standard
    /// font, measured with Core Text; cached per name.
    fileprivate static func standardFontWidths(_ baseFont: String) -> [UInt16: Double] {
        widthCacheLock.lock()
        defer { widthCacheLock.unlock() }
        if let cached = widthCache[baseFont] { return cached }
        let name = baseFont.split(separator: "+").last.map(String.init) ?? baseFont
        let font = CTFontCreateWithName(name.replacingOccurrences(of: ",", with: "-") as CFString, 1000, nil)
        var result: [UInt16: Double] = [:]
        for code in UInt16(32)...UInt16(126) {
            var character = code
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
            result[code] = Double(advance.width)
        }
        widthCache[baseFont] = result
        return result
    }
    nonisolated(unsafe) private static var widthCache: [String: [UInt16: Double]] = [:]
    private static let widthCacheLock = NSLock()

    /// A CID font's /W array: `c [w1 w2 …]` or `cFirst cLast w` entries.
    fileprivate static func cidWidths(_ array: CGPDFArrayRef) -> [UInt16: Double] {
        var result: [UInt16: Double] = [:]
        var index = 0
        let count = CGPDFArrayGetCount(array)
        func integer(_ i: Int) -> Int? {
            var value: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &value) ? Int(value) : nil
        }
        while index < count, let start = integer(index) {
            var list: CGPDFArrayRef?
            if CGPDFArrayGetArray(array, index + 1, &list), let list {
                for offset in 0..<CGPDFArrayGetCount(list) {
                    var width: CGPDFReal = 0
                    let cid = start + offset
                    if cid >= 0, cid <= 0xFFFF, CGPDFArrayGetNumber(list, offset, &width) { result[UInt16(cid)] = Double(width) }
                }
                index += 2
            } else if let end = integer(index + 1), index + 2 < count {
                var width: CGPDFReal = 0
                _ = CGPDFArrayGetNumber(array, index + 2, &width)
                if start >= 0, end <= 0xFFFF, start <= end {
                    for cid in start...end { result[UInt16(cid)] = Double(width) }
                }
                index += 3
            } else {
                break
            }
        }
        return result
    }

    /// Maps page space to the page as it is displayed, so a landscape table
    /// stored sideways (`/Rotate 90`) still reads left to right, top to bottom.
    private static func displayTransform(of page: CGPDFPage) -> CGAffineTransform {
        let box = page.getBoxRect(.mediaBox)
        switch (Int(page.rotationAngle) % 360 + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -box.minY, ty: box.maxX)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.maxX, ty: box.maxY)
        case 270: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.maxY, ty: -box.minX)
        default: return .identity
        }
    }

    /// Nil when the page's content stream is damaged or truncated.
    private static func scan(_ page: CGPDFPage, unicodeMaps: UnicodeMapCache) -> Page? {
        let state = State(unicodeMaps: unicodeMaps)
        state.ctm = displayTransform(of: page)
        if let dictionary = page.dictionary {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                var fonts: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(resources, "Font", &fonts) { state.fonts = fonts }
            }
        }
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        func number(_ scanner: CGPDFScannerRef) -> Double {
            var value: CGPDFReal = 0
            return CGPDFScannerPopNumber(scanner, &value) ? Double(value) : 0
        }
        func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [Double] {
            (0..<count).map { _ in number(scanner) }.reversed()
        }
        func info(_ raw: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(raw!).takeUnretainedValue() }

        CGPDFOperatorTableSetCallback(table, "q") { _, raw in let s = info(raw); s.ctmStack.append(s.ctm) }
        CGPDFOperatorTableSetCallback(table, "Q") { _, raw in let s = info(raw); s.ctm = s.ctmStack.popLast() ?? .identity }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, raw in
            let v = numbers(scanner, 6)
            let s = info(raw)
            s.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(s.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "BT") { _, raw in
            let s = info(raw); s.lineMatrix = .identity; s.textMatrix = .identity; s.inTextObject = true
        }
        CGPDFOperatorTableSetCallback(table, "ET") { _, raw in info(raw).inTextObject = false }
        CGPDFOperatorTableSetCallback(table, "TL") { scanner, raw in info(raw).leading = number(scanner) }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, raw in
            let v = numbers(scanner, 2); info(raw).moveLine(v[0], v[1])
        }
        CGPDFOperatorTableSetCallback(table, "TD") { scanner, raw in
            let v = numbers(scanner, 2); let s = info(raw); s.leading = -v[1]; s.moveLine(v[0], v[1])
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, raw in
            let v = numbers(scanner, 6); let s = info(raw)
            s.lineMatrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            s.textMatrix = s.lineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "T*") { _, raw in let s = info(raw); s.moveLine(0, -s.leading) }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, raw in
            let s = info(raw)
            s.fontSize = number(scanner)
            s.widths = [:]
            s.unicodeMap = nil
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name, let fonts = s.fonts else { return }
            var font: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(fonts, name, &font), let font else { s.twoByteFont = false; return }
            var encoding: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(font, "Encoding", &encoding), let encoding {
                s.twoByteFont = String(cString: encoding).hasPrefix("Identity")
            } else {
                s.twoByteFont = false
            }
            if s.twoByteFont { s.unicodeMap = s.unicodeMaps.map(for: font) }
            s.defaultWidth = 0
            var first: CGPDFInteger = 0
            var widths: CGPDFArrayRef?
            var descendants: CGPDFArrayRef?
            var cidFont: CGPDFDictionaryRef?
            if !s.twoByteFont, CGPDFDictionaryGetInteger(font, "FirstChar", &first),
               CGPDFDictionaryGetArray(font, "Widths", &widths), let widths {
                for index in 0..<CGPDFArrayGetCount(widths) {
                    var width: CGPDFReal = 0
                    let code = Int(first) + index
                    if code >= 0, code <= 255, CGPDFArrayGetNumber(widths, index, &width) { s.widths[UInt16(code)] = Double(width) }
                }
            } else if !s.twoByteFont {
                // Standard 14 fonts (Helvetica …) may come without /Widths:
                // measure the same face with Core Text.
                var baseFont: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(font, "BaseFont", &baseFont), let baseFont {
                    s.widths = PDFTableExtractor.standardFontWidths(String(cString: baseFont))
                }
            } else if CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants,
                      CGPDFArrayGetDictionary(descendants, 0, &cidFont), let cidFont {
                var dw: CGPDFReal = 1000
                _ = CGPDFDictionaryGetNumber(cidFont, "DW", &dw)
                s.defaultWidth = Double(dw)
                if CGPDFDictionaryGetArray(cidFont, "W", &widths), let widths { s.widths = PDFTableExtractor.cidWidths(widths) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, raw in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { info(raw).show(string) }
        }
        CGPDFOperatorTableSetCallback(table, "'") { scanner, raw in
            let s = info(raw); s.moveLine(0, -s.leading)
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { s.show(string) }
        }
        CGPDFOperatorTableSetCallback(table, "\"") { scanner, raw in
            var string: CGPDFStringRef?
            let popped = CGPDFScannerPopString(scanner, &string)
            _ = numbers(scanner, 2)
            let s = info(raw); s.moveLine(0, -s.leading)
            if popped, let string { s.show(string) }
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, raw in
            var array: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner, &array), let array else { return }
            let s = info(raw)
            for index in 0..<CGPDFArrayGetCount(array) {
                var string: CGPDFStringRef?
                var adjustment: CGPDFReal = 0
                if CGPDFArrayGetString(array, index, &string), let string {
                    s.show(string)
                } else if CGPDFArrayGetNumber(array, index, &adjustment) {
                    let shift = -Double(adjustment) / 1000 * s.fontSize
                    s.textMatrix = CGAffineTransform(translationX: shift, y: 0).concatenating(s.textMatrix)
                }
            }
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, raw in
            let v = numbers(scanner, 4); let s = info(raw)
            let rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3]).applying(s.ctm).standardized
            s.page.rects.append(Cell(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, text: ""))
        }

        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
        // Core Graphics' scanner is lenient: it reports success for streams
        // that end mid-object. Also treat an unclosed text object or operands
        // left without an operator as a damaged page.
        var leftover: CGPDFObjectRef?
        let completed = CGPDFScannerScan(scanner) && !state.inTextObject && !CGPDFScannerPopObject(scanner, &leftover)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(table)
        return completed ? state.page : nil
    }
}
