import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SumiBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct SumiBackup: Codable {
    var version = 7
    var createdAt = Date()
    var ledgers: [LedgerRecord]
    var accounts: [AccountRecord]
    var categories: [CategoryRecord]
    var tags: [TagRecord]
    var transactions: [TransactionRecord]
    var cryptoAccounts: [CryptoAccountRecord]?
    var cryptoTransactions: [CryptoTransactionRecord]?
    var creditPaymentAllocations: [CreditPaymentAllocationRecord]?
    var creditStatementConfirmations: [CreditStatementConfirmationRecord]?
    var octopusCardProfiles: [OctopusCardProfileRecord]?
    var yieldConfigurations: [YieldConfigurationRecord]?
    var yieldReviewRecords: [YieldReviewRecordBackup]?
    var transactionReviewRecords: [TransactionReviewRecordBackup]?
    var categoryAliases: [CategoryAliasRecordBackup]?
    var categoryMerges: [CategoryMergeRecordBackup]?
    var categoryRenames: [CategoryRenameRecordBackup]?
    var loanCases: [LoanCaseRecord]?
    var loanPayments: [LoanPaymentRecord]?
    var recoveryLinks: [RecoveryLinkRecord]?
    var commuteTemplates: [CommuteTemplateRecord]?
    var commutePostings: [CommutePostingRecord]?
    var transactionComponents: [TransactionComponentRecord]?
    var linkedCashAdjustments: [LinkedCashAdjustmentRecord]?
    var installmentPlans: [InstallmentPlanRecord]?
    var installmentPlanRevisions: [InstallmentPlanRevisionRecord]?
}

private struct LoanCaseRecord: Codable {
    var id: UUID; var directionRawValue: String; var counterparty: String; var currencyCode: String
    var principalMinor: Int64; var settledPrincipalMinor: Int64; var ledgerID: UUID; var cashAccountID: UUID
    var positionAccountID: UUID; var principalTransactionID: UUID; var occurredAt: Date; var note: String; var isCancelled: Bool
}
private struct LoanPaymentRecord: Codable {
    var id: UUID; var caseID: UUID; var principalMinor: Int64; var interestMinor: Int64
    var principalTransactionID: UUID; var interestTransactionID: UUID?; var occurredAt: Date; var note: String; var isReversed: Bool
}
private struct RecoveryLinkRecord: Codable {
    var id: UUID; var kindRawValue: String; var originalTransactionID: UUID; var recoveryTransactionID: UUID
    var allocatedMinor: Int64; var currencyCode: String; var note: String; var createdAt: Date
}
private struct CommuteTemplateRecord: Codable {
    var id: UUID; var name: String; var outboundCounterparty: String; var returnCounterparty: String
    var outboundAmountMinor: Int64; var returnAmountMinor: Int64; var currencyCode: String
    var ledgerID: UUID; var accountID: UUID; var categoryID: UUID?; var outboundHour: Int; var outboundMinute: Int
    var returnHour: Int; var returnMinute: Int; var isArchived: Bool
}
private struct CommutePostingRecord: Codable {
    var id: UUID; var templateID: UUID; var outboundTransactionID: UUID; var returnTransactionID: UUID
    var postedAt: Date; var isReversed: Bool
}
private struct TransactionComponentRecord: Codable {
    var id: UUID; var transactionID: UUID; var kindRawValue: String; var amountMinor: Int64; var note: String; var createdAt: Date
}
private struct LinkedCashAdjustmentRecord: Codable {
    var id: UUID; var parentTransactionID: UUID; var transactionID: UUID; var kindRawValue: String
    var amountMinor: Int64; var accountID: UUID; var currencyCode: String; var createdAt: Date; var isReversed: Bool
}
private struct InstallmentPlanRecord: Codable {
    var id:UUID; var accountID:UUID; var sourceTransactionID:UUID; var createdPurchaseTransactionID:UUID?
    var title:String; var currencyCode:String; var principalMinor:Int64; var totalFeeMinor:Int64; var periodCount:Int
    var firstMonthKey:String; var dueDay:Int; var createdAt:Date; var updatedAt:Date; var isArchived:Bool
}
private struct InstallmentPlanRevisionRecord: Codable { var id:UUID; var planID:UUID; var action:String; var snapshotJSON:String; var createdAt:Date }

