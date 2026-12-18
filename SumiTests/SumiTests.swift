//
//  SumiTests.swift
//  SumiTests
//

import Foundation
import SwiftData
import Testing
@testable import Sumi

struct SumiTests {

    private enum SimulatedSettlementFailure: Error { case afterMainSave }

    @Test func renamingCategoryKeepsTransactionLink() {
        let category = LedgerCategory(name: "Coffee", kind: .expense)
        let transaction = SumiTransaction(kind: .expense, occurredAt: .now, amountMinor: 3_990, currencyCode: "HKD", ledgerID: UUID(), accountID: UUID(), categoryID: category.id)

        category.name = "Coffee & Drinks"

        #expect(transaction.categoryID == category.id)
        #expect(category.name == "Coffee & Drinks")
    }

    @Test func transferKeepsBothAccounts() {
        let sourceAccountID = UUID()
        let destinationAccountID = UUID()
        let transfer = SumiTransaction(kind: .transfer, occurredAt: .now, amountMinor: 50_000, currencyCode: "CNY", ledgerID: UUID(), accountID: sourceAccountID, destinationAccountID: destinationAccountID, transferGroupID: UUID())

        #expect(transfer.kind == .transfer)
        #expect(transfer.accountID == sourceAccountID)
        #expect(transfer.destinationAccountID == destinationAccountID)
        #expect(transfer.signedAmountMinor == -50_000)
    }

    @Test func sameAccountTransferHasZeroBalanceEffect() {
        let accountID = UUID()
        let transfer = SumiTransaction(
            kind: .transfer,
            occurredAt: .now,
            amountMinor: 125_000,
            currencyCode: "CNY",
            ledgerID: UUID(),
            accountID: accountID,
            destinationAccountID: accountID,
            transferGroupID: UUID()
        )

        #expect(transfer.balanceEffectMinor(for: accountID) == 0)
    }

    @Test func incomeAndExpenseHaveOppositeBalanceEffects() {
        let ledgerID = UUID()
        let accountID = UUID()
        let income = SumiTransaction(kind: .income, occurredAt: .now, amountMinor: 12_300, currencyCode: "HKD", ledgerID: ledgerID, accountID: accountID)
        let expense = SumiTransaction(kind: .expense, occurredAt: .now, amountMinor: 2_300, currencyCode: "HKD", ledgerID: ledgerID, accountID: accountID)

        #expect(income.signedAmountMinor == 12_300)
        #expect(expense.signedAmountMinor == -2_300)
        #expect(income.signedAmountMinor + expense.signedAmountMinor == 10_000)
    }

    @Test func userAnchorStartsAtItsDateAndIncludesLaterTransactions() {
        let cutoff = date(2030, 3, 1, 12)
        let account = Account(name: "合成银行卡", kind: .bank, currencyCode: "CNY",
                              balanceAnchorMinor: 50_000, balanceAnchorDate: cutoff,
                              balanceAnchorSource: VerifiedBalanceAnchors.userEnteredSource)
        let before = SumiTransaction(kind: .income, occurredAt: date(2030, 2, 1, 12), amountMinor: 1_000,
                                     currencyCode: "CNY", ledgerID: UUID(), accountID: account.id)
        let after = SumiTransaction(kind: .income, occurredAt: date(2030, 3, 2, 12), amountMinor: 20_000,
                                    currencyCode: "CNY", ledgerID: UUID(), accountID: account.id)
        let snapshot = VerifiedBalanceAnchors.snapshot(for: account, transactions: [before, after])

        #expect(VerifiedBalanceAnchors.effectiveDate(for: account) == cutoff)
        #expect(snapshot.postAnchorMinor == 20_000)
        #expect(snapshot.currentMinor == 70_000)
        #expect(snapshot.rawMinor == 21_000)
    }

    @Test func legacyAnchorSourceUsesFixedCutoff() {
        let account = Account(name: "合成旧账户", kind: .bank, currencyCode: "CNY",
                              balanceAnchorMinor: 10_000, balanceAnchorDate: .now,
                              balanceAnchorSource: VerifiedBalanceAnchors.legacySourceName)
        #expect(VerifiedBalanceAnchors.effectiveDate(for: account) == VerifiedBalanceAnchors.legacyVerifiedThrough)
    }

    @Test func accountWithoutAnchorUsesRawBalance() {
        let account = Account(name: "合成钱包", kind: .digitalWallet, currencyCode: "CNY", historicalOpeningMinor: 500)
        let expense = SumiTransaction(kind: .expense, occurredAt: .now, amountMinor: 200,
                                      currencyCode: "CNY", ledgerID: UUID(), accountID: account.id)
        let snapshot = VerifiedBalanceAnchors.snapshot(for: account, transactions: [expense])
        #expect(VerifiedBalanceAnchors.effectiveDate(for: account) == nil)
        #expect(snapshot.currentMinor == 300)
    }

