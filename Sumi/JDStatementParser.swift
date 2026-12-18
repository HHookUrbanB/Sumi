import Foundation

/// Parses the JD (京东) transaction-history export (京东交易流水 CSV), requested
/// in the JD app under 我的 → 钱包 → 账单 → 导出账单.
///
/// Layout: UTF-8 with BOM; a preamble (account, period, totals, notices),
/// then the header row starting with 交易时间, then one row per transaction.
/// Columns: 交易时间, 商户名称, 交易说明, 金额, 收/付款方式, 交易状态, 收/支,
/// 交易分类, 交易订单号, 商家订单号, 备注. 收/支 is 支出, 收入 or 不计收支
/// (白条 repayments, 小金库 moves, withdrawals …). A refunded purchase keeps
/// its expense row with a note in the amount, e.g. "12.30(已全额退款)"; the
/// refund itself is a separate 收入 row.
enum JDStatementParser: StatementParser {
    static let sourceID = "jd"
    static let displayName = "京东"

    private enum Column: CaseIterable {
        case time, merchant, item, amount, method, status, direction, category, orderID, merchantOrderID, remark

        var names: [String] {
            switch self {
            case .time: ["交易时间"]
            case .merchant: ["商户名称"]
            case .item: ["交易说明"]
            case .amount: ["金额"]
            case .method: ["收/付款方式"]
            case .status: ["交易状态"]
            case .direction: ["收/支"]
            case .category: ["交易分类"]
            case .orderID: ["交易订单号"]
            case .merchantOrderID: ["商家订单号"]
            case .remark: ["备注"]
            }
        }
    }
    private static let requiredColumns: [Column] = [.time, .merchant, .amount, .status, .direction]

    static func canParse(_ text: String) -> Bool {
        headerLineIndex(in: lines(of: text)) != nil
    }

