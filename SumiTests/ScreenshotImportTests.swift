import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Sumi

/// Synthetic screenshots only: recognised lines are written by hand, and
/// the end-to-end test draws its own image in code.
struct ScreenshotImportTests {
    static func line(_ text: String, x: Double, y: Double, width: Double = 0.2, confidence: Double = 1) -> OCRLine {
        OCRLine(text: text, x: x, y: y, width: width, height: 0.012, confidence: confidence)
    }

    /// One list entry the way the Octopus app lays it out.
    static func entry(_ merchant: String, _ amount: String, _ time: String, top: Double,
                      merchantConfidence: Double = 1) -> [OCRLine] {
        [line(merchant, x: 0.167, y: top, confidence: merchantConfidence),
         line(amount, x: 0.8, y: top + 0.009, width: 0.1),
         line(time, x: 0.167, y: top + 0.022, width: 0.25)]
    }

    static let header = [line("12:00", x: 0.116, y: 0.02), line("Octopus 0", x: 0.41, y: 0.057), line("00000000(0)", x: 0.41, y: 0.077)]

    @Test func readsEntriesAndFlagsDoubtfulOnes() throws {
        let screen = Self.header
            + Self.entry("合成便利店", "-12.5", "2030-01-02 08:15", top: 0.10)
            + Self.entry("合成巴士", "-4.8", "2030-01-02 09:00", top: 0.17, merchantConfidence: 0.3)
            + Self.entry("八達通卡有限公司", "+200.0", "2030-01-0310:00", top: 0.24)
            + Self.entry("合成退款", "18.0", "2030-01-03 12:00", top: 0.31)
            + Self.entry("合成闸机", "0.0", "2030-01-03 13:00", top: 0.38)
            + Self.entry("合成餐厅", "-1Y.0", "2030-01-03 14:00", top: 0.45)
            + [Self.line("合成被截断", x: 0.167, y: 0.95)]
        let statement = try ScreenshotImport.parse(screens: [screen])
        #expect(statement.sourceID == "octopus")
        let rows = statement.rows
        #expect(rows.map(\.amountMinor) == [1_250, 480, 20_000, 1_800])
        #expect(rows.map(\.direction) == [.outflow, .outflow, .neutral, .outflow])
        #expect(rows.allSatisfy { $0.currencyCode == "HKD" && $0.paymentMethod == "八达通" })
        #expect(rows[2].sourceCategory == "增值")
        #expect(rows[0].reviewReason == nil)
        #expect(rows[1].reviewReason?.contains("把握不大") == true)
        #expect(rows[3].reviewReason?.contains("正负号") == true)
        #expect(statement.errors.map(\.message).map { $0.contains("金额为 0") || $0.contains("无法识别") } == [true, true])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        #expect(calendar.component(.hour, from: rows[2].occurredAt) == 10)

        let preview = StatementPreviewBuilder.build(statement, fileName: "截图", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.count == 1)
        #expect(preview.uncertainRows.count == 2)
        #expect(preview.transferTypes.map(\.key) == ["增值|八达通|"])
    }

    @Test func overlappingScreenshotsCountOnceButTwinsOnOneScreenAreKept() throws {
        let shared = Self.entry("合成便利店", "-12.5", "2030-01-02 08:15", top: 0.10)
        let first = Self.header + shared + Self.entry("合成巴士", "-4.8", "2030-01-02 09:00", top: 0.17)
            + Self.entry("合成巴士", "-4.8", "2030-01-02 09:00", top: 0.24)
        let second = [Self.line("Octopus 0", x: 0.41, y: 0.057)]
            + Self.entry("合成巴士", "-4.8", "2030-01-02 09:00", top: 0.10)
            + Self.entry("合成便利店", "-12.5", "2030-01-02 08:15", top: 0.17)
            + Self.entry("合成餐厅", "-30.0", "2030-01-01 19:00", top: 0.24)
        let statement = try ScreenshotImport.parse(screens: [first, second])
        #expect(statement.rows.map(\.amountMinor) == [1_250, 480, 480, 3_000])
        #expect(statement.rows.map(\.isAmbiguousTwin) == [false, true, true, false])
    }

    @Test func otherScreenshotsAreRejected() {
        let screen = [Self.line("合成钱包", x: 0.4, y: 0.06)] + Self.entry("合成便利店", "-12.5", "2030-01-02 08:15", top: 0.1)
        #expect(throws: ScreenshotImport.ImportError.unknownLayout) { try ScreenshotImport.parse(screens: [screen]) }
        #expect(throws: ScreenshotImport.ImportError.unreadableImage(1)) { try ScreenshotImport.parse(images: [Data("x".utf8)]) }
    }

    /// Draws a synthetic Octopus-like list and reads it back with Vision.
    @Test func recognisesADrawnScreenshot() throws {
        let png = try Self.drawScreenshot(lines: [
            ("Octopus 0", 0.42, 0.06, 44),
            ("SYNTHETIC SHOP", 0.167, 0.12, 48), ("-12.5", 0.78, 0.125, 52), ("2030-01-02 08:15", 0.167, 0.14, 40),
            ("SYNTHETIC BUS", 0.167, 0.20, 48), ("-4.8", 0.8, 0.205, 52), ("2030-01-02 09:00", 0.167, 0.22, 40),
        ])
        let statement = try ScreenshotImport.parse(images: [png])
        #expect(statement.sourceID == "octopus")
        #expect(statement.rows.map(\.amountMinor) == [1_250, 480])
        #expect(statement.rows.map(\.counterparty) == ["SYNTHETIC SHOP", "SYNTHETIC BUS"])
    }

    static func drawScreenshot(lines: [(String, Double, Double, Double)]) throws -> Data {
        let width = 1284, height = 2778
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (text, x, y, size) in lines {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
            ])
            context.textPosition = CGPoint(x: x * Double(width), y: (1 - y) * Double(height) - size)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenshotImport.ImportError.unreadableImage(1) }
        return data as Data
    }
}