    @Test func historyCoverageFollowsAccountFlag() {
        let account = Account(name: "合成储值卡", kind: .digitalWallet, currencyCode: "HKD")
        #expect(!VerifiedHistoryCoverage.resolve(account: account, importBatches: [], transactions: []).isComplete)
        account.isHistoryVerifiedComplete = true
        #expect(VerifiedHistoryCoverage.resolve(account: account, importBatches: [], transactions: []).isComplete)
    }

    @Test func prepaidCreditFlagChangesBalanceLabel() {
        let card = Account(name: "合成信用卡", kind: .credit, currencyCode: "CNY")
        #expect(VerifiedCreditAccountTerms.balanceLabel(for: 1_000, account: card) == "当前待还")
        card.isPrepaidCredit = true
        #expect(VerifiedCreditAccountTerms.balanceLabel(for: 1_000, account: card) == "可用存入资金")
        #expect(VerifiedCreditAccountTerms.displayedMinor(for: 1_000, account: card) == 1_000)
        let bank = Account(name: "合成银行卡", kind: .bank, currencyCode: "CNY", isPrepaidCredit: true)
        #expect(!VerifiedCreditAccountTerms.isPrepaidCredit(bank))
    }

    @Test func sharedWalletIsOptIn() {
        let wallet = Account(name: "合成共同钱包", kind: .digitalWallet, currencyCode: "CNY")
        #expect(!SharedWalletIdentity.isSharedWallet(wallet))
        wallet.isSharedWallet = true
        #expect(SharedWalletIdentity.isSharedWallet(wallet))
    }

    @Test func transfersAffectBothAccountsOnceAndBackdatedRowsDoNotMoveSnapshot() {
        let source = Account(name: "Source", kind: .bank, currencyCode: "CNY",
                             balanceAnchorMinor: 100_000, balanceAnchorDate: .now,
                             balanceAnchorSource: VerifiedBalanceAnchors.legacySourceName)
        let destination = Account(name: "Destination", kind: .bank, currencyCode: "CNY",
                                  balanceAnchorMinor: 20_000, balanceAnchorDate: .now,
                                  balanceAnchorSource: VerifiedBalanceAnchors.legacySourceName)
        let backdated = SumiTransaction(kind: .income, occurredAt: date(2026, 10, 4, 12), amountMinor: 50_000,
                                        currencyCode: "CNY", ledgerID: UUID(), accountID: source.id)
        let transfer = SumiTransaction(kind: .transfer, occurredAt: date(2026, 10, 6, 12), amountMinor: 10_000,
                                       currencyCode: "CNY", ledgerID: UUID(), accountID: source.id,
                                       destinationAccountID: destination.id, transferGroupID: UUID())
        let sourceSnapshot = VerifiedBalanceAnchors.snapshot(for: source, transactions: [backdated, transfer])
        let destinationSnapshot = VerifiedBalanceAnchors.snapshot(for: destination, transactions: [backdated, transfer])
        #expect(sourceSnapshot.currentMinor == 90_000)
        #expect(destinationSnapshot.currentMinor == 30_000)
        #expect(sourceSnapshot.rawMinor == 40_000)
        #expect(destinationSnapshot.rawMinor == 10_000)
    }

    @Test func duplicateDraftCopiesEditableValuesAndClearsRelationships() {
        let ledgerID = UUID()
        let accountID = UUID()
        let categoryID = UUID()
        let original = SumiTransaction(
            kind: .expense,
            occurredAt: Date(timeIntervalSince1970: 1_000),
            amountMinor: 12_345,
            currencyCode: "CNY",
            ledgerID: ledgerID,
            accountID: accountID,
            categoryID: categoryID,
            relatedTransactionID: UUID(),
            transferGroupID: UUID(),
            counterparty: "原商家",
            note: "原备注",
            sourceFingerprint: "import-source"
        )
        let duplicateDate = Date(timeIntervalSince1970: 2_000)
        let before = Date.now
        let draft = SumiTransaction.duplicateDraft(from: original, occurredAt: duplicateDate)
        let after = Date.now

        #expect(draft != nil)
        #expect(draft?.id != original.id)
        #expect(draft?.kind == .expense)
        #expect(draft?.occurredAt == duplicateDate)
        #expect(draft?.amountMinor == original.amountMinor)
        #expect(draft?.ledgerID == ledgerID)
        #expect(draft?.accountID == accountID)
        #expect(draft?.categoryID == categoryID)
        #expect(draft?.counterparty == "原商家")
        #expect(draft?.note == "原备注")
        #expect(draft?.sourceFingerprint == nil)
        #expect(draft?.relatedTransactionID == nil)
        #expect(draft?.transferGroupID == nil)
        #expect(draft?.createdAt ?? .distantPast >= before)
        #expect(draft?.createdAt ?? .distantFuture <= after)
        #expect(original.sourceFingerprint == "import-source")
        #expect(original.relatedTransactionID != nil)
    }

