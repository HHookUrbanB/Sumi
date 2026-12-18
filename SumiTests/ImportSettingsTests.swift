import Foundation
import SwiftData
import Testing
@testable import Sumi

/// Synthetic accounts and choices only.
@MainActor
struct ImportSettingsTests {
    static func makeContext() throws -> ModelContext {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self,
                             ImportBatch.self, ImportAccountMapping.self, ImportTransferMapping.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        return ModelContext(container)
    }

    struct Seed {
        let ledger: Ledger, wallet: Account, bank: Account, category: LedgerCategory
    }

    static func seed(_ context: ModelContext) -> Seed {
        let seed = Seed(ledger: Ledger(name: "合成账本"), wallet: Account(name: "合成钱包", kind: .digitalWallet, currencyCode: "CNY"),
                        bank: Account(name: "合成储蓄卡", kind: .bank, currencyCode: "CNY"),
                        category: LedgerCategory(name: "合成理财收益", kind: .income))
        context.insert(seed.ledger); context.insert(seed.wallet); context.insert(seed.bank); context.insert(seed.category)
        return seed
    }

    static func addChoices(_ context: ModelContext, _ seed: Seed) throws {
        context.insert(ImportAccountMapping(sourceID: "alipay", methodKey: ImportAccountMapping.ledgerKey, ledgerID: seed.ledger.id))
        context.insert(ImportAccountMapping(sourceID: "alipay", methodKey: "余额", accountID: seed.wallet.id))
        context.insert(ImportTransferMapping(sourceID: "alipay", typeKey: "转账红包|余额|转出",
                                             route: StatementTransferRoute(fromAccountID: seed.wallet.id, toAccountID: seed.bank.id)))
        context.insert(ImportTransferMapping(sourceID: "alipay", typeKey: "投资理财|余额|收益发放",
                                             route: .income(accountID: seed.wallet.id, categoryID: seed.category.id)))
        try context.save()
    }

    @Test func exportsSettingsOnlyAndRoundTrips() throws {
        let context = try Self.makeContext()
        let seed = Self.seed(context)
        try Self.addChoices(context, seed)
        context.insert(SumiTransaction(kind: .expense, occurredAt: .now, amountMinor: 100, currencyCode: "CNY",
                                       ledgerID: seed.ledger.id, accountID: seed.wallet.id, counterparty: "合成商户"))
        try context.save()

        let file = try ImportSettingsService.export(context: context, now: Date(timeIntervalSince1970: 0))
        #expect(file.accountMappings.count == 2)
        #expect(file.typeChoices.count == 2)
        let data = try ImportSettingsService.encode(file)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("合成商户"))
        #expect(text.contains("\"format\" : \"sumi-import-settings\""))
        #expect(try ImportSettingsService.decode(data) == file)