private struct YieldConfigurationRecord: Codable {
    var id: UUID; var accountID: UUID; var ledgerID: UUID; var isEnabled: Bool; var rateMode: String
    var annualRatePercentText: String; var effectiveDate: Date; var timeZoneIdentifier: String
    var promptHour: Int; var promptMinute: Int; var dayCount: Int; var productName: String
    var productCode: String; var shareClass: String; var createdAt: Date; var validUntil: Date?
    var supersedesConfigurationID: UUID?; var updatedAt: Date
}
private struct YieldReviewRecordBackup: Codable {
    var configurationID: UUID; var accountID: UUID; var localDateKey: String; var expectedMinor: Int64
    var confirmedMinor: Int64?; var status: String; var transactionID: UUID?; var reviewedAt: Date
}
private struct TransactionReviewRecordBackup: Codable {
    var transactionID: UUID; var status: String; var confirmedMeaningRawValue: String?; var userNote: String
    var sourceKindRawValue: String; var sourceCategoryID: UUID?; var sourceUpdatedAt: Date; var reviewedAt: Date
}
private struct CategoryAliasRecordBackup: Codable {
    var originalCategoryID: UUID; var canonicalCategoryID: UUID; var originalName: String; var createdAt: Date
}
private struct CategoryMergeRecordBackup: Codable {
    var id: UUID; var ledgerID: UUID; var sourceCategoryID: UUID; var targetCategoryID: UUID
    var affectedTransactionIDs: [UUID]; var mergedAt: Date; var isReversed: Bool
}
private struct CategoryRenameRecordBackup: Codable {
    var id: UUID; var categoryID: UUID; var ledgerID: UUID; var oldName: String; var newName: String; var renamedAt: Date; var isReversed: Bool
}

private struct CreditPaymentAllocationRecord: Codable {
    var id: UUID; var transactionID: UUID; var accountID: UUID; var targetMonth: String; var amountMinor: Int64; var createdAt: Date
}
private struct CreditStatementConfirmationRecord: Codable {
    var id: UUID; var accountID: UUID; var accountMonthKey: String; var monthKey: String
    var confirmedOutstandingMinor: Int64; var dueDay: Int; var confirmedAt: Date; var sourceNote: String
    var statementTotalMinor: Int64?; var repaidMinor: Int64?; var refundMinor: Int64?; var statementPeriod: String?
}
private struct OctopusCardProfileRecord: Codable {
    var id: UUID; var cardAccountID: UUID; var legacyDepositAccountID: UUID; var refundableDepositMinor: Int64
    var depositStatusRawValue: String; var returnedAt: Date?; var returnTransactionID: UUID?
}

private struct CryptoAccountRecord: Codable {
    var id: UUID; var name: String; var platform: String; var type: String; var createdAt: Date; var isArchived: Bool; var sortOrder: Int
}
private struct CryptoTransactionRecord: Codable {
    var id: UUID; var kind: String; var occurredAt: Date; var sourceAccountID: UUID?; var destinationAccountID: UUID?
    var assetSymbol: String; var quantityText: String; var receivedAssetSymbol: String?; var receivedQuantityText: String?
    var fiatAmountMinor: Int64?; var fiatCurrencyCode: String?; var linkedFiatTransactionID: UUID?
    var feeAssetSymbol: String?; var feeQuantityText: String?; var counterparty: String; var note: String
    var sourceFingerprint: String?; var createdAt: Date; var updatedAt: Date
}

private struct LedgerRecord: Codable { var id: UUID; var name: String; var createdAt: Date; var isArchived: Bool }
private struct AccountRecord: Codable {
    var id: UUID; var name: String; var kind: String; var currencyCode: String; var createdAt: Date; var isArchived: Bool
    var balanceAnchorMinor: Int64?; var balanceAnchorDate: Date?; var balanceAnchorSource: String?; var sortOrder: Int
    var historicalOpeningMinor: Int64?; var historicalOpeningCurrencyCode: String?; var historicalOpeningSource: String?
    var includeInAssets: Bool?; var isHiddenFromOverview: Bool?
    var iconSystemName: String?
    var isSharedWallet: Bool?; var isPrepaidCredit: Bool?; var isHistoryVerifiedComplete: Bool?
}
private struct CategoryRecord: Codable { var id: UUID; var name: String; var kind: String; var parentCategoryID: UUID?; var ledgerID: UUID?; var createdAt: Date; var isArchived: Bool }
private struct TagRecord: Codable { var id: UUID; var name: String; var createdAt: Date; var isArchived: Bool }
private struct TransactionRecord: Codable {
    var id: UUID; var kind: String; var occurredAt: Date; var amountMinor: Int64; var currencyCode: String
    var ledgerID: UUID; var accountID: UUID; var destinationAccountID: UUID?
    var destinationAmountMinor: Int64?; var destinationCurrencyCode: String?
    var destinationOccurredAt: Date?; var destinationSourceFingerprint: String?
    var categoryID: UUID?; var tagIDs: [UUID]
    var relatedTransactionID: UUID?; var transferGroupID: UUID?; var counterparty: String; var note: String
    var sourceFingerprint: String?; var createdAt: Date; var updatedAt: Date
}

