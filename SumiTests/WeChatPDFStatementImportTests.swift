import CoreGraphics
import Foundation
import Testing
@testable import Sumi

/// Synthetic WeChat Pay certificate PDFs, written by hand in the same shape as
/// the real ones (ruled cells, Identity-H strings holding UTF-16 code units,
/// header repeated per page). All values are made up.
struct WeChatPDFStatementImportTests {
    static let header = ["交易单号", "交易时间", "交易类型", "收/支/其他", "交易方式", "金额(元)", "交易对方", "商户单号"]

    /// Cells use "\n" where the real PDF wraps a value inside its cell.
    static let page1: [[String]] = [
        ["420000000000000000000000\n0000001", "2030-01-03\n12:30:05", "商户消费", "支出", "零钱", "32.50", "合成咖啡馆", "M0001"],
        ["420000000000000000000000\n0000002", "2030-01-04\n09:00:00", "转账", "收入", "/", "100.00", "合成朋友", "/"],
        ["420000000000000000000000\n0000003", "2030-01-05\n18:20:00", "零钱提现", "其他", "测试银行储\n蓄卡(0000)", "20.00", "测试银行(0000)", "/"],
    ]
    static let page2: [[String]] = [
        ["420000000000000000000000\n0000004", "2030-01-06\n10:10:10", "合成小店-退\n款", "收入", "测试银行储\n蓄卡(0000)", "18.00", "合成小店", "M0004"],
        ["420000000000000000000000\n0000005", "2030-01-07\n10:10:10", "转账", "支出", "零钱&测试银\n行(0000)", "50.00", "合成朋友", "/"],
        ["420000000000000000000000\n0000006", "2030-01-08\n10:10:10", "商户消费", "支出", "零钱", "abc", "合成超市", "/"],
    ]

    @Test func parsesCertificateAcrossPagesWithWrappedCells() throws {
        let data = SyntheticWeChatPDF.make(pages: [Self.page1, Self.page2])
        #expect(StatementParserRegistry.isPDF(data))
        let statement = try StatementParserRegistry.parse(data: data)
        #expect(statement.sourceID == "wechat")
        #expect(statement.rows.count == 5)
        #expect(statement.errors.count == 1)
        #expect(statement.errors.first?.message.contains("金额") == true)

        let coffee = statement.rows[0]
        #expect(coffee.sourceTransactionID == "4200000000000000000000000000001")
        #expect(coffee.fingerprint == "wechat|4200000000000000000000000000001")
        #expect(coffee.occurredAt == WeChatStatementParser.parseDate("2030-01-03 12:30:05"))
        #expect(coffee.amountMinor == 3_250 && coffee.direction == .outflow)
        #expect(coffee.counterparty == "合成咖啡馆" && coffee.paymentMethod == "零钱")
        #expect(statement.rows[1].paymentMethod == "" && statement.rows[1].direction == .inflow)
        #expect(statement.rows[2].paymentMethod == "测试银行储蓄卡(0000)" && statement.rows[2].direction == .neutral)
        #expect(statement.rows[3].sourceCategory == "合成小店-退款")
        #expect(statement.rows.allSatisfy { $0.settlement == .settled })
    }

