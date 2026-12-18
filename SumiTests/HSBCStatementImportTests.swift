import Foundation
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of an HSBC
/// Hong Kong monthly statement (header words, column positions, footer).
struct HSBCStatementImportTests {
    typealias Line = [(x: Double, text: String)]

    static let header: Line = [(58, "Date"), (104, "Transaction Details"), (350, "Deposit"), (414, "Withdrawal"), (500, "Balance")]
    static let footer: Line = [(58, "The Hongkong and Shanghai Banking Corporation Limited"), (427, "SYNTHETIC")]

    static let pageOne: [Line] = [
        [(368, "Number"), (423, ": 000-000000-000")],
        [(489, "5 October 2030")],
        [(58, "HSBC One"), (107, "Account Transaction History")],
        [(58, "HKD Savings")],
        header,
        [(58, "5 Sep"), (102, "B/F BALANCE"), (495, "10,000.00")],
        [(58, "6 Sep"), (102, "POS MDC (06SEP30)P")],
        [(102, "SYNTHETIC CAFE 001"), (430, "45.50")],
        [(102, "CASH REBATE 0000")],
        [(102, "CREDIT AS ADVISED"), (362, "0.50"), (495, "9,955.00")],
        [(58, "7 Sep"), (102, "POS MDC (07SEP30)P")],
        [(102, "SYNTHETIC SHOP"), (430, "20.00")],
        [(102, "POS MDC (07SEP30)P")],
        [(102, "SYNTHETIC SHOP"), (430, "20.00"), (495, "9,915.00")],
        footer,
    ]
    static let pageTwo: [Line] = [
        header,
        [(58, "9 Sep"), (102, "N0000000000 -")],
        [(102, "GOLD/EXCHANGE CREDIT"), (350, "1,000.00")],
        [(58, "30 Sep"), (102, "CREDIT INTEREST"), (362, "1.23"), (495, "10,916.23")],
        [(59, "Foreign Currency Savings")],
        [(59, "CCY"), (81, "Date"), (118, "Transaction Details"), (349, "Deposit"), (415, "Withdrawal"), (501, "Balance")],
        [(59, "USD"), (79, "8 Sep"), (116, "DEPOSIT"), (354, "100.00")],
        [(116, "WITHDRAWAL"), (431, "20.00"), (505, "80.00")],
        [(58, "Total Relationship Balance")],
        footer,
    ]

    @Test func parsesStatementAcrossPagesAndSections() throws {
        let statement = try StatementParserRegistry.parse(data: SyntheticHSBCPDF.make(pages: [Self.pageOne, Self.pageTwo]))
        #expect(statement.sourceID == "hsbc" && statement.errors.isEmpty)
        let rows = statement.rows
        #expect(rows.map(\.amountMinor) == [4_550, 50, 2_000, 2_000, 100_000, 123, 10_000, 2_000])
        #expect(rows.map(\.direction) == [.outflow, .inflow, .outflow, .outflow, .neutral, .inflow, .neutral, .neutral])
        #expect(rows.map(\.currencyCode) == ["HKD", "HKD", "HKD", "HKD", "HKD", "HKD", "USD", "USD"])
        #expect(rows[0].counterparty == "SYNTHETIC CAFE 001" && rows[0].sourceCategory == "POS MDC")
        #expect(rows[0].note == "POS MDC (06SEP30)P · SYNTHETIC CAFE 001")
        #expect(rows[1].counterparty == "CASH REBATE 0000" && rows[1].sourceCategory == "CASH REBATE")
        #expect(rows[0].paymentMethod == "汇丰 HKD Savings" && rows[6].paymentMethod == "汇丰 Foreign Currency Savings USD")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        #expect(rows.map { calendar.component(.day, from: $0.occurredAt) } == [6, 6, 7, 7, 9, 30, 8, 8])
        #expect(rows.allSatisfy { calendar.component(.year, from: $0.occurredAt) == 2030 && $0.settlement == .settled })
    }

    @Test func identicalRowsAreNumberedNotReviewed() throws {
        let statement = try StatementParserRegistry.parse(data: SyntheticHSBCPDF.make(pages: [Self.pageOne, Self.pageTwo]))
        #expect(Set(statement.rows.map(\.fingerprint)).count == statement.rows.count)
        #expect(statement.rows[3].fingerprint == statement.rows[2].fingerprint + "#2")
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf", existingFingerprints: [])
        #expect(preview.uncertainRows.isEmpty)
        #expect(preview.incomeExpenseRows.count == 5 && preview.transferRows.count == 3)
        // Importing the same statement again finds every row already there.
        let again = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf",
                                                  existingFingerprints: Set(statement.rows.map(\.fingerprint)))
        #expect(again.duplicateRows.count == statement.rows.count)
    }

    @Test func yearRollsBackForEarlierMonths() {
        let december = HSBCStatementParser.date(day: (31, 12), statement: (1, 2031))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        #expect(december.map { calendar.component(.year, from: $0) } == 2030)
        #expect(HSBCStatementParser.date(day: (31, 2), statement: (3, 2030)) == nil)
        #expect(HSBCStatementParser.statementDate(in: "5 October 2030")! == (10, 2030))
    }

    @Test func otherPDFsAreNotTakenForHSBC() {
        // An HSBC document without an account transaction table (e.g. an
        // investment statement) is not a bank statement.
        let investment = SyntheticHSBCPDF.make(pages: [[[(60, "Portfolio details")], [(60, "There are no holdings in the account.")], Self.footer]])
        #expect(throws: StatementImportError.unknownSource) { try StatementParserRegistry.parse(data: investment) }
        let other = SyntheticHSBCPDF.make(pages: [[Self.header, [(58, "6 Sep"), (102, "SHOP"), (430, "1.00")]]])
        #expect(throws: StatementImportError.unknownSource) { try StatementParserRegistry.parse(data: other) }
    }
}

/// Writes a minimal PDF with Helvetica (a standard font without /Widths)
/// and one text object per item, top to bottom.
enum SyntheticHSBCPDF {
    static func make(pages: [[HSBCStatementImportTests.Line]]) -> Data {
        let streams = pages.map { lines -> String in
            var content = ""
            var y = 780.0
            for line in lines {
                for item in line {
                    content += "BT\n/F1 7 Tf\n\(item.x) \(y) Td\n(\(item.text)) Tj\nET\n"
                }
                y -= 8.2
            }
            return content
        }
        var objects: [String] = []
        let kids = (0..<streams.count).map { "\(4 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(streams.count) >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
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
}
