import Foundation
import SwiftData
import Testing
@testable import Sumi

/// All statement content below is synthetic and only mimics the layout of an
/// Alipay export (preamble, dashed separators, header row, data rows).
struct StatementImportTests {
    static let header = "交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注,"

    static func fixture(rows: [String]) -> String {
        ([
            "------------------------------------------------------------------------------------",
            "导出信息：",
            "姓名：测试用户",
            "支付宝账户：test@example.com",
            "起始时间：[2030-01-01 00:00:00]    终止时间：[2030-01-31 23:59:59]",
            "导出交易类型：[全部]",
            "共\(rows.count)笔记录",
            "",
            "特别提示：",
            "1.本明细为合成测试数据。",
            "",
            "------------------------支付宝（中国）网络技术有限公司  电子客户回单------------------------",
            header,
        ] + rows).joined(separator: "\r\n") + "\r\n"
    }

    static let sampleRows = [
        "2030-01-03 12:30:05,餐饮美食,合成咖啡馆,syn***@example.com,拿铁\t,支出,32.50,花呗&红包,交易成功,T0001\t,M0001\t,,",
        "2030-01-04 09:00:00,收入,合成公司,/,报销款,收入,1200.00,,交易成功,T0002\t,,,",
        "2030-01-05 18:20:00,交通出行,合成出行,/,打车,支出,18.00,测试银行储蓄卡(0000),交易关闭,T0003,,,",
        "2030-01-06 08:00:00,投资理财,合成基金,/,转入,不计收支,500.00,账户余额,交易成功,T0004,,,",
        "2030-01-07 10:10:10,退款,合成商店,/,\"退款,部分\",收入,9.90,,退款成功,T0005,,备注一,",
        "2030-01-08 10:10:10,日用百货,合成超市,/,纸巾,支出,abc,花呗,交易成功,T0006,,,",
    ]

    static func gb18030(_ text: String) -> Data {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return text.data(using: encoding)!
    }

    @Test func parsesGB18030AlipayExport() throws {
        let statement = try StatementParserRegistry.parse(data: Self.gb18030(Self.fixture(rows: Self.sampleRows)))
        #expect(statement.sourceID == "alipay")
        #expect(statement.rows.count == 5)
        #expect(statement.errors.map(\.line) == [19])

        let coffee = try #require(statement.rows.first)
        #expect(coffee.amountMinor == 3_250)
        #expect(coffee.direction == .outflow)
        #expect(coffee.counterparty == "合成咖啡馆")
        #expect(coffee.note == "拿铁")
        #expect(coffee.paymentMethod == "花呗&红包")
        #expect(coffee.fingerprint == "alipay|T0001")
        #expect(coffee.line == 14)

        let refund = statement.rows[4]
        #expect(refund.note == "退款,部分 · 备注一")
        #expect(statement.rows[3].direction == .neutral)
    }

