import Foundation
import SwiftData

enum VerifiedBalanceAnchors {
    /// Source label for anchors the user enters in the account editor. The
    /// anchor applies from `balanceAnchorDate` forward.
    static let userEnteredSource = "User-verified balance"

    /// Anchors written by an earlier build used this source string and were
    /// verified as of the fixed cutoff below rather than their stored date.
    /// Kept so existing local data keeps its balances; no new anchors use it.
    static let legacySourceName = "User-confirmed current balance on 2026-10-04"
    static let legacyVerifiedThrough: Date = {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        components.year = 2026; components.month = 10; components.day = 4
        components.hour = 23; components.minute = 59; components.second = 59
        return components.date!
    }()

    static func effectiveDate(for account: Account) -> Date? {
        guard account.balanceAnchorMinor != nil else { return nil }
        if account.balanceAnchorSource == legacySourceName {
            // Earlier builds ignored this legacy anchor on the account named "Huabei".
            guard account.name != "Huabei" else { return nil }
            return legacyVerifiedThrough
        }
        return account.balanceAnchorDate
    }

    static func snapshot(for account: Account, transactions: [SumiTransaction]) -> AccountBalanceSnapshot {
        let raw = account.historicalOpeningEffectMinor + transactions.reduce(0) { $0 + $1.balanceEffectMinor(for: account.id) }
        guard let anchor = account.balanceAnchorMinor, let cutoff = effectiveDate(for: account) else {
            return AccountBalanceSnapshot(currentMinor: raw, rawMinor: raw, postAnchorMinor: 0)
        }
        let postAnchor = transactions.filter { $0.occurredAt > cutoff }.reduce(0) { $0 + $1.balanceEffectMinor(for: account.id) }
        return AccountBalanceSnapshot(currentMinor: anchor + postAnchor, rawMinor: raw, postAnchorMinor: postAnchor)
    }
}

struct AccountBalanceSnapshot {
    let currentMinor: Int64
    let rawMinor: Int64
    let postAnchorMinor: Int64
}

/// Declares only account histories whose imported opening state and every
/// subsequent row have been reviewed. A current-balance anchor is deliberately
/// kept separate: it is reliable from its cutoff forward, but does not make the
/// earlier history complete.
enum VerifiedHistoryCoverage {
    struct Resolution {
        let isComplete: Bool
        let openingMinor: Int64
        let cutoff: Date?
        let start: Date?
        let explanation: String
    }

    static func resolve(account: Account, importBatches: [ImportBatch],
                        transactions: [SumiTransaction]) -> Resolution {
        if account.isHistoryVerifiedComplete {
            let first = transactions.first?.occurredAt
            let opening = account.historicalOpeningEffectMinor
            let startText = first?.formatted(date: .abbreviated, time: .omitted) ?? "首笔记录"
            let openingText = opening == 0 ? "开户零余额" : "已核对历史期初"
            return Resolution(isComplete: true, openingMinor: opening, cutoff: nil, start: first,
                              explanation: "已核对完整覆盖：从\(openingText)起算（\(startText)）。")
        }

        if let cutoff = VerifiedBalanceAnchors.effectiveDate(for: account),
           let anchor = account.balanceAnchorMinor {
            return Resolution(isComplete: false, openingMinor: anchor, cutoff: cutoff, start: cutoff,
                              explanation: "逐笔余额从 \(cutoff.formatted(date: .abbreviated, time: .omitted)) 的已核对余额起算；更早记录保留，但不显示未经证实的推算余额。")
        }

        return Resolution(isComplete: false, openingMinor: account.historicalOpeningEffectMinor,
                          cutoff: .distantFuture, start: nil,
                          explanation: "此账户尚无可证明完整历史或已核对余额基线，因此不会展示未经证实的逐笔余额。")
    }
}