    @Test func duplicateDraftRejectsSpecialTransactionKinds() {
        for kind in [TransactionKind.transfer, .refund, .reimbursement, .investmentIncome, .openingBalance] {
            let source = SumiTransaction(kind: kind, occurredAt: .now, amountMinor: 100, currencyCode: "CNY", ledgerID: UUID(), accountID: UUID())
            #expect(SumiTransaction.duplicateDraft(from: source) == nil)
        }
    }

    @MainActor
    @Test func seedDataCreatesGenericDefaultsOnce() throws {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self, ImportBatch.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        try SeedData.insertDefaultsIfNeeded(into: context)
        try SeedData.insertDefaultsIfNeeded(into: context)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        #expect(Set(accounts.map(\.name)) == ["现金", "银行卡", "信用卡", "支付宝", "微信"])
        #expect(accounts.allSatisfy { $0.balanceAnchorMinor == nil && !$0.isSharedWallet && !$0.isPrepaidCredit })
        #expect(try context.fetchCount(FetchDescriptor<Ledger>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 0)
    }

    @MainActor
    @Test func sharedExpenseSupportsPartialReceiptAndSettlement() throws {
        let (mainContainer, settlementContainer, ledger, cash, category) = try settlementFixture()
        let main = mainContainer.mainContext, settlements = settlementContainer.mainContext
        let item = try SettlementService.create(kind: .sharedExpense, title: "合成吃饭", total: 30_000, personal: 15_000,
                                                currency: "CNY", ledgerID: ledger.id, cashAccount: cash, categoryID: category.id,
                                                operationID: UUID(), main: main, settlements: settlements)
        var transactions = try main.fetch(FetchDescriptor<SumiTransaction>())
        let receivable = try #require(try main.fetch(FetchDescriptor<Account>()).first { $0.id == item.receivableAccountID })
        #expect(transactions.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amountMinor } == 15_000)
        #expect(transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: cash.id) } == -30_000)
        #expect(transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: receivable.id) } == 15_000)

        _ = try SettlementService.receive(5_000, for: item, operationID: UUID(), main: main, settlements: settlements)
        transactions = try main.fetch(FetchDescriptor<SumiTransaction>())
        #expect(item.receivedMinor == 5_000)
        #expect(item.outstandingMinor == 10_000)
        #expect(transactions.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amountMinor } == 15_000)
        #expect(transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: receivable.id) } == 10_000)

        #expect(throws: SettlementError.self) {
            _ = try SettlementService.receive(10_001, for: item, operationID: UUID(), main: main, settlements: settlements)
        }
        _ = try SettlementService.receive(10_000, for: item, operationID: UUID(), main: main, settlements: settlements)
        #expect(item.outstandingMinor == 0)
        #expect(item.receivedMinor == 15_000)
        transactions = try main.fetch(FetchDescriptor<SumiTransaction>())
        #expect(transactions.filter { $0.kind == .income }.isEmpty)
        #expect(transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: receivable.id) } == 0)
    }

    @MainActor
    @Test func reimbursementRequiresActualReceiptAndSupportsCorrection() throws {
        let (mainContainer, settlementContainer, ledger, cash, category) = try settlementFixture()
        let main = mainContainer.mainContext, settlements = settlementContainer.mainContext
        let operationID = UUID()
        let item = try SettlementService.create(kind: .reimbursement, title: "合成差旅", total: 30_000, personal: 10_000,
                                                currency: "CNY", ledgerID: ledger.id, cashAccount: cash, categoryID: category.id,
                                                operationID: operationID, main: main, settlements: settlements)
        #expect(item.committedReceivableMinor == 20_000)
        #expect(item.receivedMinor == 0)
        #expect(item.outstandingMinor == 20_000)
        #expect(throws: SettlementError.self) {
            _ = try SettlementService.create(kind: .reimbursement, title: "重复", total: 30_000, personal: 10_000,
                                             currency: "CNY", ledgerID: ledger.id, cashAccount: cash, categoryID: category.id,
                                             operationID: operationID, main: main, settlements: settlements)
        }
        let payment = try SettlementService.receive(5_000, for: item, operationID: UUID(), main: main, settlements: settlements)
        #expect(throws: SettlementError.self) { try SettlementService.cancel(item, main: main, settlements: settlements) }
        try SettlementService.reverse(payment, item: item, main: main, settlements: settlements)
        #expect(item.receivedMinor == 0)
        #expect(item.outstandingMinor == 20_000)
        try SettlementService.cancel(item, main: main, settlements: settlements)
        #expect(item.isCancelled)
        #expect(try main.fetch(FetchDescriptor<SumiTransaction>()).isEmpty)
    }

    @MainActor
    @Test func settlementRecoveryCompletesInterruptedReceiptExactlyOnce() throws {
        let (mainContainer, settlementContainer, ledger, cash, category) = try settlementFixture()
        let main = mainContainer.mainContext, settlements = settlementContainer.mainContext
        let item = try SettlementService.create(kind: .sharedExpense, title: "恢复测试", total: 30_000, personal: 15_000,
                                                currency: "CNY", ledgerID: ledger.id, cashAccount: cash, categoryID: category.id,
                                                operationID: UUID(), main: main, settlements: settlements)
        let receiptOperationID = UUID()
        #expect(throws: SimulatedSettlementFailure.self) {
            _ = try SettlementService.receive(5_000, for: item, operationID: receiptOperationID, main: main, settlements: settlements) {
                throw SimulatedSettlementFailure.afterMainSave
            }
        }
        #expect(try settlements.fetchCount(FetchDescriptor<SettlementOperation>()) == 1)
        #expect(try settlements.fetchCount(FetchDescriptor<SettlementPayment>()) == 0)

        try SettlementService.recover(main: main, settlements: settlements)
        try SettlementService.recover(main: main, settlements: settlements)
        let payments = try settlements.fetch(FetchDescriptor<SettlementPayment>())
        #expect(payments.count == 1)
        #expect(payments.first?.operationID == receiptOperationID)
        #expect(item.receivedMinor == 5_000)
        #expect(item.outstandingMinor == 10_000)
        #expect(try settlements.fetchCount(FetchDescriptor<SettlementOperation>()) == 0)
        #expect(throws: SettlementError.self) {
            _ = try SettlementService.receive(5_000, for: item, operationID: receiptOperationID, main: main, settlements: settlements)
        }
    }

    @MainActor
    @Test func settlementRecoveryCompletesInterruptedReversal() throws {
        let (mainContainer, settlementContainer, ledger, cash, category) = try settlementFixture()
        let main = mainContainer.mainContext, settlements = settlementContainer.mainContext
        let item = try SettlementService.create(kind: .reimbursement, title: "撤销恢复", total: 30_000, personal: 10_000,
                                                currency: "CNY", ledgerID: ledger.id, cashAccount: cash, categoryID: category.id,
                                                operationID: UUID(), main: main, settlements: settlements)
        let payment = try SettlementService.receive(5_000, for: item, operationID: UUID(), main: main, settlements: settlements)
        #expect(throws: SimulatedSettlementFailure.self) {
            try SettlementService.reverse(payment, item: item, main: main, settlements: settlements) {
                throw SimulatedSettlementFailure.afterMainSave
            }
        }
        #expect(!payment.isReversed)
        try SettlementService.recover(main: main, settlements: settlements)
        #expect(payment.isReversed)
        #expect(item.receivedMinor == 0)
        #expect(item.outstandingMinor == 20_000)
        #expect(try settlements.fetchCount(FetchDescriptor<SettlementOperation>()) == 0)
    }

    @MainActor
    private func settlementFixture() throws -> (ModelContainer, ModelContainer, Ledger, Account, LedgerCategory) {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self, ImportBatch.self])
        let main = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let settlement = try SettlementStore.makeContainer(inMemory: true)
        let ledger = Ledger(name: "合成账本")
        let cash = Account(name: "合成付款账户", kind: .bank, currencyCode: "CNY")
        let category = LedgerCategory(name: "饮食", kind: .expense)
        main.mainContext.insert(ledger); main.mainContext.insert(cash); main.mainContext.insert(category)
        try main.mainContext.save()
        return (main, settlement, ledger, cash, category)
    }

    private func balance(named name: String, accounts: [Account], transactions: [SumiTransaction]) -> Int64 {
        guard let account = accounts.first(where: { $0.name == name }) else { return .min }
        return transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: account.id) }
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        components.year = year; components.month = month; components.day = day; components.hour = hour
        return components.date!
    }

}
