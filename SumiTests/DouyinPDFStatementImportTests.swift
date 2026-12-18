import Foundation
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of a Douyin Pay
/// 支付交易流水 PDF: one ruled rectangle per row, centred cell text that may
/// wrap, the header repeated on every page.
struct DouyinPDFStatementImportTests {
    static let header = ["交易时间", "收/支/其他", "金额（元）", "收/付款方式", "交易单号", "交易对方", "商家单号"]

    static let pageOne: [[String]] = [
        header,
        ["2030-01-02 10:00:00", "支出", "35.00", "抖音月付", "D0001", "合成电商", "M0001"],
        ["2030-01-03 11:00:00", "其他", "200.00", "测试银行借记卡（0\n000）", "D0002", "测试银行信用卡（00\n00）", "M0002"],
        ["2030-01-04 12:00:00", "收入", "35.00", "退款", "D0003", "合成电商", "NP0003\n0001"],
        ["2030-01-05 13:00:00", "其他", "50.00", "测试银行借记卡（0\n000）", "D0004", "合成科技钱包营销", "M0004"],
    ]
    static let pageTwo: [[String]] = [
        header,
        ["2030-01-06 14:00:00", "支出", "12.50", "测试银行借记卡（0\n000）", "D0005", "合成生活服务", "M0005"],
        ["2030-01-07 15:00:00", "支出", "abc", "抖音月付", "D0006", "合成电商", "M0006"],
    ]

    @Test func parsesRowsAcrossPages() throws {
        let statement = try StatementParserRegistry.parse(data: SyntheticDouyinPDF.make(pages: [Self.pageOne, Self.pageTwo]))
        #expect(statement.sourceID == "douyin")
        #expect(statement.rows.map(\.sourceTransactionID) == ["D0001", "D0002", "D0003", "D0004", "D0005"])
        #expect(statement.errors.map(\.line) == [6])
        let rows = statement.rows
        try #require(rows.count == 5)
        #expect(rows.map(\.direction) == [.outflow, .neutral, .inflow, .neutral, .outflow])
        #expect(rows.map(\.amountMinor) == [3_500, 20_000, 3_500, 5_000, 1_250])
        #expect(rows[1].paymentMethod == "测试银行借记卡（0000）" && rows[1].counterparty == "测试银行信用卡（0000）")
        #expect(rows.allSatisfy { $0.settlement == .settled && $0.currencyCode == "CNY" })
    }

    @Test func refundsAreReviewedAndOthersBecomeTransferTypes() throws {
        let statement = try StatementParserRegistry.parse(data: SyntheticDouyinPDF.make(pages: [Self.pageOne, Self.pageTwo]))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf", existingFingerprints: [])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["D0003"])
        #expect(preview.incomeExpenseRows.map(\.row.sourceTransactionID) == ["D0001", "D0005"])
        #expect(preview.transferTypes.map(\.key) == [
            "|测试银行借记卡（0000）|测试银行信用卡", "|测试银行借记卡（0000）|合成科技钱包营销",
        ])
    }

    @Test func otherPDFsAreNotTakenForDouyin() {
        let wrongTitle = SyntheticDouyinPDF.make(pages: [Self.pageOne], title: "合成交易记录")
        #expect(throws: StatementImportError.unknownSource) { try StatementParserRegistry.parse(data: wrongTitle) }
    }
}

/// Writes a minimal PDF with an Identity-H font whose CIDs are UTF-16 code
/// units; ASCII glyphs are half an em wide (/W), all others one em (/DW).
enum SyntheticDouyinPDF {
    static let centres: [Double] = [77, 155, 222, 308, 447, 599, 737]
    static let size = 7.0

    static func make(pages: [[[String]]], title: String = "支付交易流水") -> Data {
        var streams: [String] = []
        for (index, rows) in pages.enumerated() {
            var content = ""
            if index == 0 {
                content += text(title, x: 380, y: 800) + text("抖音支付 合成用户 的交易流水信息如下：", x: 28, y: 780)
            }
            var top = 760.0
            for row in rows {
                let lines = row.map { $0.components(separatedBy: "\n").count }.max() ?? 1
                let height = Double(lines) * 10 + 11
                content += "28 \(top - height) 785 \(height) re\nS\n"
                for (column, cell) in row.enumerated() {
                    for (line, part) in cell.components(separatedBy: "\n").enumerated() {
                        let width = part.utf16.reduce(0.0) { $0 + ($1 < 128 ? 0.5 : 1) } * size
                        content += text(part, x: centres[column] - width / 2, y: top - 12 - Double(line) * 10)
                    }
                }
                top -= height
            }
            streams.append(content)
        }
        var objects: [String] = []
        let kids = (0..<streams.count).map { "\(5 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(streams.count) >>")
        objects.append("<< /Type /Font /Subtype /Type0 /BaseFont /SyntheticSans /Encoding /Identity-H /DescendantFonts [4 0 R] >>")
        objects.append("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /SyntheticSans /DW 1000 /W [32 126 500] >>")
        for (index, stream) in streams.enumerated() {
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 842] /Resources << /Font << /F1 3 0 R >> >> /Contents \(6 + index * 2) 0 R >>")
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

    private static func text(_ string: String, x: Double, y: Double) -> String {
        let hex = string.utf16.map { String(format: "%04X", $0) }.joined()
        return "BT\n/F1 \(size) Tf\n\(x) \(y) Td\n<\(hex)> Tj\nET\n"
    }
}
