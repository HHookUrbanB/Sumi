import Foundation
import Testing
@testable import Sumi

/// Synthetic rows only.
struct SumiCSVStatementImportTests {
    static let rows = [
        "2030-01-02 08:15,18.00,CNY,支出,餐饮,现金,早餐店,,",
        "2030-01-03,\"3,500.00\",,收入,工资,示例银行卡,示例公司,一月工资,PAY-2030-01",
        "2030-01-05 20:00,200.00,CNY,不计收支,还款,示例银行卡,示例信用卡,信用卡还款,",
        "2030/1/6,45.00,hkd,expense,交通,示例交通卡,,,",
        "2030-01-07,18.00,CNY,收入,退款,现金,早餐店,退款,",
        "2030-01-08,-5.00,CNY,支出,,现金,,,",
        "2030-02-30,5.00,CNY,支出,,现金,,,",
        "2030-01-09,5.00,CNY,其他,,现金,,,",
        "2030-01-09,5.00,EURO,支出,,现金,,,",
        "2030-01-09,5.00,CNY,支出,,,,,",
    ]

    static func data(_ rows: [String], template: String = SumiCSVStatementParser.template) -> Data {
        Data(("\u{FEFF}" + template + rows.joined(separator: "\n") + "\n").utf8)
    }

    @Test func templateRowsAreParsed() throws {
        let statement = try StatementParserRegistry.parse(data: Self.data(Self.rows))
        #expect(statement.sourceID == "sumi-csv")
        let rows = statement.rows
        #expect(rows.map(\.amountMinor) == [1_800, 350_000, 20_000, 4_500, 1_800])
        #expect(rows.map(\.direction) == [.outflow, .inflow, .neutral, .outflow, .inflow])
        #expect(rows.map(\.currencyCode) == ["CNY", "CNY", "CNY", "HKD", "CNY"])
        #expect(rows[1].sourceTransactionID == "PAY-2030-01" && rows[1].fingerprint == "sumi-csv|PAY-2030-01")
        #expect(rows[0].paymentMethod == "现金" && rows[0].counterparty == "早餐店" && rows[0].sourceCategory == "餐饮")
        // Comment lines count towards line numbers, so errors point at the real line.
        #expect(statement.errors.map(\.line) == [16, 17, 18, 19, 20])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        #expect(calendar.component(.hour, from: rows[1].occurredAt) == 12)
        #expect(calendar.component(.minute, from: rows[0].occurredAt) == 15)
    }

    @Test func previewUsesSharedRules() throws {
        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.data(Self.rows)),
                                                    fileName: "manual.csv", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.map(\.kind) == [.expense, .income, .expense, .refund])
        #expect(preview.transferTypes.map(\.key) == ["还款|示例银行卡|信用卡还款"])
        #expect(Set(preview.requiredMethodKeys) == ["现金", "示例银行卡", "示例交通卡"])
    }

    @Test func oneAccountLabelWithSeveralCurrenciesIsMappedPerCurrency() throws {
        let text = "日期,金额,币种,收支,账户\n2030-01-02,10.00,HKD,支出,钱包\n2030-01-03,2.00,USD,支出,钱包\n2030-01-04,3.00,HKD,支出,钱包\n2030-01-05,4.00,,支出,现金\n"
        let statement = try StatementParserRegistry.parse(data: Data(text.utf8))
        #expect(statement.rows.map(\.paymentMethod) == ["钱包 · HKD", "钱包 · USD", "钱包 · HKD", "现金"])
        let preview = StatementPreviewBuilder.build(statement, fileName: "manual.csv", existingFingerprints: [])
        #expect(preview.requiredMethodKeys == ["钱包 · HKD", "钱包 · USD", "现金"])
        #expect(preview.currencyCode(forMethod: "钱包 · USD") == "USD")
    }

    @Test func englishHeadersAnyOrderAndTwins() throws {
        let text = "Date,Account,Direction,Amount,Extra\n2030-01-02,Wallet,expense,1.00,x\n2030-01-02,Wallet,expense,1.00,x\n"
        let statement = try StatementParserRegistry.parse(data: Data(text.utf8))
        #expect(statement.sourceID == "sumi-csv" && statement.rows.count == 2)
        #expect(statement.rows.map(\.isAmbiguousTwin) == [true, true])
        #expect(statement.rows[0].fingerprint != statement.rows[1].fingerprint)
    }

    @Test func emptyTemplateAndOtherFiles() throws {
        #expect(throws: StatementImportError.emptyFile) { try StatementParserRegistry.parse(data: Self.data([])) }
        let url = try SumiCSVStatementParser.templateFileURL()
        let shared = try String(contentsOf: url, encoding: .utf8)
        #expect(shared.hasPrefix("\u{FEFF}") || shared.hasPrefix("#"))
        #expect(!StatementParserRegistry.supportedNames.contains(SumiCSVStatementParser.displayName))
        // A header that is not the first non-comment line is not this format.
        #expect(!SumiCSVStatementParser.canParse("标题\n日期,金额,收支,账户\n2030-01-01,1,支出,现金"))
    }
}
