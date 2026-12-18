import Foundation
import SwiftData
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of a JD
/// transaction-history export (preamble, header row, data rows).
struct JDStatementImportTests {
    static let header = "交易时间,商户名称,交易说明,金额,收/付款方式,交易状态,收/支,交易分类,交易订单号,商家订单号,备注"

    static func csv(_ rows: [String]) -> Data {
        let lines = [
            "导出信息：",
            "京东账号名：jd_synthetic",
            "日期区间：2030-01-01 至 2030-01-31",
            "导出时间：2030-02-01 10:00:00",
            "共\(rows.count)笔记录",
            "",
            "特别提示：",
            "1.本明细为合成测试数据。",
            "",
            header,
        ] + rows
        return Data(("\u{FEFF}" + lines.joined(separator: "\n") + "\n").utf8)
    }

    static let sampleRows = [
        "2030-01-03 12:30:05\t,合成数码店,合成耳机 黑色,199.00,测试银行储蓄卡(0000),交易成功,支出,数码电器,JD0001\t,M0001\t, ,",
        // One order paid in two charges at the same time: two rows, same order ID.
        "2030-01-04 09:00:00\t,合成超市,合成纸巾,12.30,京东白条,交易成功,支出,日用百货,JD0002\t,M0002\t, ,",
        "2030-01-04 09:00:00\t,合成超市,合成纸巾,5.00,京东白条,交易成功,支出,日用百货,JD0002\t,M0002\t, ,",
        // A fully refunded purchase (rewritten to 不计收支) and its refund share an order ID.
        "2030-01-05 10:00:00\t,合成玩具店,合成积木,88.00(已全额退款),京东白条,交易成功,不计收支,文体玩具,JD0003\t,M0003\t, ,",
        "2030-01-06 10:00:00\t,合成玩具店,退款-合成积木,88.00,京东白条,退款成功,不计收支,网购,JD0003\t,M0003\t, ,",
        // A partly refunded purchase keeps its expense row.
        "2030-01-07 10:00:00\t,合成书店,合成图书,50.00(已退款20.00),微信支付,交易成功,支出,图书文娱,JD0004\t,M0004\t, ,",
        "2030-01-08 08:00:00\t,京东白条,白条主动还款,300.00,测试银行储蓄卡(0000),还款成功,不计收支,白条,JD0005\t,/, ,",
        "2030-01-09 08:00:00\t,京东小金库,转出到测试银行,100.00,京东小金库,转出到账,不计收支,小金库,JD0006\t,/, ,",
        "2030-01-10 08:00:00\t,合成酒店,预授权,500.00,测试银行储蓄卡(0000),预授权冻结成功,不计收支,其他,JD0007\t,/, ,",
        "2030-01-11 08:00:00\t,合成商家,合成收入,30.00,余额,交易成功,收入,其他,JD0008\t,/, ,",
        "2030-01-12 08:00:00\t,合成商家,待支付订单,9.90,京东白条,等待付款,支出,日用百货,JD0009\t,/, ,",
        "2030-01-13 08:00:00\t,合成商家,合成商品,abc,京东白条,交易成功,支出,日用百货,JD0010\t,/, ,",
    ]

