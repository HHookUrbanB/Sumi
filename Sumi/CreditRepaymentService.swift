import Foundation
import SwiftData

@Model final class CreditPaymentAllocation {
    @Attribute(.unique) var id: UUID
    var transactionID: UUID
    var accountID: UUID
    var targetMonth: String
    var amountMinor: Int64
    var createdAt: Date
    init(id: UUID = UUID(), transactionID: UUID, accountID: UUID, targetMonth: String,
         amountMinor: Int64, createdAt: Date = .now) {
        self.id = id; self.transactionID = transactionID; self.accountID = accountID
        self.targetMonth = targetMonth; self.amountMinor = amountMinor; self.createdAt = createdAt
    }
}

enum CreditRepaymentService {
    struct Saved { let transaction: SumiTransaction; let allocation: CreditPaymentAllocation }

    @MainActor static func save(transaction: SumiTransaction? = nil,
                                allocation: CreditPaymentAllocation? = nil,
                                creditAccountID: UUID, sourceAccountID: UUID, ledgerID: UUID,
                                currencyCode: String, targetMonth: String, amountMinor: Int64,
                                occurredAt: Date, into context: ModelContext,
                                failureAfterMutations: Int? = nil) throws -> Saved {
        guard amountMinor > 0,
              targetMonth.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil,
              creditAccountID != sourceAccountID else { throw CreditRepaymentError.invalidInput }
        var mutation = 0
        func changed() throws {
            mutation += 1
            if failureAfterMutations == mutation { throw CreditRepaymentError.injectedFailure }
        }
        do {
            let row: SumiTransaction
            if let transaction {
                guard transaction.kind == .transfer,
                      transaction.destinationAccountID == creditAccountID,
                      allocation?.transactionID == transaction.id,
                      allocation?.accountID == creditAccountID else { throw CreditRepaymentError.stateMismatch }
                row = transaction
                transaction.accountID = sourceAccountID; transaction.occurredAt = occurredAt
                transaction.amountMinor = amountMinor; transaction.currencyCode = currencyCode
                transaction.destinationAmountMinor = amountMinor; transaction.destinationCurrencyCode = currencyCode
                transaction.updatedAt = .now; try changed()
            } else {
                row = SumiTransaction(kind: .transfer, occurredAt: occurredAt, amountMinor: amountMinor,
                    currencyCode: currencyCode, ledgerID: ledgerID, accountID: sourceAccountID,
                    destinationAccountID: creditAccountID, destinationAmountMinor: amountMinor,
                    destinationCurrencyCode: currencyCode, counterparty: "信用账户还款",
                    note: "用户确认已实际还款；目标账期 \(targetMonth)。仅记账，不发起付款。",
                    sourceFingerprint: "MANUAL-CREDIT-REPAYMENT|\(UUID().uuidString)")
                context.insert(row); try changed()
            }
            let savedAllocation: CreditPaymentAllocation
            if let allocation {
                savedAllocation = allocation
                allocation.targetMonth = targetMonth; allocation.amountMinor = amountMinor; allocation.createdAt = .now
                try changed()
            } else {
                savedAllocation = CreditPaymentAllocation(transactionID: row.id, accountID: creditAccountID,
                                                           targetMonth: targetMonth, amountMinor: amountMinor)
                context.insert(savedAllocation); try changed()
            }
            try context.save()
            return Saved(transaction: row, allocation: savedAllocation)
        } catch {
            context.rollback()
            throw error
        }
    }

    @MainActor static func delete(transaction: SumiTransaction, allocation: CreditPaymentAllocation,
                                  from context: ModelContext, failureAfterMutations: Int? = nil) throws {
        guard allocation.transactionID == transaction.id else { throw CreditRepaymentError.stateMismatch }
        do {
            context.delete(allocation)
            if failureAfterMutations == 1 { throw CreditRepaymentError.injectedFailure }
            context.delete(transaction)
            if failureAfterMutations == 2 { throw CreditRepaymentError.injectedFailure }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}

enum CreditRepaymentError: LocalizedError {
    case invalidInput, stateMismatch, injectedFailure
    var errorDescription: String? {
        switch self {
        case .invalidInput: "还款来源、金额或目标账期无效。"
        case .stateMismatch: "还款记录已变化，未保存本次操作。"
        case .injectedFailure: "Injected credit repayment failure."
        }
    }
}
