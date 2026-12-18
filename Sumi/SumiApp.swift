//
//  SumiApp.swift
//  Sumi
//

import SwiftUI
import SwiftData

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { switch self { case .system: "跟随系统"; case .light: "浅色"; case .dark: "深色" } }
    var colorScheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}

enum SumiUITestStore {
    static var isDiskBacked: Bool { ProcessInfo.processInfo.arguments.contains("--ui-testing-disk") }
    static var directory: URL? {
        guard isDiskBacked, let token = ProcessInfo.processInfo.environment["SUMI_UI_TEST_STORE_TOKEN"], !token.isEmpty else { return nil }
        return URL.applicationSupportDirectory.appending(path: "SumiUITests/\(token)", directoryHint: .isDirectory)
    }
}

@main
struct SumiApp: App {
    @AppStorage("appAppearance") private var appAppearance = AppAppearance.system.rawValue
    var sharedModelContainer: ModelContainer = {
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        let schema = Schema([
            Ledger.self,
            Account.self,
            LedgerCategory.self,
            SumiTag.self,
            SumiTransaction.self,
            ImportBatch.self,
            CryptoAccount.self,
            CryptoTransaction.self,
            YieldConfiguration.self,
            YieldReviewRecord.self,
            CreditPaymentAllocation.self,
            ImportEvidenceRecord.self,
            CategoryAssignmentBackup.self,
            CreditStatementConfirmation.self,
            OctopusCardProfile.self,
            TransactionReviewRecord.self,
            CategoryAliasRecord.self,
            CategoryMergeRecord.self,
            CategoryRenameRecord.self,
            LoanCase.self,
            LoanPayment.self,
            RecoveryLink.self,
            CommuteTemplate.self,
            CommutePosting.self,
            TransactionComponent.self,
            LinkedCashAdjustment.self,
            InstallmentPlan.self,
            InstallmentPlanRevision.self,
            ImportAccountMapping.self,
            ImportTransferMapping.self,
        ])
        let modelConfiguration: ModelConfiguration
        if let directory = SumiUITestStore.directory {
            if ProcessInfo.processInfo.arguments.contains("--reset-ui-test-store") { try? FileManager.default.removeItem(at: directory) }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            modelConfiguration = ModelConfiguration("SumiUITestMain", schema: schema, url: directory.appending(path: "main.store"))
        } else {
            modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: isUITesting)
        }

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(AppAppearance(rawValue: appAppearance)?.colorScheme)
        }
        .modelContainer(sharedModelContainer)
    }
}

@MainActor
enum SumiSyntheticFixture {
    static func insertIfNeeded(into context: ModelContext) throws {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--ui-testing"), arguments.contains("--synthetic-fixture") else { return }
        guard try context.fetchCount(FetchDescriptor<Ledger>()) == 0 else { return }

        let personal = Ledger(id: uuid("00000000-0000-0000-0000-000000000101"), name: "个人账本")
        let travel = Ledger(id: uuid("00000000-0000-0000-0000-000000000102"), name: "旅行账本")
        let cnyAccount = Account(id: uuid("00000000-0000-0000-0000-000000000201"), name: "测试人民币账户", kind: .bank, currencyCode: "CNY")
        let cnyWallet = Account(id: uuid("00000000-0000-0000-0000-000000000202"), name: "测试钱包", kind: .digitalWallet, currencyCode: "CNY")
        let usdAccount = Account(id: uuid("00000000-0000-0000-0000-000000000203"), name: "测试美元账户", kind: .bank, currencyCode: "USD")
        let foodA = LedgerCategory(id: uuid("00000000-0000-0000-0000-000000000301"), name: "餐饮", kind: .expense)
        let foodB = LedgerCategory(id: uuid("00000000-0000-0000-0000-000000000302"), name: "餐饮", kind: .expense)
        [personal, travel].forEach(context.insert)
        [cnyAccount, cnyWallet, usdAccount].forEach(context.insert)
        [foodA, foodB].forEach(context.insert)

        let calendar = Calendar(identifier: .gregorian)
        func daysAgo(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: .now) ?? .now }
        let rows = [
            SumiTransaction(id: uuid("00000000-0000-0000-0000-000000000401"), kind: .expense, occurredAt: daysAgo(2), amountMinor: 12_345, currencyCode: "CNY", ledgerID: personal.id, accountID: cnyAccount.id, categoryID: foodA.id, counterparty: "测试咖啡店", note: "可编辑样本"),
            SumiTransaction(id: uuid("00000000-0000-0000-0000-000000000402"), kind: .expense, occurredAt: daysAgo(3), amountMinor: 6_789, currencyCode: "CNY", ledgerID: travel.id, accountID: cnyWallet.id, categoryID: foodB.id, counterparty: "测试旅行餐厅"),
            SumiTransaction(id: uuid("00000000-0000-0000-0000-000000000403"), kind: .expense, occurredAt: daysAgo(4), amountMinor: 4_567, currencyCode: "USD", ledgerID: travel.id, accountID: usdAccount.id, categoryID: foodB.id, counterparty: "Test USD Cafe"),
            SumiTransaction(id: uuid("00000000-0000-0000-0000-000000000404"), kind: .expense, occurredAt: daysAgo(60), amountMinor: 99_900, currencyCode: "CNY", ledgerID: personal.id, accountID: cnyAccount.id, categoryID: foodA.id, counterparty: "测试范围外交易")
        ]
        rows.forEach(context.insert)
        try context.save()
    }

    private static func uuid(_ value: String) -> UUID { UUID(uuidString: value)! }
}
