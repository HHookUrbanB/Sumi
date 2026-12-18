import Foundation
import Testing
@testable import SumiMacCore

@Test func unknownFieldsRemainUnknownAndPersist() throws {
    let url = temporaryURL()
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "test snapshot")
    let draft = ReconciliationDraft(mode: .newTransaction, date: day(2026, 10, 30),
        userPlainLanguagePurpose: "用户只记得这是一次聚餐，金额和付款账户待查",
        proposedValue: DraftFieldValues(date: day(2026, 10, 30)), uncertainty: "金额、币种、账户未知")
    try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [])
    try ReconciliationDraftStore.save(document, to: url)
    let reopened = try ReconciliationDraftStore.load(from: url, baseSnapshotLabel: "ignored")
    #expect(reopened.drafts.count == 1)
    #expect(reopened.drafts[0].proposedValue.amountMinor == nil)
    #expect(reopened.drafts[0].proposedValue.currencyCode == nil)
    #expect(reopened.drafts[0].proposedValue.paymentAccount == nil)
}

@Test func existingChangePreservesOriginalAndSourceUUID() throws {
    let transaction = sampleTransaction()
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    let draft = ReconciliationDraft(mode: .existingTransactionChange, date: transaction.occurredAt,
        sourceTransactionID: transaction.id, userPlainLanguagePurpose: "实际是通勤地铁",
        originalValue: DraftFieldValues(transaction: transaction),
        proposedValue: DraftFieldValues(date: transaction.occurredAt, amountMinor: transaction.amountMinor,
            currencyCode: transaction.currencyCode, paymentAccount: transaction.account,
            transactionType: .expense, category: "通勤交通"))
    try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [transaction.id])
    #expect(document.drafts[0].sourceTransactionID == transaction.id)
    #expect(document.drafts[0].originalValue?.category == "交通")
    #expect(document.drafts[0].proposedValue.category == "通勤交通")
}

@Test func existingAndNewDraftRulesAreSeparated() {
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    let invalidExisting = ReconciliationDraft(mode: .existingTransactionChange, date: .now,
        userPlainLanguagePurpose: "说明", proposedValue: DraftFieldValues())
    #expect(throws: ReconciliationDraftError.existingChangeRequiresSource) {
        try ReconciliationDraftStore.upsert(invalidExisting, in: &document, sourceTransactions: [])
    }
    let invalidNew = ReconciliationDraft(mode: .newTransaction, date: .now,
        sourceTransactionID: UUID(), userPlainLanguagePurpose: "说明", proposedValue: DraftFieldValues())
    #expect(throws: ReconciliationDraftError.newDraftCannotHaveSource) {
        try ReconciliationDraftStore.upsert(invalidNew, in: &document, sourceTransactions: [])
    }
}

@Test func duplicateDetectionEditAndWithdraw() throws {
    let transaction = sampleTransaction()
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    var first = ReconciliationDraft(mode: .existingTransactionChange, date: transaction.occurredAt,
        sourceTransactionID: transaction.id, userPlainLanguagePurpose: "第一次说明",
        originalValue: DraftFieldValues(transaction: transaction), proposedValue: DraftFieldValues(transaction: transaction))
    try ReconciliationDraftStore.upsert(first, in: &document, sourceTransactions: [transaction.id])
    let duplicate = ReconciliationDraft(mode: .existingTransactionChange, date: transaction.occurredAt,
        sourceTransactionID: transaction.id, userPlainLanguagePurpose: "重复说明",
        originalValue: DraftFieldValues(transaction: transaction), proposedValue: DraftFieldValues(transaction: transaction))
    #expect(throws: (any Error).self) {
        try ReconciliationDraftStore.upsert(duplicate, in: &document, sourceTransactions: [transaction.id])
    }
    first.userPlainLanguagePurpose = "编辑后的说明"
    try ReconciliationDraftStore.upsert(first, in: &document, sourceTransactions: [transaction.id])
    #expect(document.drafts.count == 1)
    #expect(document.drafts[0].userPlainLanguagePurpose == "编辑后的说明")
    ReconciliationDraftStore.withdraw(first.id, in: &document)
    #expect(document.drafts[0].status == .withdrawn)
}

@Test func duplicateNewDraftUsesDayAmountCurrencyAccountAndPurpose() throws {
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    let values = DraftFieldValues(date: day(2026, 10, 29), amountMinor: 1234, currencyCode: "CNY", paymentAccount: "测试卡")
    let first = ReconciliationDraft(mode: .newTransaction, date: day(2026, 10, 29),
        userPlainLanguagePurpose: " 晚餐 ", proposedValue: values)
    try ReconciliationDraftStore.upsert(first, in: &document, sourceTransactions: [])
    let duplicate = ReconciliationDraft(mode: .newTransaction, date: day(2026, 10, 29, 20),
        userPlainLanguagePurpose: "晚餐", proposedValue: values)
    #expect(throws: (any Error).self) {
        try ReconciliationDraftStore.upsert(duplicate, in: &document, sourceTransactions: [])
    }
}

@Test func dailyEmptyStateAndDescendingRows() {
    let transaction = sampleTransaction()
    let snapshot = DesktopLedgerSnapshot(label: "base", capturedAt: .now, isHistoricalCopy: true, transactions: [transaction])
    #expect(DailyReconciliation.transactions(on: day(2026, 10, 30), in: snapshot).isEmpty)
    #expect(DailyReconciliation.transactions(on: transaction.occurredAt, in: snapshot).map(\.id) == [transaction.id])
}