enum SumiBackupService {
    @MainActor static func makeDocument(context: ModelContext) throws -> SumiBackupDocument {
        let ledgers = try context.fetch(FetchDescriptor<Ledger>())
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let categories = try context.fetch(FetchDescriptor<LedgerCategory>())
        let tags = try context.fetch(FetchDescriptor<SumiTag>())
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>())
        let cryptoAccounts = try context.fetch(FetchDescriptor<CryptoAccount>())
        let cryptoTransactions = try context.fetch(FetchDescriptor<CryptoTransaction>())
        let creditPaymentAllocations = try context.fetch(FetchDescriptor<CreditPaymentAllocation>())
        let creditStatementConfirmations = try context.fetch(FetchDescriptor<CreditStatementConfirmation>())
        let octopusCardProfiles = try context.fetch(FetchDescriptor<OctopusCardProfile>())
        let yieldConfigurations = try context.fetch(FetchDescriptor<YieldConfiguration>())
        let yieldReviewRecords = try context.fetch(FetchDescriptor<YieldReviewRecord>())
        let transactionReviewRecords = try context.fetch(FetchDescriptor<TransactionReviewRecord>())
        let categoryAliases = try context.fetch(FetchDescriptor<CategoryAliasRecord>())
        let categoryMerges = try context.fetch(FetchDescriptor<CategoryMergeRecord>())
        let categoryRenames = try context.fetch(FetchDescriptor<CategoryRenameRecord>())
        let loanCases = try context.fetch(FetchDescriptor<LoanCase>())
        let loanPayments = try context.fetch(FetchDescriptor<LoanPayment>())
        let recoveryLinks = try context.fetch(FetchDescriptor<RecoveryLink>())
        let commuteTemplates = try context.fetch(FetchDescriptor<CommuteTemplate>())
        let commutePostings = try context.fetch(FetchDescriptor<CommutePosting>())
        let transactionComponents = try context.fetch(FetchDescriptor<TransactionComponent>())
        let linkedCashAdjustments = try context.fetch(FetchDescriptor<LinkedCashAdjustment>())
        let installmentPlans = try context.fetch(FetchDescriptor<InstallmentPlan>())
        let installmentPlanRevisions = try context.fetch(FetchDescriptor<InstallmentPlanRevision>())
        let backup = SumiBackup(
            ledgers: ledgers.map { .init(id: $0.id, name: $0.name, createdAt: $0.createdAt, isArchived: $0.isArchived) },
            accounts: accounts.map { .init(id: $0.id, name: $0.name, kind: $0.kindRawValue, currencyCode: $0.currencyCode, createdAt: $0.createdAt, isArchived: $0.isArchived, balanceAnchorMinor: $0.balanceAnchorMinor, balanceAnchorDate: $0.balanceAnchorDate, balanceAnchorSource: $0.balanceAnchorSource, sortOrder: $0.sortOrder, historicalOpeningMinor: $0.historicalOpeningMinor, historicalOpeningCurrencyCode: $0.historicalOpeningCurrencyCode, historicalOpeningSource: $0.historicalOpeningSource, includeInAssets: $0.includeInAssets, isHiddenFromOverview: $0.isHiddenFromOverview, iconSystemName: $0.iconSystemName, isSharedWallet: $0.isSharedWallet, isPrepaidCredit: $0.isPrepaidCredit, isHistoryVerifiedComplete: $0.isHistoryVerifiedComplete) },
            categories: categories.map { .init(id: $0.id, name: $0.name, kind: $0.kindRawValue, parentCategoryID: $0.parentCategoryID, ledgerID: $0.ledgerID, createdAt: $0.createdAt, isArchived: $0.isArchived) },
            tags: tags.map { .init(id: $0.id, name: $0.name, createdAt: $0.createdAt, isArchived: $0.isArchived) },
            transactions: transactions.map { .init(id: $0.id, kind: $0.kindRawValue, occurredAt: $0.occurredAt, amountMinor: $0.amountMinor, currencyCode: $0.currencyCode, ledgerID: $0.ledgerID, accountID: $0.accountID, destinationAccountID: $0.destinationAccountID, destinationAmountMinor: $0.destinationAmountMinor, destinationCurrencyCode: $0.destinationCurrencyCode, destinationOccurredAt: $0.destinationOccurredAt, destinationSourceFingerprint: $0.destinationSourceFingerprint, categoryID: $0.categoryID, tagIDs: $0.tagIDs, relatedTransactionID: $0.relatedTransactionID, transferGroupID: $0.transferGroupID, counterparty: $0.counterparty, note: $0.note, sourceFingerprint: $0.sourceFingerprint, createdAt: $0.createdAt, updatedAt: $0.updatedAt) },
            cryptoAccounts: cryptoAccounts.map { .init(id: $0.id, name: $0.name, platform: $0.platform, type: $0.typeRawValue, createdAt: $0.createdAt, isArchived: $0.isArchived, sortOrder: $0.sortOrder) },
            cryptoTransactions: cryptoTransactions.map { .init(id: $0.id, kind: $0.kindRawValue, occurredAt: $0.occurredAt, sourceAccountID: $0.sourceAccountID, destinationAccountID: $0.destinationAccountID, assetSymbol: $0.assetSymbol, quantityText: $0.quantityText, receivedAssetSymbol: $0.receivedAssetSymbol, receivedQuantityText: $0.receivedQuantityText, fiatAmountMinor: $0.fiatAmountMinor, fiatCurrencyCode: $0.fiatCurrencyCode, linkedFiatTransactionID: $0.linkedFiatTransactionID, feeAssetSymbol: $0.feeAssetSymbol, feeQuantityText: $0.feeQuantityText, counterparty: $0.counterparty, note: $0.note, sourceFingerprint: $0.sourceFingerprint, createdAt: $0.createdAt, updatedAt: $0.updatedAt) },
            creditPaymentAllocations: creditPaymentAllocations.map { .init(id: $0.id, transactionID: $0.transactionID, accountID: $0.accountID, targetMonth: $0.targetMonth, amountMinor: $0.amountMinor, createdAt: $0.createdAt) },
            creditStatementConfirmations: creditStatementConfirmations.map { .init(id: $0.id, accountID: $0.accountID, accountMonthKey: $0.accountMonthKey, monthKey: $0.monthKey, confirmedOutstandingMinor: $0.confirmedOutstandingMinor, dueDay: $0.dueDay, confirmedAt: $0.confirmedAt, sourceNote: $0.sourceNote, statementTotalMinor: $0.statementTotalMinor, repaidMinor: $0.repaidMinor, refundMinor: $0.refundMinor, statementPeriod: $0.statementPeriod) },
            octopusCardProfiles: octopusCardProfiles.map { .init(id: $0.id, cardAccountID: $0.cardAccountID, legacyDepositAccountID: $0.legacyDepositAccountID, refundableDepositMinor: $0.refundableDepositMinor, depositStatusRawValue: $0.depositStatusRawValue, returnedAt: $0.returnedAt, returnTransactionID: $0.returnTransactionID) },
            yieldConfigurations: yieldConfigurations.map { .init(id: $0.id, accountID: $0.accountID, ledgerID: $0.ledgerID, isEnabled: $0.isEnabled, rateMode: $0.rateModeRawValue, annualRatePercentText: $0.annualRatePercentText, effectiveDate: $0.effectiveDate, timeZoneIdentifier: $0.timeZoneIdentifier, promptHour: $0.promptHour, promptMinute: $0.promptMinute, dayCount: $0.dayCount, productName: $0.productName, productCode: $0.productCode, shareClass: $0.shareClass, createdAt: $0.createdAt, validUntil: $0.validUntil, supersedesConfigurationID: $0.supersedesConfigurationID, updatedAt: $0.updatedAt) },
            yieldReviewRecords: yieldReviewRecords.map { .init(configurationID: $0.configurationID, accountID: $0.accountID, localDateKey: $0.localDateKey, expectedMinor: $0.expectedMinor, confirmedMinor: $0.confirmedMinor, status: $0.status, transactionID: $0.transactionID, reviewedAt: $0.reviewedAt) },
            transactionReviewRecords: transactionReviewRecords.map { .init(transactionID: $0.transactionID, status: $0.status, confirmedMeaningRawValue: $0.confirmedMeaningRawValue, userNote: $0.userNote, sourceKindRawValue: $0.sourceKindRawValue, sourceCategoryID: $0.sourceCategoryID, sourceUpdatedAt: $0.sourceUpdatedAt, reviewedAt: $0.reviewedAt) },
            categoryAliases: categoryAliases.map { .init(originalCategoryID: $0.originalCategoryID, canonicalCategoryID: $0.canonicalCategoryID, originalName: $0.originalName, createdAt: $0.createdAt) },
            categoryMerges: categoryMerges.map { .init(id: $0.id, ledgerID: $0.ledgerID, sourceCategoryID: $0.sourceCategoryID, targetCategoryID: $0.targetCategoryID, affectedTransactionIDs: $0.affectedTransactionIDs, mergedAt: $0.mergedAt, isReversed: $0.isReversed) },
            categoryRenames: categoryRenames.map { .init(id: $0.id, categoryID: $0.categoryID, ledgerID: $0.ledgerID, oldName: $0.oldName, newName: $0.newName, renamedAt: $0.renamedAt, isReversed: $0.isReversed) },
            loanCases: loanCases.map { .init(id: $0.id, directionRawValue: $0.directionRawValue, counterparty: $0.counterparty, currencyCode: $0.currencyCode, principalMinor: $0.principalMinor, settledPrincipalMinor: $0.settledPrincipalMinor, ledgerID: $0.ledgerID, cashAccountID: $0.cashAccountID, positionAccountID: $0.positionAccountID, principalTransactionID: $0.principalTransactionID, occurredAt: $0.occurredAt, note: $0.note, isCancelled: $0.isCancelled) },
            loanPayments: loanPayments.map { .init(id: $0.id, caseID: $0.caseID, principalMinor: $0.principalMinor, interestMinor: $0.interestMinor, principalTransactionID: $0.principalTransactionID, interestTransactionID: $0.interestTransactionID, occurredAt: $0.occurredAt, note: $0.note, isReversed: $0.isReversed) },
            recoveryLinks: recoveryLinks.map { .init(id: $0.id, kindRawValue: $0.kindRawValue, originalTransactionID: $0.originalTransactionID, recoveryTransactionID: $0.recoveryTransactionID, allocatedMinor: $0.allocatedMinor, currencyCode: $0.currencyCode, note: $0.note, createdAt: $0.createdAt) },
            commuteTemplates: commuteTemplates.map { .init(id: $0.id, name: $0.name, outboundCounterparty: $0.outboundCounterparty, returnCounterparty: $0.returnCounterparty, outboundAmountMinor: $0.outboundAmountMinor, returnAmountMinor: $0.returnAmountMinor, currencyCode: $0.currencyCode, ledgerID: $0.ledgerID, accountID: $0.accountID, categoryID: $0.categoryID, outboundHour: $0.outboundHour, outboundMinute: $0.outboundMinute, returnHour: $0.returnHour, returnMinute: $0.returnMinute, isArchived: $0.isArchived) },
            commutePostings: commutePostings.map { .init(id: $0.id, templateID: $0.templateID, outboundTransactionID: $0.outboundTransactionID, returnTransactionID: $0.returnTransactionID, postedAt: $0.postedAt, isReversed: $0.isReversed) },
            transactionComponents: transactionComponents.map { .init(id: $0.id, transactionID: $0.transactionID, kindRawValue: $0.kindRawValue, amountMinor: $0.amountMinor, note: $0.note, createdAt: $0.createdAt) },
            linkedCashAdjustments: linkedCashAdjustments.map { .init(id: $0.id, parentTransactionID: $0.parentTransactionID, transactionID: $0.transactionID, kindRawValue: $0.kindRawValue, amountMinor: $0.amountMinor, accountID: $0.accountID, currencyCode: $0.currencyCode, createdAt: $0.createdAt, isReversed: $0.isReversed) },
            installmentPlans: installmentPlans.map { .init(id:$0.id,accountID:$0.accountID,sourceTransactionID:$0.sourceTransactionID,createdPurchaseTransactionID:$0.createdPurchaseTransactionID,title:$0.title,currencyCode:$0.currencyCode,principalMinor:$0.principalMinor,totalFeeMinor:$0.totalFeeMinor,periodCount:$0.periodCount,firstMonthKey:$0.firstMonthKey,dueDay:$0.dueDay,createdAt:$0.createdAt,updatedAt:$0.updatedAt,isArchived:$0.isArchived) },
            installmentPlanRevisions: installmentPlanRevisions.map { .init(id:$0.id,planID:$0.planID,action:$0.action,snapshotJSON:$0.snapshotJSON,createdAt:$0.createdAt) }
        )
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        return SumiBackupDocument(data: try encoder.encode(backup))
    }

    @MainActor static func restore(_ data: Data, context: ModelContext) throws -> Int {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(SumiBackup.self, from: data)
        let ledgerIDs = Set(try context.fetch(FetchDescriptor<Ledger>()).map(\.id))
        let accountIDs = Set(try context.fetch(FetchDescriptor<Account>()).map(\.id))
        let categoryIDs = Set(try context.fetch(FetchDescriptor<LedgerCategory>()).map(\.id))
        let tagIDs = Set(try context.fetch(FetchDescriptor<SumiTag>()).map(\.id))
        let transactionIDs = Set(try context.fetch(FetchDescriptor<SumiTransaction>()).map(\.id))
        let cryptoAccountIDs = Set(try context.fetch(FetchDescriptor<CryptoAccount>()).map(\.id))
        let cryptoTransactionIDs = Set(try context.fetch(FetchDescriptor<CryptoTransaction>()).map(\.id))
        let allocationIDs = Set(try context.fetch(FetchDescriptor<CreditPaymentAllocation>()).map(\.id))
        let confirmationIDs = Set(try context.fetch(FetchDescriptor<CreditStatementConfirmation>()).map(\.id))
        let profileIDs = Set(try context.fetch(FetchDescriptor<OctopusCardProfile>()).map(\.id))
        let yieldConfigurationIDs = Set(try context.fetch(FetchDescriptor<YieldConfiguration>()).map(\.id))
        let yieldReviewKeys = Set(try context.fetch(FetchDescriptor<YieldReviewRecord>()).map(\.dedupeKey))
        let transactionReviewIDs = Set(try context.fetch(FetchDescriptor<TransactionReviewRecord>()).map(\.transactionID))
        let aliasIDs = Set(try context.fetch(FetchDescriptor<CategoryAliasRecord>()).map(\.originalCategoryID))
        let categoryMergeIDs = Set(try context.fetch(FetchDescriptor<CategoryMergeRecord>()).map(\.id))
        let categoryRenameIDs = Set(try context.fetch(FetchDescriptor<CategoryRenameRecord>()).map(\.id))
        let loanCaseIDs = Set(try context.fetch(FetchDescriptor<LoanCase>()).map(\.id))
        let loanPaymentIDs = Set(try context.fetch(FetchDescriptor<LoanPayment>()).map(\.id))
        let recoveryLinkIDs = Set(try context.fetch(FetchDescriptor<RecoveryLink>()).map(\.id))
        let commuteTemplateIDs = Set(try context.fetch(FetchDescriptor<CommuteTemplate>()).map(\.id))
        let commutePostingIDs = Set(try context.fetch(FetchDescriptor<CommutePosting>()).map(\.id))
        let transactionComponentIDs = Set(try context.fetch(FetchDescriptor<TransactionComponent>()).map(\.id))
        let linkedAdjustmentIDs = Set(try context.fetch(FetchDescriptor<LinkedCashAdjustment>()).map(\.id))
        let installmentPlanIDs = Set(try context.fetch(FetchDescriptor<InstallmentPlan>()).map(\.id))
        let installmentRevisionIDs = Set(try context.fetch(FetchDescriptor<InstallmentPlanRevision>()).map(\.id))
        var inserted = 0
        for r in backup.ledgers where !ledgerIDs.contains(r.id) { context.insert(Ledger(id: r.id, name: r.name, createdAt: r.createdAt, isArchived: r.isArchived)); inserted += 1 }
        for r in backup.accounts where !accountIDs.contains(r.id) { context.insert(Account(id: r.id, name: r.name, kind: AccountKind(rawValue: r.kind) ?? .other, currencyCode: r.currencyCode, createdAt: r.createdAt, isArchived: r.isArchived, balanceAnchorMinor: r.balanceAnchorMinor, balanceAnchorDate: r.balanceAnchorDate, balanceAnchorSource: r.balanceAnchorSource, historicalOpeningMinor: r.historicalOpeningMinor ?? 0, historicalOpeningCurrencyCode: r.historicalOpeningCurrencyCode ?? "", historicalOpeningSource: r.historicalOpeningSource ?? "", sortOrder: r.sortOrder, includeInAssets: r.includeInAssets ?? true, isHiddenFromOverview: r.isHiddenFromOverview ?? false, iconSystemName: r.iconSystemName ?? "", isSharedWallet: r.isSharedWallet ?? false, isPrepaidCredit: r.isPrepaidCredit ?? false, isHistoryVerifiedComplete: r.isHistoryVerifiedComplete ?? false)); inserted += 1 }
        for r in backup.categories where !categoryIDs.contains(r.id) { context.insert(LedgerCategory(id: r.id, name: r.name, kind: CategoryKind(rawValue: r.kind) ?? .expense, parentCategoryID: r.parentCategoryID, ledgerID: r.ledgerID, createdAt: r.createdAt, isArchived: r.isArchived)); inserted += 1 }
        for r in backup.tags where !tagIDs.contains(r.id) { context.insert(SumiTag(id: r.id, name: r.name, createdAt: r.createdAt, isArchived: r.isArchived)); inserted += 1 }
        for r in backup.transactions where !transactionIDs.contains(r.id) {
            context.insert(SumiTransaction(id: r.id, kind: TransactionKind(rawValue: r.kind) ?? .expense, occurredAt: r.occurredAt, amountMinor: r.amountMinor, currencyCode: r.currencyCode, ledgerID: r.ledgerID, accountID: r.accountID, destinationAccountID: r.destinationAccountID, destinationAmountMinor: r.destinationAmountMinor, destinationCurrencyCode: r.destinationCurrencyCode, destinationOccurredAt: r.destinationOccurredAt, destinationSourceFingerprint: r.destinationSourceFingerprint, categoryID: r.categoryID, tagIDs: r.tagIDs, relatedTransactionID: r.relatedTransactionID, transferGroupID: r.transferGroupID, counterparty: r.counterparty, note: r.note, sourceFingerprint: r.sourceFingerprint, createdAt: r.createdAt, updatedAt: r.updatedAt)); inserted += 1
        }
        for r in backup.cryptoAccounts ?? [] where !cryptoAccountIDs.contains(r.id) {
            context.insert(CryptoAccount(id: r.id, name: r.name, platform: r.platform, type: CryptoAccountType(rawValue: r.type) ?? .exchangeFunding, createdAt: r.createdAt, isArchived: r.isArchived, sortOrder: r.sortOrder)); inserted += 1
        }
        for r in backup.cryptoTransactions ?? [] where !cryptoTransactionIDs.contains(r.id) {
            context.insert(CryptoTransaction(id: r.id, kind: CryptoTransactionKind(rawValue: r.kind) ?? .transfer, occurredAt: r.occurredAt, sourceAccountID: r.sourceAccountID, destinationAccountID: r.destinationAccountID, assetSymbol: r.assetSymbol, quantityText: r.quantityText, receivedAssetSymbol: r.receivedAssetSymbol, receivedQuantityText: r.receivedQuantityText, fiatAmountMinor: r.fiatAmountMinor, fiatCurrencyCode: r.fiatCurrencyCode, linkedFiatTransactionID: r.linkedFiatTransactionID, feeAssetSymbol: r.feeAssetSymbol, feeQuantityText: r.feeQuantityText, counterparty: r.counterparty, note: r.note, sourceFingerprint: r.sourceFingerprint, createdAt: r.createdAt, updatedAt: r.updatedAt)); inserted += 1
        }
        for r in backup.creditPaymentAllocations ?? [] where !allocationIDs.contains(r.id) {
            context.insert(CreditPaymentAllocation(id: r.id, transactionID: r.transactionID, accountID: r.accountID,
                                                   targetMonth: r.targetMonth, amountMinor: r.amountMinor, createdAt: r.createdAt)); inserted += 1
        }
        for r in backup.creditStatementConfirmations ?? [] where !confirmationIDs.contains(r.id) {
            context.insert(CreditStatementConfirmation(id: r.id, accountID: r.accountID,
                accountMonthKey: r.accountMonthKey, monthKey: r.monthKey,
                dueDay: r.dueDay, confirmedOutstandingMinor: r.confirmedOutstandingMinor,
                confirmedAt: r.confirmedAt, sourceNote: r.sourceNote,
                statementTotalMinor: r.statementTotalMinor, refundMinor: r.refundMinor,
                repaidMinor: r.repaidMinor, statementPeriod: r.statementPeriod)); inserted += 1
        }
        for r in backup.octopusCardProfiles ?? [] where !profileIDs.contains(r.id) {
            context.insert(OctopusCardProfile(id: r.id, cardAccountID: r.cardAccountID,
                legacyDepositAccountID: r.legacyDepositAccountID, refundableDepositMinor: r.refundableDepositMinor,
                depositStatusRawValue: r.depositStatusRawValue, returnedAt: r.returnedAt,
                returnTransactionID: r.returnTransactionID)); inserted += 1
        }
        for r in backup.yieldConfigurations ?? [] where !yieldConfigurationIDs.contains(r.id) {
            context.insert(YieldConfiguration(id: r.id, accountID: r.accountID, ledgerID: r.ledgerID,
                isEnabled: r.isEnabled, rateMode: YieldRateMode(rawValue: r.rateMode) ?? .fixedAnnualRate,
                annualRatePercentText: r.annualRatePercentText, effectiveDate: r.effectiveDate,
                timeZoneIdentifier: r.timeZoneIdentifier, promptHour: r.promptHour, promptMinute: r.promptMinute,
                dayCount: r.dayCount, productName: r.productName, productCode: r.productCode,
                shareClass: r.shareClass, createdAt: r.createdAt, validUntil: r.validUntil,
                supersedesConfigurationID: r.supersedesConfigurationID, updatedAt: r.updatedAt)); inserted += 1
        }
        for r in backup.yieldReviewRecords ?? [] where !yieldReviewKeys.contains("\(r.configurationID.uuidString)|\(r.localDateKey)") {
            context.insert(YieldReviewRecord(configurationID: r.configurationID, accountID: r.accountID,
                localDateKey: r.localDateKey, expectedMinor: r.expectedMinor, confirmedMinor: r.confirmedMinor,
                status: r.status, transactionID: r.transactionID, reviewedAt: r.reviewedAt)); inserted += 1
        }
        for r in backup.transactionReviewRecords ?? [] where !transactionReviewIDs.contains(r.transactionID) {
            context.insert(TransactionReviewRecord(transactionID: r.transactionID, status: r.status,
                confirmedMeaning: r.confirmedMeaningRawValue.flatMap(HistoryReviewMeaning.init(rawValue:)), userNote: r.userNote,
                sourceKindRawValue: r.sourceKindRawValue, sourceCategoryID: r.sourceCategoryID,
                sourceUpdatedAt: r.sourceUpdatedAt, reviewedAt: r.reviewedAt)); inserted += 1
        }
        for r in backup.categoryAliases ?? [] where !aliasIDs.contains(r.originalCategoryID) {
            context.insert(CategoryAliasRecord(originalCategoryID: r.originalCategoryID,
                canonicalCategoryID: r.canonicalCategoryID, originalName: r.originalName, createdAt: r.createdAt)); inserted += 1
        }
        for r in backup.categoryMerges ?? [] where !categoryMergeIDs.contains(r.id) {
            context.insert(CategoryMergeRecord(id: r.id, ledgerID: r.ledgerID,
                sourceCategoryID: r.sourceCategoryID, targetCategoryID: r.targetCategoryID,
                affectedTransactionIDs: r.affectedTransactionIDs, mergedAt: r.mergedAt,
                isReversed: r.isReversed)); inserted += 1
        }
        for r in backup.categoryRenames ?? [] where !categoryRenameIDs.contains(r.id) {
            context.insert(CategoryRenameRecord(id: r.id, categoryID: r.categoryID, ledgerID: r.ledgerID,
                oldName: r.oldName, newName: r.newName, renamedAt: r.renamedAt, isReversed: r.isReversed)); inserted += 1
        }
        for r in backup.loanCases ?? [] where !loanCaseIDs.contains(r.id) {
            let item = LoanCase(id: r.id, direction: LoanDirection(rawValue: r.directionRawValue) ?? .borrowed,
                counterparty: r.counterparty, currencyCode: r.currencyCode, principalMinor: r.principalMinor,
                ledgerID: r.ledgerID, cashAccountID: r.cashAccountID, positionAccountID: r.positionAccountID,
                principalTransactionID: r.principalTransactionID, occurredAt: r.occurredAt, note: r.note)
            item.settledPrincipalMinor = r.settledPrincipalMinor; item.isCancelled = r.isCancelled
            context.insert(item); inserted += 1
        }
        for r in backup.loanPayments ?? [] where !loanPaymentIDs.contains(r.id) {
            let payment = LoanPayment(id: r.id, caseID: r.caseID, principalMinor: r.principalMinor,
                interestMinor: r.interestMinor, principalTransactionID: r.principalTransactionID,
                interestTransactionID: r.interestTransactionID, occurredAt: r.occurredAt, note: r.note)
            payment.isReversed = r.isReversed; context.insert(payment); inserted += 1
        }
        for r in backup.recoveryLinks ?? [] where !recoveryLinkIDs.contains(r.id) {
            context.insert(RecoveryLink(id: r.id, kind: RecoveryLinkKind(rawValue: r.kindRawValue) ?? .refund,
                originalTransactionID: r.originalTransactionID, recoveryTransactionID: r.recoveryTransactionID,
                allocatedMinor: r.allocatedMinor, currencyCode: r.currencyCode, note: r.note, createdAt: r.createdAt)); inserted += 1
        }
        for r in backup.commuteTemplates ?? [] where !commuteTemplateIDs.contains(r.id) {
            let template = CommuteTemplate(id: r.id, name: r.name, outboundCounterparty: r.outboundCounterparty,
                returnCounterparty: r.returnCounterparty, outboundAmountMinor: r.outboundAmountMinor,
                returnAmountMinor: r.returnAmountMinor, currencyCode: r.currencyCode, ledgerID: r.ledgerID,
                accountID: r.accountID, categoryID: r.categoryID, outboundHour: r.outboundHour,
                outboundMinute: r.outboundMinute, returnHour: r.returnHour, returnMinute: r.returnMinute)
            template.isArchived = r.isArchived; context.insert(template); inserted += 1
        }
        for r in backup.commutePostings ?? [] where !commutePostingIDs.contains(r.id) {
            context.insert(CommutePosting(id: r.id, templateID: r.templateID,
                outboundTransactionID: r.outboundTransactionID, returnTransactionID: r.returnTransactionID,
                postedAt: r.postedAt, isReversed: r.isReversed)); inserted += 1
        }
        for r in backup.transactionComponents ?? [] where !transactionComponentIDs.contains(r.id) {
            context.insert(TransactionComponent(id: r.id, transactionID: r.transactionID,
                kind: TransactionComponentKind(rawValue: r.kindRawValue) ?? .base,
                amountMinor: r.amountMinor, note: r.note, createdAt: r.createdAt)); inserted += 1
        }
        for r in backup.linkedCashAdjustments ?? [] where !linkedAdjustmentIDs.contains(r.id) {
            context.insert(LinkedCashAdjustment(id: r.id, parentTransactionID: r.parentTransactionID,
                transactionID: r.transactionID, kind: LinkedAdjustmentKind(rawValue: r.kindRawValue) ?? .fee,
                amountMinor: r.amountMinor, accountID: r.accountID, currencyCode: r.currencyCode,
                createdAt: r.createdAt, isReversed: r.isReversed)); inserted += 1
        }
        for r in backup.installmentPlans ?? [] where !installmentPlanIDs.contains(r.id) {
            context.insert(InstallmentPlan(id:r.id,accountID:r.accountID,sourceTransactionID:r.sourceTransactionID,createdPurchaseTransactionID:r.createdPurchaseTransactionID,title:r.title,currencyCode:r.currencyCode,principalMinor:r.principalMinor,totalFeeMinor:r.totalFeeMinor,periodCount:r.periodCount,firstMonthKey:r.firstMonthKey,dueDay:r.dueDay,createdAt:r.createdAt,updatedAt:r.updatedAt,isArchived:r.isArchived)); inserted += 1
        }
        for r in backup.installmentPlanRevisions ?? [] where !installmentRevisionIDs.contains(r.id) {
            context.insert(InstallmentPlanRevision(id:r.id,planID:r.planID,action:r.action,snapshotJSON:r.snapshotJSON,createdAt:r.createdAt)); inserted += 1
        }
        try context.save()
        return inserted
    }
}
