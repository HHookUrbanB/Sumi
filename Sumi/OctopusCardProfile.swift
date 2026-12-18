import Foundation
import SwiftData

@Model final class OctopusCardProfile {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var cardAccountID: UUID
    var legacyDepositAccountID: UUID
    var refundableDepositMinor: Int64
    var depositStatusRawValue: String
    var returnedAt: Date?
    var returnTransactionID: UUID?

    init(id: UUID = UUID(), cardAccountID: UUID, legacyDepositAccountID: UUID,
         refundableDepositMinor: Int64, depositStatusRawValue: String = "refundable",
         returnedAt: Date? = nil, returnTransactionID: UUID? = nil) {
        self.id = id
        self.cardAccountID = cardAccountID
        self.legacyDepositAccountID = legacyDepositAccountID
        self.refundableDepositMinor = refundableDepositMinor
        self.depositStatusRawValue = depositStatusRawValue
        self.returnedAt = returnedAt
        self.returnTransactionID = returnTransactionID
    }

    var isRefundable: Bool { depositStatusRawValue == "refundable" && returnedAt == nil }
}

enum OctopusCardReturnService {
    struct Result { let storedValueRefundMinor: Int64; let depositRefundMinor: Int64; let feeMinor: Int64 }

    @MainActor static func recordReturn(cardID: UUID, destinationAccountID: UUID,
                                        storedValueRefundMinor: Int64, depositRefundMinor: Int64,
                                        feeMinor: Int64, occurredAt: Date, into context: ModelContext,
                                        failureAfterMutations: Int? = nil) throws -> Result {
        let accounts = try context.fetch(FetchDescriptor<Account>())
        guard let card = accounts.first(where: { $0.id == cardID }),
              let destination = accounts.first(where: { $0.id == destinationAccountID }),
              let profile = try context.fetch(FetchDescriptor<OctopusCardProfile>()).first(where: { $0.cardAccountID == cardID }),
              let deposit = accounts.first(where: { $0.id == profile.legacyDepositAccountID }) else {
            throw OctopusCardLifecycleError.missingDependency
        }
        guard profile.isRefundable, !card.isArchived, destination.currencyCode == "HKD",
              !destination.isArchived, destination.id != card.id, destination.id != deposit.id,
              storedValueRefundMinor >= 0, depositRefundMinor >= 0, feeMinor >= 0 else {
            throw OctopusCardLifecycleError.beforeMismatch
        }
        let rows = try context.fetch(FetchDescriptor<SumiTransaction>())
        let cardBalance = currentBalance(for: card, transactions: rows)
        let depositBalance = currentBalance(for: deposit, transactions: rows)
        guard storedValueRefundMinor <= cardBalance, depositRefundMinor <= profile.refundableDepositMinor,
              storedValueRefundMinor + depositRefundMinor + feeMinor == cardBalance + depositBalance else {
            throw OctopusCardLifecycleError.unbalancedReturn
        }
        guard let ledgerID = rows.first?.ledgerID else { throw OctopusCardLifecycleError.missingDependency }
        var mutation = 0
        var firstTransactionID: UUID?
        func changed() throws {
            mutation += 1
            if failureAfterMutations == mutation { throw OctopusCardLifecycleError.injectedFailure }
        }
        func insert(_ transaction: SumiTransaction) throws {
            context.insert(transaction); if firstTransactionID == nil { firstTransactionID = transaction.id }; try changed()
        }
        do {
            if storedValueRefundMinor > 0 {
                try insert(SumiTransaction(kind: .transfer, occurredAt: occurredAt,
                    amountMinor: storedValueRefundMinor, currencyCode: "HKD", ledgerID: ledgerID,
                    accountID: card.id, destinationAccountID: destination.id,
                    counterparty: "八达通退卡", note: "用户确认的实际储值余额退款；仅记录账本，不发起真实退款。",
                    sourceFingerprint: "MANUAL-OCTOPUS-RETURN|\(UUID().uuidString)"))
            }
            if depositRefundMinor > 0 {
                try insert(SumiTransaction(kind: .transfer, occurredAt: occurredAt,
                    amountMinor: depositRefundMinor, currencyCode: "HKD", ledgerID: ledgerID,
                    accountID: deposit.id, destinationAccountID: destination.id,
                    counterparty: "八达通可退押金", note: "用户确认的实际押金退款；仅记录账本，不发起真实退款。",
                    sourceFingerprint: "MANUAL-OCTOPUS-DEPOSIT-RETURN|\(UUID().uuidString)"))
            }
            var remainingFee = feeMinor
            let depositFee = min(remainingFee, max(0, depositBalance - depositRefundMinor))
            if depositFee > 0 {
                try insert(SumiTransaction(kind: .expense, occurredAt: occurredAt, amountMinor: depositFee,
                    currencyCode: "HKD", ledgerID: ledgerID, accountID: deposit.id,
                    counterparty: "八达通退卡扣费", note: "用户确认的退卡扣费；仅记录账本。",
                    sourceFingerprint: "MANUAL-OCTOPUS-RETURN-FEE|DEPOSIT|\(UUID().uuidString)"))
                remainingFee -= depositFee
            }
            if remainingFee > 0 {
                try insert(SumiTransaction(kind: .expense, occurredAt: occurredAt, amountMinor: remainingFee,
                    currencyCode: "HKD", ledgerID: ledgerID, accountID: card.id,
                    counterparty: "八达通退卡扣费", note: "用户确认的退卡扣费；仅记录账本。",
                    sourceFingerprint: "MANUAL-OCTOPUS-RETURN-FEE|CARD|\(UUID().uuidString)"))
            }
            card.isArchived = true; try changed()
            profile.refundableDepositMinor = 0; profile.depositStatusRawValue = "refunded"
            profile.returnedAt = occurredAt; profile.returnTransactionID = firstTransactionID; try changed()
            try context.save()
            return Result(storedValueRefundMinor: storedValueRefundMinor,
                          depositRefundMinor: depositRefundMinor, feeMinor: feeMinor)
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func currentBalance(for account: Account, transactions: [SumiTransaction]) -> Int64 {
        if let anchor = account.balanceAnchorMinor, let cutoff = account.balanceAnchorDate {
            return anchor + transactions.lazy.filter { $0.occurredAt > cutoff }
                .reduce(0) { $0 + $1.balanceEffectMinor(for: account.id) }
        }
        return account.historicalOpeningEffectMinor + transactions.reduce(0) {
            $0 + $1.balanceEffectMinor(for: account.id)
        }
    }
}

enum OctopusCardLifecycleError: LocalizedError {
    case missingDependency, beforeMismatch, afterMismatch, unbalancedReturn, injectedFailure
    var errorDescription: String? {
        switch self {
        case .missingDependency: "缺少八达通卡、押金历史或目标账户。"
        case .beforeMismatch: "八达通卡片状态已变化，未保存本次操作。"
        case .afterMismatch: "押金迁移后的状态与已核对结果不一致。"
        case .unbalancedReturn: "余额退款、押金退款与扣费必须完整结清卡内余额和可退押金。"
        case .injectedFailure: "Injected Octopus card lifecycle failure."
        }
    }
}