        // Restoring into the same store changes nothing and duplicates nothing.
        let outcome = try ImportSettingsService.restore(file, context: context)
        #expect(outcome == ImportSettingsRestoreResult(restored: 4, skipped: []))
        #expect(try context.fetchCount(FetchDescriptor<ImportAccountMapping>()) == 2)
        #expect(try context.fetchCount(FetchDescriptor<ImportTransferMapping>()) == 2)
    }

    @Test func restoresOnAnotherDeviceByNameAndSkipsWhatIsMissing() throws {
        let source = try Self.makeContext()
        let seed = Self.seed(source)
        try Self.addChoices(source, seed)
        let file = try ImportSettingsService.export(context: source)

        // Another device: same names, new IDs, and no 合成储蓄卡.
        let target = try Self.makeContext()
        let ledger = Ledger(name: "合成账本"), wallet = Account(name: "合成钱包", kind: .digitalWallet, currencyCode: "CNY")
        let category = LedgerCategory(name: "合成理财收益", kind: .income)
        target.insert(ledger); target.insert(wallet); target.insert(category)
        // An existing choice the file also covers is overwritten, others are kept.
        target.insert(ImportAccountMapping(sourceID: "alipay", methodKey: "余额", accountID: nil))
        target.insert(ImportAccountMapping(sourceID: "jd", methodKey: "白条", accountID: wallet.id))
        try target.save()

        let outcome = try ImportSettingsService.restore(file, context: target)
        #expect(outcome.restored == 3)
        #expect(outcome.skipped == ["支付宝 · 转账红包 · 转出（余额）"])
        let saved = try StatementImportService.savedMappings(sourceID: "alipay", context: target)
        #expect(saved.ledgerID == ledger.id)
        #expect(saved.accounts == ["余额": wallet.id])
        let routes = try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: target)
        #expect(routes == ["投资理财|余额|收益发放": .income(accountID: wallet.id, categoryID: category.id)])
        #expect(try StatementImportService.savedMappings(sourceID: "jd", context: target).accounts == ["白条": wallet.id])
    }

    @Test func incomeCategoryMustBelongToTheSourceLedgerOrBeShared() throws {
        let context = try Self.makeContext()
        let seed = Self.seed(context)
        let other = Ledger(name: "合成另一个账本")
        let own = LedgerCategory(name: "合成利息", kind: .income, ledgerID: seed.ledger.id)
        let foreign = LedgerCategory(name: "合成奖金", kind: .income, ledgerID: other.id)
        context.insert(other); context.insert(own); context.insert(foreign)
        try context.save()
        let offered = ImportSettingsService.incomeCategories(try context.fetch(FetchDescriptor<LedgerCategory>()), ledgerID: seed.ledger.id)
        #expect(Set(offered.map(\.name)) == ["合成理财收益", "合成利息"])

        func choice(_ category: LedgerCategory, typeKey: String) -> ImportSettingsFile.TypeChoice {
            .init(sourceID: "alipay", typeKey: typeKey, treatment: "income",
                  fromAccount: .init(id: UUID(), name: "合成钱包"), toAccount: .init(id: UUID(), name: "合成钱包"),
                  incomeCategory: .init(id: UUID(), name: category.name))
        }
        let file = ImportSettingsFile(
            exportedAt: .now,
            accountMappings: [.init(sourceID: "alipay", paymentMethod: ImportAccountMapping.ledgerKey, account: nil,
                                    ledger: .init(id: UUID(), name: "合成账本"))],
            typeChoices: [choice(own, typeKey: "甲|余额|"), choice(foreign, typeKey: "乙|余额|"),
                          .init(sourceID: "alipay", typeKey: "丙|余额|", treatment: "transfer",
                                fromAccount: .init(id: seed.wallet.id, name: "合成钱包"),
                                toAccount: .init(id: seed.wallet.id, name: "合成钱包"))])
        let outcome = try ImportSettingsService.restore(file, context: context)
        #expect(outcome.restored == 2)
        #expect(outcome.skipped == ["支付宝 · 乙", "支付宝 · 丙"].map { $0 + "（余额）" })
        let routes = try StatementImportService.savedTransferRoutes(sourceID: "alipay", context: context)
        #expect(routes == ["甲|余额|": .income(accountID: seed.wallet.id, categoryID: own.id)])
    }

    @Test func rejectsOtherFilesAndNewerVersions() throws {
        #expect(throws: ImportSettingsService.SettingsError.self) { try ImportSettingsService.decode(Data("{\"a\":1}".utf8)) }
        var file = ImportSettingsFile(exportedAt: Date(timeIntervalSince1970: 0), accountMappings: [], typeChoices: [])
        file.version = 99
        let data = try ImportSettingsService.encode(file)
        #expect(throws: ImportSettingsService.SettingsError.self) { try ImportSettingsService.decode(data) }
    }

    @Test func titlesAreReadable() {
        #expect(ImportSettingsService.typeTitle("投资理财|余额|收益发放") == "投资理财 · 收益发放（余额）")
        #expect(ImportSettingsService.typeTitle("增值|八达通|") == "增值（八达通）")
        #expect(ImportSettingsService.sourceName("octopus") == "八达通截图")
        #expect(ImportSettingsService.sourceName("unknown") == "unknown")
        let batch = ImportBatch(sourceName: "合成", totalRows: 10, acceptedRows: 7, duplicateRows: 2, reviewRows: 1)
        #expect(ImportSettingsView.batchSummary(batch).hasSuffix("共 10 · 导入 7 · 重复 2 · 待复核 1"))
        #expect(ImportSettingsView.restoreMessage(.init(restored: 2, skipped: ["甲"])).contains("1 项在这台设备上找不到"))
    }
}