    @Test func parsesExportAndIsNotTakenForAlipay() throws {
        let statement = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows))
        #expect(statement.sourceID == "jd")
        #expect(statement.rows.count == 11)
        #expect(statement.errors.map(\.line) == [22])
        let first = statement.rows[0]
        #expect(first.amountMinor == 19_900 && first.direction == .outflow && first.counterparty == "合成数码店")
        #expect(first.paymentMethod == "测试银行储蓄卡(0000)" && first.sourceCategory == "数码电器")
        #expect(first.note == "合成耳机 黑色")
        #expect(statement.rows[3].amountMinor == 8_800)
        #expect(statement.rows[5].amountMinor == 5_000)
    }

    @Test func sharedOrderIDsDoNotCollapseRows() throws {
        let statement = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows))
        #expect(Set(statement.rows.map(\.fingerprint)).count == statement.rows.count)
        #expect(statement.rows.allSatisfy { !$0.isAmbiguousTwin })
        // A re-export after a refund rewrites 收/支 and status but keeps time and
        // amount, so the purchase still dedupes.
        let before = try StatementParserRegistry.parse(data: Self.csv([
            "2030-01-05 10:00:00\t,合成玩具店,合成积木,88.00,京东白条,交易成功,支出,文体玩具,JD0003\t,M0003\t, ,",
        ]))
        #expect(before.rows[0].fingerprint == statement.rows[3].fingerprint)
        // Truly identical rows (same order, time, amount) are kept apart and reviewed.
        let twins = try StatementParserRegistry.parse(data: Self.csv([Self.sampleRows[1], Self.sampleRows[1]]))
        #expect(twins.rows.map(\.isAmbiguousTwin) == [true, true])
        #expect(twins.rows[1].fingerprint == twins.rows[0].fingerprint + "#2")
    }

    @Test func statusesAndPreview() throws {
        #expect(JDStatementParser.settlement(for: "转出到账") == .settled)
        #expect(JDStatementParser.settlement(for: "还款成功") == .settled)
        #expect(JDStatementParser.settlement(for: "预授权支付成功") == .settled)
        #expect(JDStatementParser.settlement(for: "预授权冻结成功") == .failed)
        #expect(JDStatementParser.settlement(for: "预授权解冻成功") == .failed)
        #expect(JDStatementParser.settlement(for: "等待付款") == .pending)

        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.map(\.row.sourceTransactionID) == ["JD0001", "JD0002", "JD0002", "JD0004", "JD0008"])
        #expect(preview.skippedRows.map(\.row.sourceTransactionID) == ["JD0007"])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["JD0009"])
        #expect(preview.transferTypes.map(\.key) == [
            "购物|京东白条|已退款的购物", "购物|京东白条|退款", "白条|测试银行储蓄卡(0000)|白条主动还款",
            "小金库|京东小金库|转出到测试银行",
        ])
    }

    @Test func movementCategoriesAreNotFoldedIntoShopping() throws {
        let rows = [
            "2030-02-01 08:00:00\t,合成朋友,发出红包,20.00,余额,交易成功,不计收支,转账红包,JD0101\t,/, ,",
            "2030-02-02 08:00:00\t,合成朋友,收到红包,20.00,余额,交易成功,不计收支,转账红包,JD0102\t,/, ,",
            "2030-02-03 08:00:00\t,合成商家,合成说明甲,5.00,余额,交易成功,不计收支,,JD0103\t,/, ,",
            "2030-02-04 08:00:00\t,合成商家,合成说明乙,5.00,余额,交易成功,不计收支,,JD0104\t,/, ,",
            "2030-02-05 08:00:00\t,合成商家,合成说明丙,5.00,余额,交易成功,不计收支,其他,JD0105\t,/, ,",
            "2030-02-06 08:00:00\t,合成商店,合成杯子,9.00,先享后付,交易成功,不计收支,家居家装 其他网购,JD0106\t,/, ,",
            "2030-02-07 08:00:00\t,合成商店,合成碗,7.00,先享后付,交易成功,不计收支,食品酒饮,JD0107\t,/, ,",
        ]
        let keys = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(rows)),
                                                 fileName: "synthetic.csv", existingFingerprints: []).transferRows.map(\.transferTypeKey)
        // Sent and received red packets stay apart, as do uncategorized or 其他 rows with different descriptions.
        #expect(keys[0] == "转账红包|余额|发出红包" && keys[1] == "转账红包|余额|收到红包")
        #expect(keys[2] != keys[3])
        #expect(keys[4] == "其他|余额|合成说明丙")
        // Genuine shopping categories still collapse into one 购物 type.
        #expect(keys[5] == "购物|先享后付|购物（不计收支）" && keys[6] == keys[5])
    }

    @MainActor
    @Test func commitsRepaymentAsTransfer() throws {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self,
                             ImportBatch.self, ImportAccountMapping.self, ImportTransferMapping.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let ledger = Ledger(name: "合成账本")
        let bank = Account(name: "合成储蓄卡", kind: .bank, currencyCode: "CNY")
        let credit = Account(name: "合成白条", kind: .credit, currencyCode: "CNY")
        let wallet = Account(name: "合成钱包", kind: .digitalWallet, currencyCode: "CNY")
        context.insert(ledger); [bank, credit, wallet].forEach(context.insert); try context.save()
        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        let result = try StatementImportService.commit(
            preview, ledgerID: ledger.id,
            accountByMethod: ["测试银行储蓄卡(0000)": bank.id, "京东白条": credit.id, "微信支付": wallet.id, "余额": wallet.id],
            transferRoutes: ["白条|测试银行储蓄卡(0000)|白条主动还款": .init(fromAccountID: bank.id, toAccountID: credit.id)],
            applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 6)
        let rows = try context.fetch(FetchDescriptor<SumiTransaction>())
        #expect(rows.filter { $0.accountID == credit.id && $0.kind == .expense }.map(\.amountMinor).sorted() == [500, 1_230])
        let repayment = try #require(rows.first { $0.kind == .transfer })
        #expect(repayment.accountID == bank.id && repayment.destinationAccountID == credit.id && repayment.amountMinor == 30_000)
        // The fully refunded purchase and its refund were left unmapped: nothing written, net zero.
        #expect(!rows.contains { $0.amountMinor == 8_800 })
        #expect(try StatementImportService.savedMappings(sourceID: "jd", context: context).accounts["京东白条"] == credit.id)
    }

    @Test func amountParsing() {
        #expect(JDStatementParser.parseAmountMinor("12.30") == 1_230)
        #expect(JDStatementParser.parseAmountMinor("88.00(已全额退款)") == 8_800)
        #expect(JDStatementParser.parseAmountMinor("50.00(已退款20.00)") == 5_000)
        #expect(JDStatementParser.parseAmountMinor("50.00(其他)") == nil)
        #expect(JDStatementParser.parseAmountMinor("-1.00") == nil)
    }
}
