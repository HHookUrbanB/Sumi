import Foundation
import SwiftData

/// A user-confirmed credit statement fact (outstanding amount, due day and,
/// when known, the statement total). Shown by CreditBillingView.
@Model final class CreditStatementConfirmation {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var accountMonthKey: String
    var accountID: UUID
    var monthKey: String
    var dueDay: Int
    var confirmedOutstandingMinor: Int64
    var confirmedAt: Date
    var sourceNote: String
    var statementTotalMinor: Int64?
    var refundMinor: Int64?
    var repaidMinor: Int64?
    var statementPeriod: String?
    init(id: UUID = UUID(), accountID: UUID, accountMonthKey: String? = nil,
         monthKey: String, dueDay: Int, confirmedOutstandingMinor: Int64,
         confirmedAt: Date = .now, sourceNote: String, statementTotalMinor: Int64? = nil,
         refundMinor: Int64? = nil, repaidMinor: Int64? = nil, statementPeriod: String? = nil) {
        self.id = id; self.accountMonthKey = accountMonthKey ?? "\(accountID.uuidString)|\(monthKey)"; self.accountID = accountID
        self.monthKey = monthKey; self.dueDay = dueDay; self.confirmedOutstandingMinor = confirmedOutstandingMinor
        self.confirmedAt = confirmedAt; self.sourceNote = sourceNote
        self.statementTotalMinor = statementTotalMinor; self.refundMinor = refundMinor
        self.repaidMinor = repaidMinor; self.statementPeriod = statementPeriod
    }
}

/// An archived copy of a transaction that an import turned into zero-effect
/// evidence, so the original values stay auditable and restorable from backup.
@Model final class ImportEvidenceRecord {
    @Attribute(.unique) var sourceFingerprint: String
    @Attribute(.unique) var id: UUID
    var originalTransactionID: UUID
    var ledgerID: UUID
    var accountID: UUID
    var destinationAccountID: UUID?
    var destinationAmountMinor: Int64?
    var destinationCurrencyCode: String?
    var destinationOccurredAt: Date?
    var destinationSourceFingerprint: String?
    var categoryID: UUID?
    var tagIDs: [UUID]
    var relatedTransactionID: UUID?
    var transferGroupID: UUID?
    var originalAccountName: String
    var originalKind: String
    var amountMinor: Int64
    var currencyCode: String
    var occurredAt: Date
    var counterparty: String
    var note: String
    var archiveReason: String
    var archivedAt: Date
    var originalCreatedAt: Date
    var originalUpdatedAt: Date
    init(transaction: SumiTransaction, accountName: String, reason: String) {
        id = UUID(); sourceFingerprint = transaction.sourceFingerprint ?? "UUID|\(transaction.id.uuidString)"
        originalTransactionID = transaction.id; ledgerID = transaction.ledgerID; accountID = transaction.accountID
        destinationAccountID = transaction.destinationAccountID; destinationAmountMinor = transaction.destinationAmountMinor
        destinationCurrencyCode = transaction.destinationCurrencyCode; destinationOccurredAt = transaction.destinationOccurredAt
        destinationSourceFingerprint = transaction.destinationSourceFingerprint; categoryID = transaction.categoryID
        tagIDs = transaction.tagIDs; relatedTransactionID = transaction.relatedTransactionID; transferGroupID = transaction.transferGroupID
        originalAccountName = accountName; originalKind = transaction.kind.rawValue
        amountMinor = transaction.amountMinor; currencyCode = transaction.currencyCode; occurredAt = transaction.occurredAt
        counterparty = transaction.counterparty; note = transaction.note; archiveReason = reason
        originalCreatedAt = transaction.createdAt; originalUpdatedAt = transaction.updatedAt; archivedAt = .now
    }
}
