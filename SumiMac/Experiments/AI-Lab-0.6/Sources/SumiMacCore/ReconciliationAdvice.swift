import Foundation

public enum AdviceHint: String, Sendable {
    case consumption, refund, transfer, unknown
}

public struct ReconciliationAdvice: Sendable {
    public let proposedKind: DesktopTransactionKind?
    public let reason: String
    public let evidence: Evidence?

    public struct Evidence: Sendable {
        public enum Search: Sendable { case reverseTransfer, originalPurchase }
        public let search: Search
        public let candidates: [DesktopTransaction]
        public let competingRefunds: [DesktopTransaction]
    }

    public struct Comparison: Equatable, Sendable {
        public let before: DraftFieldValues
        public let after: DraftFieldValues?
    }

    public func comparison(for source: DesktopTransaction) -> Comparison {
        let before = DraftFieldValues(transaction: source)
        let after = proposedKind.map { kind in
            var copy = before
            copy.transactionType = kind
            return copy
        }
        return .init(before: before, after: after)
    }

    private init(proposedKind: DesktopTransactionKind?, reason: String, evidence: Evidence? = nil) {
        self.proposedKind = proposedKind
        self.reason = reason
        self.evidence = evidence
    }

    // A duplicate UUID represents one row, not a second candidate.
    private static func orderedUnique(_ items: [DesktopTransaction]) -> [DesktopTransaction] {
        var seen = Set<UUID>()
        return items.sorted {
            if $0.occurredAt != $1.occurredAt { return $0.occurredAt > $1.occurredAt }
            return $0.id.uuidString < $1.id.uuidString
        }.filter { seen.insert($0.id).inserted }
    }

    private static let refundWords = ["退款", "退货", "退回"]
    private static let refundCautions = ["失败", "待", "取消", "未", "拒绝", "申请", "预计", "处理中"]

    public static func evaluate(_ source: DesktopTransaction, hint: AdviceHint,
                                in rows: [DesktopTransaction]) -> Self {
        let text = source.counterparty + " " + source.note
        let transfer = ["转账", "转入", "转出", "充值", "提现"].contains { text.contains($0) }
        let refund = refundWords.contains { text.contains($0) }
        if (transfer && refund) || source.kind == .transfer {
            return .init(proposedKind: nil, reason: "类型不宜自动调整，请核对两端流水及原始说明。")
        }
        if transfer || hint == .transfer {
            let candidates = orderedUnique(rows.filter {
                $0.id != source.id && $0.account != source.account
                && source.amountMinor > 0 && $0.amountMinor == source.amountMinor
                && $0.currencyCode == source.currencyCode
                && abs($0.occurredAt.timeIntervalSince(source.occurredAt)) <= 86_400
                && (($0.kind == .expense && source.kind == .income)
                    || ($0.kind == .income && source.kind == .expense))
            })
            let detail = candidates.isEmpty ? "未找到同币种同金额的反向流水" :
                "找到 \(candidates.count) 笔同币种同金额的反向候选，金额相同不代表就是同一笔"
            return .init(proposedKind: nil, reason: "疑似转账。\(detail)，请核对账户和原始凭证。",
                         evidence: .init(search: .reverseTransfer, candidates: candidates, competingRefunds: []))
        }
        if refund || hint == .refund {
            if refundCautions.contains(where: { source.note.contains($0) }) {
                return .init(proposedKind: nil, reason: "说明含有待处理或失败等字样，不能确认退款已到账。")
            }
            let matches = orderedUnique(rows.filter {
                $0.id != source.id && $0.kind == .expense && $0.account == source.account
                && source.amountMinor > 0 && $0.currencyCode == source.currencyCode
                && $0.amountMinor == source.amountMinor && $0.counterparty == source.counterparty
                && !source.counterparty.isEmpty && $0.occurredAt < source.occurredAt
                && source.occurredAt.timeIntervalSince($0.occurredAt) <= 30 * 86_400
            })

            let competing = matches.count == 1 && (source.kind == .income || source.kind == .refund) ? orderedUnique(rows.filter { candidate in
                let purchase = matches[0]
                let label = candidate.counterparty + " " + candidate.note
                return candidate.id != source.id
                    && (candidate.kind == .refund || (candidate.kind == .income && refundWords.contains { label.contains($0) }))
                    && candidate.account == source.account && candidate.counterparty == source.counterparty
                    && candidate.currencyCode == source.currencyCode && candidate.amountMinor == source.amountMinor
                    && candidate.occurredAt > purchase.occurredAt
                    && candidate.occurredAt.timeIntervalSince(purchase.occurredAt) <= 30 * 86_400
                    && (candidate.kind == .refund || !refundCautions.contains { candidate.note.contains($0) })
            }) : []

            let evidence = Evidence(search: .originalPurchase, candidates: matches, competingRefunds: competing)
            if source.kind == .refund {
                return .init(proposedKind: nil, reason: "这笔已标为退款，不重复提出修改。", evidence: evidence)
            }
            guard refund, source.kind == .income else {
                return .init(proposedKind: nil, reason: "描述可能涉及退款，但资金方向或退款文字不明确。", evidence: evidence)
            }
            guard matches.count == 1 else {
                return .init(proposedKind: nil, reason: matches.isEmpty ? "没找到符合条件的原支出，先不改。" :
                    "多笔原支出符合条件，不能确认对应哪一笔。", evidence: evidence)
            }
            guard competing.isEmpty else {
                return .init(proposedKind: nil, reason: "还有其他疑似退款可能对应这笔支出，先不改。", evidence: evidence)
            }
            return .init(proposedKind: .refund, reason: "说明提到退款，找到一笔符合条件的原支出；这仍是候选，请核对凭证。",
                         evidence: evidence)
        }
        if source.kind == .expense && (hint == .consumption || text.contains("付款")) {
            return .init(proposedKind: nil, reason: "描述像商户付款，且当前已标为支出。没有建议改动。")
        }
        return .init(proposedKind: nil, reason: "证据不足，保留当前分类。")
    }
}
