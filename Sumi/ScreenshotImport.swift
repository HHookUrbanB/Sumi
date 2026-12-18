import CoreGraphics
import Foundation
import Vision

/// One line of text recognised in a screenshot. Coordinates are fractions
/// of the image size measured from its top-left corner.
struct OCRLine: Equatable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    /// Vision's confidence, 0…1.
    let confidence: Double

    var maxY: Double { y + height }
    var midY: Double { y + height / 2 }
}

/// Reads a statement out of screenshots of a platform's transaction list,
/// for platforms that offer no export. Each parser knows one app's layout;
/// rows it cannot read with confidence go to review or are reported, never
/// guessed.
protocol ScreenshotStatementParser {
    static var displayName: String { get }
    /// `screens` holds each screenshot's lines, top to bottom. Nil when the
    /// screenshots are not this platform's.
    static func parse(screens: [[OCRLine]]) -> ParsedStatement?
}

enum ScreenshotImport {
    static let parsers: [any ScreenshotStatementParser.Type] = [OctopusScreenshotParser.self]
    static let maximumImages = 50
    /// Below this, a recognised line is treated as unreliable.
    static let minimumConfidence = 0.5

    static var supportedNames: String { parsers.map { $0.displayName }.joined(separator: "、") }

    enum ImportError: LocalizedError, Equatable {
        case unreadableImage(Int)
        case unknownLayout
        case tooManyImages(Int)

        var errorDescription: String? {
            switch self {
            case .unreadableImage(let index): "第 \(index) 张图片无法读取。"
            case .unknownLayout: "没有认出截图来自哪个平台。目前支持：\(ScreenshotImport.supportedNames)的交易记录截图。"
            case .tooManyImages(let limit): "一次最多导入 \(limit) 张截图。"
            }
        }
    }

    /// Recognises text on the device (Vision, no network) and hands it to
    /// the first parser that knows the layout.
    static func parse(images: [Data]) throws -> ParsedStatement {
        guard images.count <= maximumImages else { throw ImportError.tooManyImages(maximumImages) }
        var screens: [[OCRLine]] = []
        for (index, data) in images.enumerated() {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImportError.unreadableImage(index + 1)
            }
            screens.append(try recognize(image))
        }
        return try parse(screens: screens)
    }

    static func parse(screens: [[OCRLine]]) throws -> ParsedStatement {
        for parser in parsers {
            if let statement = parser.parse(screens: screens) { return statement }
        }
        throw ImportError.unknownLayout
    }

    static func recognize(_ image: CGImage) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        // Amounts and dates must be read as printed, not "corrected".
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return OCRLine(text: candidate.string, x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height,
                           confidence: Double(candidate.confidence))
        }
        .sorted { $0.y < $1.y }
    }

    /// Screenshots of a scrolling list overlap: a transaction seen on two
    /// screenshots is one transaction, while two equal rows on the same
    /// screenshot are two. Keeps, for every key, as many rows as the
    /// screenshot that shows it most often.
    static func mergeOverlaps(_ screens: [[StatementRow]], key: (StatementRow) -> String) -> [StatementRow] {
        var kept: [String: Int] = [:]
        var result: [StatementRow] = []
        for rows in screens {
            var seenHere: [String: Int] = [:]
            for row in rows {
                let k = key(row)
                seenHere[k, default: 0] += 1
                if seenHere[k]! > kept[k, default: 0] {
                    kept[k] = seenHere[k]!
                    result.append(row)
                }
            }
        }
        return result
    }
}