    @Test func parsesUTF8WithBOMAndDetectsUnknownFiles() throws {
        let data = Data("\u{FEFF}".utf8) + Data(Self.fixture(rows: [Self.sampleRows[0]]).utf8)
        #expect(try StatementParserRegistry.parse(data: data).rows.count == 1)
        #expect(throws: StatementImportError.unknownSource) {
            try StatementParserRegistry.parse(data: Data("a,b,c\n1,2,3\n".utf8))
        }
    }

    @Test func fingerprintFallsBackToContentHash() {
        let date = Date(timeIntervalSince1970: 1_900_000_000)
        let a = StatementFingerprint.make(sourceID: "alipay", transactionID: " ", occurredAt: date, amountMinor: 100,
                                          direction: .outflow, counterparty: "x")
        let b = StatementFingerprint.make(sourceID: "alipay", transactionID: "", occurredAt: date, amountMinor: 100,
                                          direction: .outflow, counterparty: "x")
        let c = StatementFingerprint.make(sourceID: "alipay", transactionID: "", occurredAt: date, amountMinor: 101,
                                          direction: .outflow, counterparty: "x")
        #expect(a == b)
        #expect(a != c)
        #expect(a.hasPrefix("alipay|h:"))
    }

    @Test func previewClassifiesRows() throws {
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: Self.sampleRows + [Self.sampleRows[0]]))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv",
                                                    existingFingerprints: ["alipay|T0002"])
        #expect(preview.newRows.map(\.row.sourceTransactionID) == ["T0001", "T0004", "T0005"])
        #expect(preview.newRows.map(\.kind) == [.expense, .transfer, .refund])
        #expect(preview.incomeExpenseRows.map(\.row.sourceTransactionID) == ["T0001", "T0005"])
        #expect(preview.transferRows.map(\.transferTypeKey) == ["投资理财|账户余额|转入"])
        #expect(preview.duplicateRows.map(\.row.sourceTransactionID) == ["T0002", "T0001"])
        #expect(preview.uncertainRows.isEmpty)
        #expect(preview.skippedRows.map(\.row.sourceTransactionID) == ["T0003"])
        #expect(preview.errors.count == 1)
        #expect(preview.requiredMethodKeys == ["花呗", ""])
    }

    @MainActor
    @Test func bothSidesOfAMergedTransferAreRecognised() throws {
        let (container, ledger, credit, wallet, _) = try Self.store()
        let context = container.mainContext
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: Self.sampleRows))
        let stale = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: [])
        for (first, second) in [("other|1", "alipay|T0001"), (nil, "alipay|T0002")] as [(String?, String)] {
            let transfer = SumiTransaction(kind: .transfer, occurredAt: .now, amountMinor: 1, currencyCode: "CNY",
                                           ledgerID: ledger.id, accountID: wallet.id, destinationAccountID: credit.id,
                                           sourceFingerprint: first)
            transfer.destinationSourceFingerprint = second
            context.insert(transfer)
        }
        try context.save()
        let existing = try StatementImportService.existingFingerprints(in: context)
        #expect(existing == ["other|1", "alipay|T0001", "alipay|T0002"])
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: existing)
        #expect(Set(preview.duplicateRows.map(\.row.sourceTransactionID)) == ["T0001", "T0002"])
        // A preview made before the merge cannot write them either.
        let result = try StatementImportService.commit(stale, ledgerID: ledger.id, accountByMethod: ["花呗": credit.id, "": wallet.id],
                                                       applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 1 && result.skippedDuplicates == 2)
    }

    @MainActor
    @Test func commitWritesOnlyNewRowsAndIsIdempotent() throws {
        let (container, ledger, credit, wallet, food) = try Self.store()
        let context = container.mainContext
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: Self.sampleRows))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv",
            existingFingerprints: try StatementImportService.existingFingerprints(in: context))
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)

        #expect(throws: StatementImportError.self) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: ["花呗": credit.id],
                                                  applyCategorySuggestions: true, context: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)

        let mapping = ["花呗": credit.id, "": wallet.id]
        let result = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: mapping,
                                                       applyCategorySuggestions: true, context: context)
        #expect(result.inserted == 3)
        #expect(result.leftForReview == 2)
        let rows = try context.fetch(FetchDescriptor<SumiTransaction>())
        let coffee = try #require(rows.first { $0.sourceFingerprint == "alipay|T0001" })
        #expect(coffee.kind == .expense && coffee.accountID == credit.id && coffee.categoryID == food.id)
        #expect(rows.first { $0.sourceFingerprint == "alipay|T0002" }?.kind == .income)
        #expect(rows.first { $0.sourceFingerprint == "alipay|T0005" }?.accountID == wallet.id)
        let batch = try #require(try context.fetch(FetchDescriptor<ImportBatch>()).first)
        #expect(batch.acceptedRows == 3 && batch.reviewRows == 2)

        let saved = try StatementImportService.savedMappings(sourceID: "alipay", context: context)
        #expect(saved.ledgerID == ledger.id)
        #expect(saved.accounts == mapping)

        let again = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv",
            existingFingerprints: try StatementImportService.existingFingerprints(in: context))
        #expect(again.incomeExpenseRows.isEmpty)
        // The transfer type had no route, so its row was not written and stays new.
        #expect(again.transferRows.map(\.row.sourceTransactionID) == ["T0004"])
        #expect(again.duplicateRows.count == 3)
        #expect(throws: StatementImportError.nothingToImport) {
            _ = try StatementImportService.commit(again, ledgerID: ledger.id, accountByMethod: mapping,
                                                  applyCategorySuggestions: true, context: context)
        }
        // A stale preview (built before the first commit) cannot duplicate rows.
        #expect(throws: StatementImportError.nothingToImport) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: mapping,
                                                  applyCategorySuggestions: false, context: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<ImportBatch>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 3)
    }

    static let transferRows = [
        "2030-02-01 03:00:00,投资理财,合成基金A,/,余额宝-2030.01.31-收益发放,不计收支,0.12,,交易成功,X0001,,,",
        "2030-02-02 03:00:00,投资理财,合成基金A,/,余额宝-2030.02.01-收益发放,不计收支,0.13,,交易成功,X0002,,,",
        "2030-02-03 09:00:00,投资理财,合成基金B,/,余额宝-自动转入,不计收支,100.00,测试银行储蓄卡(0000),交易成功,X0003,,,",
        "2030-02-04 09:00:00,信用借还,花呗,/,花呗主动还款-2030年01月账单,不计收支,50.00,余额宝,还款成功,X0004,,,",
        "2030-02-05 09:00:00,退款,合成商店甲,/,退款-商品甲,不计收支,8.00,余额宝,退款成功,X0005,,,",
        "2030-02-06 09:00:00,退款,合成商店乙,/,退款-商品乙,不计收支,9.00,余额宝,退款成功,X0006,,,",
        "2030-02-07 09:00:00,投资理财,合成基金B,/,余额宝-自动转入,不计收支,20.00,测试银行储蓄卡(0000),交易关闭,X0007,,,",
        "2030-02-08 12:00:00,餐饮美食,合成面馆,/,午餐,支出,15.00,余额宝,交易成功,X0008,,,",
    ]

    @Test func neutralRowsAreGroupedIntoTransferTypes() throws {
        let preview = StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: Self.transferRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        let types = preview.transferTypes
        #expect(types.map(\.key) == ["投资理财||余额宝", "投资理财|测试银行储蓄卡(0000)|余额宝-自动转入",
                                     "信用借还|余额宝|花呗主动还款", "退款|余额宝|退款"])
        #expect(types.map(\.count) == [2, 1, 1, 2])
        #expect(types[0].totalMinor == 25)
        #expect(types[0].label == "投资理财 · 未注明付款方式 · 余额宝")
        // Closed rows stay skipped; ordinary spending keeps its payment-method mapping.
        #expect(preview.skippedRows.map(\.row.sourceTransactionID) == ["X0007"])
        #expect(preview.requiredMethodKeys == ["余额宝"])
        #expect(preview.unroutedTransferCount(routes: [:]) == 6)

        // Spending paid from a shared pocket groups by category and method only;
        // refunds group together whatever the product.
        let pocket = try AlipayStatementParser.parse(Self.fixture(rows: [
            "2030-02-09 12:00:00,餐饮美食,合成面馆,/,午餐 套餐A,不计收支,15.00,合成小荷包,交易成功,Y0001,,,",
            "2030-02-10 12:00:00,餐饮美食,合成饭店,/,晚餐 2 人,不计收支,40.00,合成小荷包,交易成功,Y0002,,,",
            "2030-02-11 12:00:00,交通出行,合成铁路,/,退款-车票,不计收支,30.00,余额宝,交易成功,Y0003,,,",
        ]))
        let pocketTypes = StatementPreviewBuilder.build(pocket, fileName: "synthetic.csv", existingFingerprints: []).transferTypes
        #expect(pocketTypes.map(\.key) == ["餐饮美食|合成小荷包|", "交通出行|余额宝|退款"])
        #expect(pocketTypes.map(\.label) == ["餐饮美食 · 合成小荷包", "交通出行 · 余额宝 · 退款"])
    }

    @Test func uncategorizedNeutralRowsKeepTheirDescription() throws {
        let rows = [
            "2030-02-12 09:00:00,,合成基金,/,余额宝-转入,不计收支,10.00,账户余额,交易成功,Z0001,,,",
            "2030-02-13 09:00:00,,合成基金,/,余额宝-转出到余额,不计收支,10.00,账户余额,交易成功,Z0002,,,",
            "2030-02-14 09:00:00,,合成基金,/,余额宝-转入,不计收支,20.00,账户余额,交易成功,Z0003,,,",
            "2030-02-15 09:00:00,合成新分类,合成基金,/,余额宝-转入,不计收支,20.00,账户余额,交易成功,Z0004,,,",
            "2030-02-16 09:00:00,合成新分类,合成基金,/,余额宝-转出到余额,不计收支,20.00,账户余额,交易成功,Z0005,,,",
        ]
        let preview = StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: rows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        let keys = preview.transferRows.map(\.transferTypeKey)
        #expect(keys[0] != keys[1])
        #expect(keys[0] == keys[2])
        #expect(keys[0] == "|账户余额|余额宝-转入")
        #expect(keys[3] != keys[4])
        #expect(preview.transferTypes.count == 4)
    }

    @MainActor
    @Test func routedTransferTypesBecomeTransfersAndAreRemembered() throws {
        let (container, ledger, credit, wallet, _) = try Self.store()
        let context = container.mainContext
        let bank = Account(name: "合成储蓄卡", kind: .bank, currencyCode: "CNY")
        let fund = Account(name: "合成货币基金", kind: .digitalWallet, currencyCode: "CNY")
        let hkd = Account(name: "合成港币账户", kind: .bank, currencyCode: "HKD")
        [bank, fund, hkd].forEach(context.insert); try context.save()
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: Self.transferRows))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: [])
        let autoIn = "投资理财|测试银行储蓄卡(0000)|余额宝-自动转入"
        let repay = "信用借还|余额宝|花呗主动还款"
        let methods = ["余额宝": fund.id]

        #expect(throws: StatementImportError.invalidTransferRoute(StatementTransferTypeKey.label(for: autoIn))) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
                transferRoutes: [autoIn: .init(fromAccountID: bank.id, toAccountID: bank.id)],
                applyCategorySuggestions: false, context: context)
        }
        #expect(throws: StatementImportError.currencyMismatch("CNY")) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
                transferRoutes: [autoIn: .init(fromAccountID: hkd.id, toAccountID: fund.id)],
                applyCategorySuggestions: false, context: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)

        let routes: [String: StatementTransferRoute] = [
            autoIn: .init(fromAccountID: bank.id, toAccountID: fund.id),
            repay: .init(fromAccountID: fund.id, toAccountID: credit.id),
        ]
        let result = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
                                                       transferRoutes: routes, applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 3)
        #expect(result.leftForReview == 4) // two yield rows and two refunds have no route
        let all = try context.fetch(FetchDescriptor<SumiTransaction>())
        let transfer = try #require(all.first { $0.sourceFingerprint == "alipay|X0003" })
        #expect(transfer.kind == .transfer)
        #expect(transfer.accountID == bank.id && transfer.destinationAccountID == fund.id)
        #expect(transfer.amountMinor == 10_000 && transfer.currencyCode == "CNY")
        #expect(transfer.balanceEffectMinor(for: bank.id) == -10_000)
        #expect(transfer.balanceEffectMinor(for: fund.id) == 10_000)
        let repayment = try #require(all.first { $0.sourceFingerprint == "alipay|X0004" })
        #expect(repayment.kind == .transfer && repayment.destinationAccountID == credit.id)
        // Transfers never show up as income or expense.
        #expect(all.filter { $0.kind == .income || $0.kind == .refund }.isEmpty)
        #expect(all.filter { $0.kind == .expense }.map(\.sourceFingerprint) == ["alipay|X0008"])
        #expect(!all.contains { $0.accountID == wallet.id })

        #expect(try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context) == routes)

        // Re-importing the same file: routed rows are duplicates, unrouted ones stay new.
        let again = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv",
            existingFingerprints: try StatementImportService.existingFingerprints(in: context))
        #expect(Set(again.duplicateRows.map(\.row.sourceTransactionID)) == ["X0003", "X0004", "X0008"])
        #expect(again.transferRows.count == 4)
        #expect(throws: StatementImportError.nothingToImport) {
            _ = try StatementImportService.commit(again, ledgerID: ledger.id, accountByMethod: methods,
                                                  applyCategorySuggestions: false, context: context)
        }

        // Routing the refunds later imports only them, and leaves the other saved routes alone.
        let refunds = "退款|余额宝|退款"
        let late = try StatementImportService.commit(again, ledgerID: ledger.id, accountByMethod: methods,
            transferRoutes: [refunds: .init(fromAccountID: wallet.id, toAccountID: fund.id)],
            applyCategorySuggestions: false, context: context)
        #expect(late.inserted == 2)
        let saved = try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context)
        #expect(saved[autoIn] == routes[autoIn] && saved[refunds] != nil)
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 5)
    }

    @MainActor
    @Test func aTypeCanBeRecordedAsIncome() throws {
        let (container, ledger, _, _, _) = try Self.store()
        let context = container.mainContext
        let fund = Account(name: "合成货币基金", kind: .digitalWallet, currencyCode: "CNY")
        let hkd = Account(name: "合成港币账户", kind: .bank, currencyCode: "HKD")
        let otherLedger = Ledger(name: "合成另一个账本")
        let foreign = LedgerCategory(name: "其他收入", kind: .income, ledgerID: otherLedger.id)
        [fund, hkd].forEach(context.insert); context.insert(otherLedger); context.insert(foreign); try context.save()
        let yield = "投资理财||余额宝"
        let preview = StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: Self.transferRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        let methods = ["余额宝": fund.id]

        #expect(throws: StatementImportError.currencyMismatch("CNY")) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
                transferRoutes: [yield: .income(accountID: hkd.id)], applyCategorySuggestions: false, context: context)
        }
        #expect(throws: StatementImportError.changedSinceReview) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
                transferRoutes: [yield: .income(accountID: fund.id, categoryID: foreign.id)],
                applyCategorySuggestions: false, context: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)

        // No default income category yet: one is created in the target ledger.
        let result = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: methods,
            transferRoutes: [yield: .income(accountID: fund.id)], applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 3) // two yield rows + one spending row
        let created = try context.fetch(FetchDescriptor<LedgerCategory>()).filter {
            $0.name == StatementImportService.defaultIncomeCategoryName
        }
        #expect(created.count == 1)
        #expect(created.first?.kind == .income && created.first?.ledgerID == ledger.id)
        let incomes = try context.fetch(FetchDescriptor<SumiTransaction>()).filter { $0.kind == .income }
        #expect(incomes.count == 2)
        #expect(incomes.allSatisfy { $0.accountID == fund.id && $0.categoryID == created.first?.id
            && $0.destinationAccountID == nil && $0.currencyCode == "CNY" })
        #expect(incomes.map(\.amountMinor).sorted() == [12, 13])
        #expect(incomes.reduce(0) { $0 + $1.balanceEffectMinor(for: fund.id) } == 25)

        let saved = try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context)
        #expect(saved[yield] == .income(accountID: fund.id))
        #expect(saved[yield]?.isIncome == true)

        // A later file reuses the remembered choice and the existing category.
        let later = try AlipayStatementParser.parse(Self.fixture(rows: [
            "2030-03-01 03:00:00,投资理财,合成基金A,/,余额宝-2030.02.28-收益发放,不计收支,0.20,,交易成功,X0201,,,",
        ]))
        let next = try StatementImportService.commit(
            StatementPreviewBuilder.build(later, fileName: "later.csv",
                existingFingerprints: try StatementImportService.existingFingerprints(in: context)),
            ledgerID: ledger.id, accountByMethod: [:], transferRoutes: saved, applyCategorySuggestions: false, context: context)
        #expect(next.inserted == 1)
        #expect(try context.fetch(FetchDescriptor<LedgerCategory>()).filter {
            $0.name == StatementImportService.defaultIncomeCategoryName }.count == 1)

        // Switching the type back to a transfer overwrites the remembered choice.
        let switched = try AlipayStatementParser.parse(Self.fixture(rows: [
            "2030-03-02 03:00:00,投资理财,合成基金A,/,余额宝-2030.03.01-收益发放,不计收支,0.21,,交易成功,X0202,,,",
        ]))
        let bank = Account(name: "合成储蓄卡", kind: .bank, currencyCode: "CNY")
        context.insert(bank); try context.save()
        _ = try StatementImportService.commit(
            StatementPreviewBuilder.build(switched, fileName: "switched.csv", existingFingerprints: []),
            ledgerID: ledger.id, accountByMethod: [:],
            transferRoutes: [yield: .init(fromAccountID: bank.id, toAccountID: fund.id)],
            applyCategorySuggestions: false, context: context)
        let updated = try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context)[yield]
        #expect(updated == StatementTransferRoute(fromAccountID: bank.id, toAccountID: fund.id))
        #expect(updated?.incomeCategoryID == nil)
    }

    @MainActor
    @Test func incomeUsesAnExistingOrChosenCategory() throws {
        let (container, ledger, _, wallet, _) = try Self.store()
        let context = container.mainContext
        let shared = LedgerCategory(name: StatementImportService.defaultIncomeCategoryName, kind: .income)
        let bonus = LedgerCategory(name: "其他收入", kind: .income, ledgerID: ledger.id)
        context.insert(shared); context.insert(bonus); try context.save()
        let yield = "投资理财||余额宝"
        let rows = Array(Self.transferRows.prefix(2))
        let first = try StatementImportService.commit(
            StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: [rows[0]])),
                                          fileName: "a.csv", existingFingerprints: []),
            ledgerID: ledger.id, accountByMethod: [:], transferRoutes: [yield: .income(accountID: wallet.id)],
            applyCategorySuggestions: false, context: context)
        #expect(first.inserted == 1)
        _ = try StatementImportService.commit(
            StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: [rows[1]])),
                                          fileName: "b.csv", existingFingerprints: []),
            ledgerID: ledger.id, accountByMethod: [:],
            transferRoutes: [yield: .income(accountID: wallet.id, categoryID: bonus.id)],
            applyCategorySuggestions: false, context: context)
        let all = try context.fetch(FetchDescriptor<SumiTransaction>()).sorted { $0.occurredAt < $1.occurredAt }
        #expect(all.map(\.categoryID) == [shared.id, bonus.id])
        #expect(try context.fetchCount(FetchDescriptor<LedgerCategory>()) == 3)
        #expect(try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context)[yield]?.incomeCategoryID == bonus.id)
    }

    @MainActor
    @Test func clearingATransferTypeForgetsItsRoute() throws {
        let (container, ledger, credit, wallet, _) = try Self.store()
        let context = container.mainContext
        let first = try AlipayStatementParser.parse(Self.fixture(rows: [Self.transferRows[3]]))
        let repay = "信用借还|余额宝|花呗主动还款"
        _ = try StatementImportService.commit(
            StatementPreviewBuilder.build(first, fileName: "a.csv", existingFingerprints: []),
            ledgerID: ledger.id, accountByMethod: [:],
            transferRoutes: [repay: .init(fromAccountID: wallet.id, toAccountID: credit.id)],
            applyCategorySuggestions: false, context: context)
        #expect(try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context).count == 1)

        // A later file has the same type plus a spending row; the user clears the type.
        let next = "2030-03-04 09:00:00,信用借还,花呗,/,花呗主动还款-2030年02月账单,不计收支,60.00,余额宝,还款成功,X0104,,,"
        let spend = "2030-03-05 12:00:00,餐饮美食,合成面馆,/,午餐,支出,15.00,余额宝,交易成功,X0105,,,"
        let second = try AlipayStatementParser.parse(Self.fixture(rows: [next, spend]))
        let result = try StatementImportService.commit(
            StatementPreviewBuilder.build(second, fileName: "b.csv", existingFingerprints: []),
            ledgerID: ledger.id, accountByMethod: ["余额宝": wallet.id], applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 1 && result.leftForReview == 1)
        #expect(try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context).isEmpty)
    }

    @Test func pendingStatusesGoToReview() throws {
        let rows = [
            "2030-01-03 12:30:05,餐饮美食,合成咖啡馆,/,拿铁,支出,32.50,花呗,待付款,P0001,,,",
            "2030-01-03 12:31:05,餐饮美食,合成咖啡馆,/,拿铁,支出,32.50,花呗,进行中,P0002,,,",
            "2030-01-03 12:32:05,收入,合成公司,/,款项,收入,10.00,,等待对方确认收货,P0003,,,",
            "2030-01-03 12:33:05,餐饮美食,合成咖啡馆,/,拿铁,支出,32.50,花呗,,P0004,,,",
            "2030-01-03 12:34:05,餐饮美食,合成咖啡馆,/,拿铁,支出,32.50,花呗,支付成功,P0005,,,",
        ]
        let preview = StatementPreviewBuilder.build(try AlipayStatementParser.parse(Self.fixture(rows: rows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["P0001", "P0002", "P0003", "P0004"])
        #expect(preview.newRows.map(\.row.sourceTransactionID) == ["P0005"])
    }

    @Test func identicalRowsWithoutOrderIDAreKeptApartAndReviewed() throws {
        let twin = "2030-01-03 12:30:00,交通出行,合成公交,/,车费,支出,2.00,花呗,交易成功,,,,"
        let single = "2030-01-03 13:00:00,交通出行,合成公交,/,车费,支出,2.00,花呗,交易成功,,,,"
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: [twin, twin, single]))
        let fingerprints = statement.rows.map(\.fingerprint)
        #expect(Set(fingerprints).count == 3)
        #expect(fingerprints[1] == fingerprints[0] + "#2")
        #expect(statement.rows.map(\.isAmbiguousTwin) == [true, true, false])

        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.uncertainRows.count == 2)
        #expect(preview.newRows.count == 1)
        // The unambiguous row's fingerprint is stable across re-exports.
        let again = try AlipayStatementParser.parse(Self.fixture(rows: [single]))
        #expect(again.rows[0].fingerprint == fingerprints[2])
    }

    @MainActor
    @Test func currencyMismatchIsRejectedAndStatementCurrencyKept() throws {
        let (container, ledger, credit, wallet, _) = try Self.store()
        let context = container.mainContext
        let hkd = Account(name: "合成港币账户", kind: .bank, currencyCode: "HKD")
        context.insert(hkd); try context.save()
        let statement = try AlipayStatementParser.parse(Self.fixture(rows: Array(Self.sampleRows.prefix(2))))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.currencyCode(forMethod: "花呗") == "CNY")
        #expect(throws: StatementImportError.currencyMismatch("CNY")) {
            _ = try StatementImportService.commit(preview, ledgerID: ledger.id,
                                                  accountByMethod: ["花呗": hkd.id, "": wallet.id],
                                                  applyCategorySuggestions: false, context: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<ImportBatch>()) == 0)
        _ = try StatementImportService.commit(preview, ledgerID: ledger.id,
                                              accountByMethod: ["花呗": credit.id, "": wallet.id],
                                              applyCategorySuggestions: false, context: context)
        #expect(try context.fetch(FetchDescriptor<SumiTransaction>()).allSatisfy { $0.currencyCode == "CNY" })
    }

    @Test func categorySuggestionPrefersLedgerCategories() {
        let ledgerID = UUID()
        let global = LedgerCategory(name: "餐饮", kind: .expense)
        let local = LedgerCategory(name: "餐饮", kind: .expense, ledgerID: ledgerID)
        let other = LedgerCategory(name: "餐饮", kind: .expense, ledgerID: UUID())
        let pick = StatementCategorySuggester.suggest(sourceCategory: "餐饮美食", kind: .expense,
                                                      categories: [other, global, local], ledgerID: ledgerID)
        #expect(pick?.id == local.id)
        #expect(StatementCategorySuggester.suggest(sourceCategory: "餐饮美食", kind: .refund,
                                                   categories: [local], ledgerID: ledgerID) == nil)
    }

    @Test func amountParsing() {
        #expect(AlipayStatementParser.parseAmountMinor("1,234.5") == 123_450)
        #expect(AlipayStatementParser.parseAmountMinor("0.01") == 1)
        #expect(AlipayStatementParser.parseAmountMinor("-1.00") == nil)
        #expect(AlipayStatementParser.parseAmountMinor("1.234") == nil)
    }

    @MainActor
    static func store() throws -> (ModelContainer, Ledger, Account, Account, LedgerCategory) {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self,
                             ImportBatch.self, ImportAccountMapping.self, ImportTransferMapping.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let ledger = Ledger(name: "合成账本")
        let credit = Account(name: "合成信用", kind: .credit, currencyCode: "CNY")
        let wallet = Account(name: "合成钱包", kind: .digitalWallet, currencyCode: "CNY")
        let food = LedgerCategory(name: "餐饮", kind: .expense, ledgerID: ledger.id)
        [ledger].forEach(container.mainContext.insert)
        [credit, wallet].forEach(container.mainContext.insert)
        container.mainContext.insert(food)
        try container.mainContext.save()
        return (container, ledger, credit, wallet, food)
    }
}