@Test func patchContainsConfirmedOnlyAndDoesNotApplyAnything() {
    var confirmed = ReconciliationDraft(mode: .newTransaction, date: .now,
        userPlainLanguagePurpose: "已确认说明", proposedValue: DraftFieldValues())
    confirmed.status = .confirmed
    let pending = ReconciliationDraft(mode: .newTransaction, date: .now,
        userPlainLanguagePurpose: "待确认说明", proposedValue: DraftFieldValues())
    let document = ReconciliationDraftDocument(baseSnapshotLabel: "base", drafts: [confirmed, pending])
    let patch = ReconciliationDraftStore.patch(from: document, at: day(2026, 10, 30))
    #expect(patch.confirmedDrafts.map(\.id) == [confirmed.id])
    #expect(document.drafts.count == 2)
}

@Test func transferAndEvidenceFieldsRoundTripWithoutExtraEconomicLegs() throws {
    let url = temporaryURL()
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    let component = DraftAmountComponent(label: "优惠", amountMinor: -200)
    let related = UUID()
    let draft = ReconciliationDraft(mode: .newTransaction, date: day(2026, 10, 30, 14),
        userPlainLanguagePurpose: "账户间转账",
        proposedValue: DraftFieldValues(date: day(2026, 10, 30, 14), amountMinor: 4000,
            currencyCode: "CNY", paymentAccount: "来源", destinationAccount: "目标",
            transactionType: .transfer, timePrecision: "exact", tags: ["证据"],
            components: [component], relatedDraftIDs: [related]))
    try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [])
    try ReconciliationDraftStore.save(document, to: url)
    let reopened = try ReconciliationDraftStore.load(from: url, baseSnapshotLabel: "ignored")
    #expect(reopened.drafts.count == 1)
    #expect(reopened.drafts[0].proposedValue.destinationAccount == "目标")
    #expect(reopened.drafts[0].proposedValue.transactionType == .transfer)
    #expect(reopened.drafts[0].proposedValue.components == [component])
    #expect(reopened.drafts[0].proposedValue.relatedDraftIDs == [related])
}

private func sampleTransaction() -> DesktopTransaction {
    DesktopTransaction(id: UUID(uuidString: "00000000-0000-4000-8000-000000000888")!,
        occurredAt: day(2026, 10, 21, 9), kind: .expense, amountMinor: 500,
        currencyCode: "CNY", account: "测试卡", category: "交通", counterparty: "地铁")
}

private func temporaryURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "drafts.json")
}

private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

@Test func editingVisibleFieldsDoesNotDropHiddenEvidence() {
    let date = day(2026, 10, 30, 14)
    let related = UUID()
    let component = DraftAmountComponent(label: "退回优惠", amountMinor: -200)
    let evidence = DraftFieldValues(date: date, amountMinor: 4000, currencyCode: "CNY",
        paymentAccount: "来源", destinationAccount: "目标", transactionType: .transfer,
        category: "原分类", counterparty: "商户", note: "保留备注", timePrecision: "exact",
        tags: ["证据"], components: [component], relatedDraftIDs: [related])
    let result = evidence.replacingEditableFields(amountMinor: 4000, currencyCode: "CNY",
        paymentAccount: "来源", transactionType: .transfer, category: "新分类")
    var expected = evidence
    expected.category = "新分类"
    #expect(result == expected)
}

@Test func savingAnEditKeepsOriginalAndRejectsReassigningSource() throws {
    let transaction = sampleTransaction()
    let original = DraftFieldValues(transaction: transaction)
    var document = ReconciliationDraftDocument(baseSnapshotLabel: "base")
    var draft = ReconciliationDraft(mode: .existingTransactionChange, date: transaction.occurredAt,
        sourceTransactionID: transaction.id, userPlainLanguagePurpose: "通勤", originalValue: original,
        proposedValue: original)
    try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [transaction.id])
    draft.originalValue?.category = "当前快照的不同分类"
    draft.proposedValue.category = "通勤交通"
    try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [transaction.id])
    #expect(document.drafts[0].originalValue == original)
    #expect(document.drafts[0].proposedValue.category == "通勤交通")
    let next = UUID()
    draft.sourceTransactionID = next
    #expect(throws: ReconciliationDraftError.editingSourceCannotChange) {
        try ReconciliationDraftStore.upsert(draft, in: &document, sourceTransactions: [transaction.id, next])
    }
    #expect(document.drafts[0].sourceTransactionID == transaction.id)
}

@Test func conditionalSaveRefusesStaleOrUnreadableDraftFile() throws {
    let url = temporaryURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let empty = try ReconciliationDraftStore.load(from: url, baseSnapshotLabel: "base")
    var document = empty
    try ReconciliationDraftStore.upsert(
        ReconciliationDraft(mode: .newTransaction, date: day(2026, 10, 30), userPlainLanguagePurpose: "测试",
            proposedValue: DraftFieldValues()), in: &document, sourceTransactions: [])
    try ReconciliationDraftStore.save(document, replacing: empty, to: url)
    let saved = try Data(contentsOf: url)
    #expect(throws: ReconciliationDraftError.documentChangedOnDisk) {
        try ReconciliationDraftStore.save(empty, replacing: empty, to: url)
    }
    #expect(try Data(contentsOf: url) == saved)
    let unreadable = Data("not valid JSON".utf8)
    try unreadable.write(to: url)
    #expect(throws: (any Error).self) {
        try ReconciliationDraftStore.save(document, replacing: empty, to: url)
    }
    #expect(try Data(contentsOf: url) == unreadable)
}

@Test func transferOriginalValueRetainsDestination() {
    let row = DesktopTransaction(occurredAt: day(2026, 10, 30), kind: .transfer,
        amountMinor: 890, currencyCode: "HKD", account: "测试来源", category: "", counterparty: "",
        destinationAccount: "测试目标")
    #expect(DraftFieldValues(transaction: row).destinationAccount == "测试目标")
}