    static func parse(_ text: String) throws -> ParsedStatement {
        let lines = lines(of: text)
        guard let headerIndex = headerLineIndex(in: lines) else { throw StatementImportError.missingHeader(displayName) }
        let header = CSVLine.split(lines[headerIndex])
        var columns: [Column: Int] = [:]
        for column in Column.allCases {
            if let index = header.firstIndex(where: { column.names.contains($0) }) { columns[column] = index }
        }
        guard requiredColumns.allSatisfy({ columns[$0] != nil }) else { throw StatementImportError.missingHeader(displayName) }

        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        for index in (headerIndex + 1)..<lines.count {
            let raw = lines[index]
            let lineNumber = index + 1
            if raw.trimmingCharacters(in: .whitespaces).isEmpty || raw.hasPrefix("---") { continue }
            let fields = CSVLine.split(raw)
            if fields.allSatisfy(\.isEmpty) { continue }
            func value(_ column: Column) -> String {
                guard let i = columns[column], i < fields.count else { return "" }
                let text = fields[i]
                return text == "/" ? "" : text
            }
            guard let occurredAt = AlipayStatementParser.parseDate(value(.time)) else {
                if fields.count >= requiredColumns.count {
                    errors.append(StatementRowError(line: lineNumber, message: "无法识别交易时间“\(value(.time))”"))
                }
                continue
            }
            guard let amountMinor = parseAmountMinor(value(.amount)) else {
                errors.append(StatementRowError(line: lineNumber, message: "无法识别金额“\(value(.amount))”"))
                continue
            }
            let direction: StatementDirection
            switch value(.direction) {
            case "支出": direction = .outflow
            case "收入": direction = .inflow
            case "不计收支", "": direction = .neutral
            default:
                errors.append(StatementRowError(line: lineNumber, message: "无法识别收/支类型“\(value(.direction))”"))
                continue
            }
            let counterparty = value(.merchant)
            let orderID = value(.orderID)
            let status = value(.status)
            let method = value(.method)
            var row = StatementRow(
                line: lineNumber, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "CNY",
                direction: direction, counterparty: counterparty,
                note: [value(.item), value(.remark)].filter { !$0.isEmpty }.joined(separator: " · "),
                sourceCategory: value(.category), paymentMethod: method, status: status,
                sourceTransactionID: orderID,
                fingerprint: fingerprint(orderID: orderID, occurredAt: occurredAt, amountMinor: amountMinor,
                                         direction: direction, counterparty: counterparty))
            row.settlement = settlement(for: status)
            let grouping = grouping(category: value(.category), item: value(.item), status: status, amount: value(.amount))
            row.groupingCategory = grouping.category
            row.itemDescription = grouping.text
            row.reviewReason = WeChatStatementParser.combinedFundingReason(method)
            rows.append(row)
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)账单",
                               rows: separateSharedOrderIDs(StatementFingerprint.disambiguate(rows)), errors: errors)
    }

    /// JD reuses 交易订单号: a purchase and its refund, or one order paid in
    /// several charges, share it. The fingerprint therefore adds the time and
    /// amount. Status and 收/支 are left out on purpose: JD rewrites them after
    /// a refund (支出 → 不计收支), and a re-export must still dedupe.
    static func fingerprint(orderID: String, occurredAt: Date, amountMinor: Int64,
                            direction: StatementDirection, counterparty: String) -> String {
        let id = orderID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return StatementFingerprint.make(sourceID: sourceID, transactionID: "", occurredAt: occurredAt,
                                             amountMinor: amountMinor, direction: direction, counterparty: counterparty)
        }
        return "\(sourceID)|\(id)|\(Int(occurredAt.timeIntervalSince1970))|\(amountMinor)"
    }

    /// Rows that still collide (same order, time and amount) cannot be told
    /// apart: keep them all with "#2", "#3"… and send them to review.
    static func separateSharedOrderIDs(_ rows: [StatementRow]) -> [StatementRow] {
        let groups = Dictionary(grouping: rows.indices.filter { !rows[$0].sourceTransactionID.isEmpty }) { rows[$0].fingerprint }
        var result = rows
        for indices in groups.values where indices.count > 1 {
            for (occurrence, index) in indices.enumerated() {
                if occurrence > 0 { result[index].fingerprint += "#\(occurrence + 1)" }
                result[index].isAmbiguousTwin = true
            }
        }
        return result
    }

    /// JD's product categories (one or more, space-separated, e.g.
    /// "其他网购 电脑办公"). Only rows in these are folded into the fixed 购物
    /// types; every other category, including 转账红包, 白条, 小金库, 其他 or
    /// an unknown one, keeps its own category and description so different
    /// movements never share one route.
    static let shoppingCategories: Set<String> = [
        "网购", "其他网购", "食品酒饮", "电脑办公", "手机通讯", "医疗保健", "数码电器", "清洁纸品", "美妆个护",
        "图书文娱", "日用百货", "文体玩具", "休闲娱乐", "家居家装", "钟表眼镜", "汽车用品", "教育培训", "运动户外",
        "鞋服箱包", "二手商品", "母婴用品", "服饰内衣", "生活服务", "家用电器", "生鲜", "宠物生活", "珠宝首饰",
    ]

    static func isShoppingCategory(_ category: String) -> Bool {
        let parts = category.split(separator: " ").map(String.init)
        return !parts.isEmpty && parts.allSatisfy(shoppingCategories.contains)
    }

    /// How a 不计收支 row is grouped into a type. JD also marks shopping as
    /// 不计收支 (fully refunded purchases, their refunds, pay-later orders),
    /// tagged with per-product categories; those collapse into a few fixed
    /// 购物 kinds instead of one type per product.
    static func grouping(category: String, item: String, status: String, amount: String) -> (category: String?, text: String) {
        let isRefund = status.contains("退款") || item.contains("退款")
        // A purchase whose amount carries a refund note is shopping whatever its category says.
        if amount.contains("退款") { return ("购物", "已退款的购物") }
        guard isShoppingCategory(category) else { return (nil, isRefund ? "退款" : item) }
        return ("购物", isRefund ? "退款" : "购物（不计收支）")
    }

    /// JD statuses: 交易成功, 还款成功, 退款成功, 转出到账, 取现成功 … are
    /// final. Pre-authorisation holds and releases (预授权冻结成功 / 解冻成功)
    /// move no money and are skipped; 预授权支付成功 is the real charge.
    static let failedKeywords = ["冻结", "解冻", "关闭", "失败", "取消", "撤销", "已退回"]
    static let pendingKeywords = ["待", "处理中", "进行中", "等待"]
    static let settledKeywords = ["成功", "到账", "完成"]

    static func settlement(for status: String) -> StatementSettlement {
        if failedKeywords.contains(where: { status.contains($0) }) { return .failed }
        if pendingKeywords.contains(where: { status.contains($0) }) { return .pending }
        if settledKeywords.contains(where: { status.contains($0) }) { return .settled }
        return .pending
    }

    /// "12.30" / "12.30(已全额退款)" / "12.30(已退款5.00)" → 1230. The
    /// bracketed note describes a later refund row; the charge itself stands.
    static func parseAmountMinor(_ text: String) -> Int64? {
        var amount = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = amount.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            let note = amount[open...]
            guard note.contains("退款") else { return nil }
            amount = String(amount[..<open])
        }
        return WeChatStatementParser.parseAmountMinor(amount)
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func headerLineIndex(in lines: [String]) -> Int? {
        lines.prefix(80).firstIndex { line in
            let fields = CSVLine.split(line)
            return fields.first == "交易时间" && fields.contains("商户名称") && fields.contains("交易说明")
                && fields.contains("收/支")
        }
    }
}
