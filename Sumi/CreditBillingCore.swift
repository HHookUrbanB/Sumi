import Foundation

struct CreditAllocationValue: Equatable {
    let transactionID: UUID
    let targetMonth: String
    let amountMinor: Int64
}

struct CreditStatementAllocationValue: Equatable {
    let accountID: UUID
    let targetMonth: String
    let amountMinor: Int64
    let createdAt: Date
}

struct CreditLedgerEntry: Equatable {
    let occurredAt: Date
    let effectMinor: Int64
}

struct CreditLedgerMonthSummary: Equatable, Identifiable {
    let monthKey: String
    let spentMinor: Int64
    let depositedOrRefundedMinor: Int64
    let netMinor: Int64
    let endingBalanceMinor: Int64

    var id: String { monthKey }
}

enum CreditBillingCore {
    /// Calendar-month cash-flow summary. This deliberately does not assign a
    /// payment to a statement period: statement allocation needs separate
    /// evidence. Ending balances are reconstructed backwards from a confirmed
    /// current balance, so an unknown balance before the first imported row is
    /// never invented.
    static func ledgerMonthSummaries(entries: [CreditLedgerEntry], currentBalanceMinor: Int64,
                                     calendar: Calendar) -> [CreditLedgerMonthSummary] {
        var grouped: [String: (spent: Int64, deposited: Int64, net: Int64)] = [:]
        for entry in entries {
            let components = calendar.dateComponents([.year, .month], from: entry.occurredAt)
            guard let year = components.year, let month = components.month else { continue }
            let key = String(format: "%04d-%02d", year, month)
            if entry.effectMinor < 0 {
                grouped[key, default: (0, 0, 0)].spent += abs(entry.effectMinor)
            } else if entry.effectMinor > 0 {
                grouped[key, default: (0, 0, 0)].deposited += entry.effectMinor
            }
            grouped[key, default: (0, 0, 0)].net += entry.effectMinor
        }

        var ending = currentBalanceMinor
        var result: [CreditLedgerMonthSummary] = []
        for key in grouped.keys.sorted(by: >) {
            guard let values = grouped[key] else { continue }
            result.append(.init(monthKey: key, spentMinor: values.spent,
                                depositedOrRefundedMinor: values.deposited,
                                netMinor: values.net, endingBalanceMinor: ending))
            ending -= values.net
        }
        return result
    }

    static func paidByMonth(allocations: [CreditAllocationValue], availableByTransaction: [UUID: Int64]) -> [String: Int64] {
        var used: [UUID: Int64] = [:]
        var result: [String: Int64] = [:]
        for allocation in allocations where allocation.amountMinor > 0 && allocation.targetMonth.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil {
            let available = max(0, availableByTransaction[allocation.transactionID] ?? 0)
            let remaining = max(0, available - (used[allocation.transactionID] ?? 0))
            let accepted = min(allocation.amountMinor, remaining)
            guard accepted > 0 else { continue }
            used[allocation.transactionID, default: 0] += accepted
            result[allocation.targetMonth, default: 0] += accepted
        }
        return result
    }

    static func confirmedRemainingMinor(confirmedMinor: Int64, confirmedAt: Date, accountID: UUID,
                                        monthKey: String, allocations: [CreditStatementAllocationValue]) -> Int64 {
        let paidLater = allocations.filter {
            $0.accountID == accountID && $0.targetMonth == monthKey && $0.createdAt >= confirmedAt
        }.reduce(Int64(0)) { $0 + max(0, $1.amountMinor) }
        return max(0, confirmedMinor - paidLater)
    }
}