    @Test func previewAppliesSharedRules() throws {
        let statement = try StatementParserRegistry.parse(data: SyntheticWeChatPDF.make(pages: [Self.page1, Self.page2]))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.map(\.kind) == [.expense, .income, .refund])
        #expect(preview.transferRows.map(\.transferTypeKey) == ["零钱提现|测试银行储蓄卡(0000)|"])
        // Combined funding cannot be split across accounts: review, never auto-import.
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["4200000000000000000000000000005"])
    }

    @Test func certificateAndCSVDedupeAgainstEachOther() throws {
        let pdf = try StatementParserRegistry.parse(data: SyntheticWeChatPDF.make(pages: [Self.page1]))
        let csvRow = "2030-01-03 12:30:05,商户消费,合成咖啡馆,拿铁,支出,¥32.50,零钱,支付成功,4200000000000000000000000000001\t,M0001\t,/"
        let csv = try StatementParserRegistry.parse(data: WeChatStatementImportTests.csv([csvRow]))
        let preview = StatementPreviewBuilder.build(csv, fileName: "synthetic.csv",
                                                    existingFingerprints: Set(pdf.rows.map(\.fingerprint)))
        #expect(preview.duplicateRows.count == 1)
    }

    @Test func misalignedRowsAreReportedNotGuessed() throws {
        // A row whose cells do not line up with the header (here: a missing
        // column) is an error, not a silently shifted record.
        let broken = [["420000000000000000000000\n0000009", "2030-01-09\n10:10:10", "商户消费", "支出", "零钱", "9.00", "合成超市"]]
        let statement = try StatementParserRegistry.parse(data: SyntheticWeChatPDF.make(pages: [Self.page1 + broken]))
        #expect(statement.rows.count == 3)
        #expect(statement.errors.count == 1)
    }

    @Test func otherPDFsAreNotTakenForWeChat() {
        let data = SyntheticWeChatPDF.make(pages: [[["a", "b"]]], header: ["列一", "列二"])
        #expect(throws: StatementImportError.unknownSource) { try StatementParserRegistry.parse(data: data) }
        #expect(throws: StatementImportError.unreadablePDF) { try StatementParserRegistry.parse(data: Data("%PDF-1.4 broken".utf8)) }
    }

    @Test func damagedContentStreamRejectsTheWholeFile() throws {
        // A page whose content stream ends mid-token must not yield a partial
        // statement: the import fails for the file as a whole.
        let data = SyntheticWeChatPDF.make(pages: [Self.page1, Self.page2], truncateLastPage: true)
        #expect(throws: StatementImportError.unreadablePDF) { try StatementParserRegistry.parse(data: data) }
        #expect(throws: StatementImportError.unreadablePDF) { try PDFTableExtractor.pages(from: data) }
        #expect(try PDFTableExtractor.pages(from: SyntheticWeChatPDF.make(pages: [Self.page1, Self.page2])).count == 2)
    }

    @Test func combinedFundingDetection() {
        #expect(WeChatStatementParser.combinedFundingReason("零钱&测试银行(0000)") != nil)
        #expect(WeChatStatementParser.combinedFundingReason("零钱+测试银行(0000)") != nil)
        #expect(WeChatStatementParser.combinedFundingReason("零钱、零钱通") != nil)
        #expect(WeChatStatementParser.combinedFundingReason("零钱") == nil)
        #expect(WeChatStatementParser.combinedFundingReason("数字人民币-测试银行钱包(0000)") == nil)
        #expect(WeChatStatementParser.combinedFundingReason("/") == nil)
        #expect(WeChatStatementParser.combinedFundingReason("") == nil)
    }

    @Test func combinedFundingInCSVGoesToReview() throws {
        let rows = [
            "2030-01-03 12:30:05,转账,合成朋友,/,支出,¥50.00,零钱&测试银行(0000),对方已收钱,W1001\t,/,/",
            "2030-01-03 12:31:05,商户消费,合成咖啡馆,/,支出,¥5.00,零钱,支付成功,W1002\t,/,/",
        ]
        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: WeChatStatementImportTests.csv(rows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["W1001"])
        #expect(preview.newRows.map(\.row.sourceTransactionID) == ["W1002"])
        #expect(preview.requiredMethodKeys == ["零钱"])
    }
}

/// Writes a small uncompressed PDF: one Type0 / Identity-H font whose string
/// codes are UTF-16 code units, stroked cell rectangles, and text placed with
/// Td / Tj plus one TL / ' pair, like the real certificates.
enum SyntheticWeChatPDF {
    static let xs: [Double] = [40, 160, 210, 260, 320, 370, 420, 470]
    static let widths: [Double] = [120, 50, 50, 60, 50, 50, 50, 85]
    static let lineHeight = 12.0

    /// `truncateLastPage` cuts the last page's content stream mid-token, as a
    /// damaged download would.
    static func make(pages: [[[String]]], header: [String] = WeChatPDFStatementImportTests.header,
                     truncateLastPage: Bool = false) -> Data {
        var streams: [String] = []
        for (index, rows) in pages.enumerated() {
            var content = "/F1 10 Tf\nBT\n20 TL\n40 820 Td\n\(hex(index == 0 ? "合成交易明细证明" : "第\(index + 1)页"))'\nET\n"
            var top = 780.0
            for row in [header] + rows {
                let lines = row.map { $0.components(separatedBy: "\n").count }.max() ?? 1
                let height = Double(lines) * lineHeight + 4
                let bottom = top - height
                for (column, text) in row.enumerated() where column < xs.count {
                    content += "\(xs[column]) \(bottom) \(widths[column]) \(height) re\nS\n"
                    for (line, part) in text.components(separatedBy: "\n").enumerated() where !part.isEmpty {
                        let y = top - Double(line + 1) * lineHeight
                        content += "BT\n\(xs[column] + 2) \(y) Td\n\(hex(part)) Tj\nET\n"
                    }
                }
                top = bottom
            }
            if truncateLastPage && index == pages.count - 1 {
                content += "BT\n40 100 Td\n[<4EA4"
            }
            streams.append(content)
        }

        var objects: [String] = []
        let pageCount = streams.count
        // 1 catalog, 2 pages, 3 font, then per page: page object + content stream.
        let kids = (0..<pageCount).map { "\(4 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(pageCount) >>")
        objects.append("<< /Type /Font /Subtype /Type0 /BaseFont /SyntheticSans /Encoding /Identity-H /DescendantFonts [] >>")
        for (index, stream) in streams.enumerated() {
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + index * 2) 0 R >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    private static func hex(_ text: String) -> String {
        "<" + text.utf16.map { String(format: "%04X", $0) }.joined() + ">"
    }
}
