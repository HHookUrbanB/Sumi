import Foundation

/// Parses the WeChat Pay bill export (微信支付账单明细), downloaded from
/// 我 → 服务 → 钱包 → 账单 → 下载账单 as CSV (UTF-8, often with BOM) or as
/// .xlsx (read through `XLSXReader`, which renders it to the same CSV text).
///
/// Layout: a preamble (nickname, period, totals, notices), a dashed
/// "微信支付账单明细列表" separator, the header row starting with 交易时间,
/// then one row per transaction. 收/支 is 支出, 收入 or "/" (neutral: 零钱提现,
/// 零钱通 transfers, credit-card repayments …).
enum WeChatStatementParser: StatementParser {
    static let sourceID = "wechat"
    static let displayName = "微信支付"

    private enum Column: CaseIterable {
        case time, type, counterparty, item, direction, amount, method, status, orderID, merchantOrderID, remark

        /// Accepted header spellings; exports have changed wording over time.
        var names: [String] {
            switch self {
            case .time: ["交易时间"]
            case .type: ["交易类型"]
            case .counterparty: ["交易对方"]
            case .item: ["商品", "商品名称"]
            case .direction: ["收/支", "收/支/其他"]
            case .amount: ["金额(元)", "金额（元）", "金额"]
            case .method: ["支付方式", "交易方式"]
            case .status: ["当前状态", "交易状态"]
            case .orderID: ["交易单号"]
            case .merchantOrderID: ["商户单号"]
            case .remark: ["备注"]
            }
        }
    }
    private static let requiredColumns: [Column] = [.time, .type, .direction, .amount, .status]
    private static let timeZone = TimeZone(identifier: "Asia/Shanghai")!

    /// The wording that tells WeChat's and QQ Wallet's otherwise identical
    /// exports apart (QQ: "QQ钱包账单明细").
    static let qqWalletMarker = "QQ钱包"

    static func canParse(_ text: String) -> Bool {
        flavor(of: text)?.sourceID == sourceID
    }

    /// Which Tencent export `text` is, or nil when it has no bill header.
    static func flavor(of text: String) -> TencentBillFlavor? {
        let lines = lines(of: text)
        guard let headerIndex = headerLineIndex(in: lines) else { return nil }
        return isQQWalletBill(lines[..<headerIndex]) ? .qqWallet : .weChat
    }

    /// Only the export's own title lines identify it: the first non-empty
    /// line ("QQ钱包账单明细") and the dashed separator right above the header
    /// ("----QQ钱包账单明细列表----"). Free text such as a nickname may contain
    /// anything and is never looked at.
    static func isQQWalletBill(_ preamble: ArraySlice<String>) -> Bool {
        let cells = preamble.map { CSVLine.split($0).first ?? "" }.filter { !$0.isEmpty }
        let title = cells.first ?? ""
        let separator = cells.last { $0.hasPrefix("---") } ?? ""
        func names(_ text: String, _ bill: String) -> Bool {
            text.trimmingCharacters(in: CharacterSet(charactersIn: "-")) == bill
        }
        return names(title, qqWalletMarker + "账单明细") || names(separator, qqWalletMarker + "账单明细列表")
    }

    static func parse(_ text: String) throws -> ParsedStatement {
        try parse(text, flavor: .weChat)
    }

    /// Parses WeChat's layout; QQ Wallet exports the same columns.
    static func parse(_ text: String, flavor: TencentBillFlavor) throws -> ParsedStatement {
        let sourceID = flavor.sourceID
        let displayName = flavor.displayName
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
            guard let occurredAt = parseDate(value(.time)) else {
                if fields.count >= requiredColumns.count {
                    errors.append(StatementRowError(line: lineNumber, message: "无法识别交易时间“\(value(.time))”"))
                }
                continue
            }
            guard let amountMinor = parseAmountMinor(value(.amount)) else {
                errors.append(StatementRowError(line: lineNumber, message: "无法识别金额“\(value(.amount))”"))
                continue
            }
            var direction: StatementDirection
            switch value(.direction) {
            case "支出": direction = .outflow
            case "收入": direction = .inflow
            case "", "其他", "不计收支": direction = .neutral
            default:
                errors.append(StatementRowError(line: lineNumber, message: "无法识别收/支类型“\(value(.direction))”"))
                continue
            }
            let counterparty = value(.counterparty)
            if flavor.isMovement(value(.type), counterparty) { direction = .neutral }
            let noteParts = [value(.item), value(.remark)].filter { !$0.isEmpty }
            let orderID = value(.orderID)
            let status = value(.status)
            var row = StatementRow(
                line: lineNumber, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "CNY",
                direction: direction, counterparty: counterparty,
                note: noteParts.joined(separator: " · "), sourceCategory: value(.type),
                paymentMethod: flavor.paymentMethod(value(.method), direction), status: status, sourceTransactionID: orderID,
                fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: orderID,
                                                       occurredAt: occurredAt, amountMinor: amountMinor,
                                                       direction: direction, counterparty: counterparty))
            row.settlement = flavor.settlement(status)
            row.itemDescription = value(.item)
            row.reviewReason = combinedFundingReason(value(.method))
            rows.append(row)
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)账单",
                               rows: StatementFingerprint.disambiguate(rows), errors: errors)
    }

    /// WeChat statuses rarely say 成功: 已转账, 对方已收钱, 已存入零钱,
    /// 提现已到账, 已全额退款, 已退款(￥x) … are all final.
    static let failedKeywords = ["失败", "关闭", "已退还", "已退回", "拒收", "撤销", "取消", "已过期", "未支付"]
    static let pendingKeywords = ["待", "中", "等待", "处理"]
    static let settledKeywords = ["成功", "完成", "已"]

    static func settlement(for status: String) -> StatementSettlement {
        if failedKeywords.contains(where: { status.contains($0) }) { return .failed }
        if pendingKeywords.contains(where: { status.contains($0) }) { return .pending }
        if settledKeywords.contains(where: { status.contains($0) }) { return .settled }
        return .pending
    }

    /// Separators WeChat and users' tools use between funding sources.
    static let fundingSeparators: [Character] = ["&", "+", "＋", "、", ",", "，", "/", ";", "；"]

    /// One payment funded by several sources (e.g. 零钱 plus a bank card) has
    /// no per-source split in the export, so it cannot be mapped to a single
    /// account; such rows go to review instead of being imported.
    static func combinedFundingReason(_ method: String) -> String? {
        let parts = method.split(whereSeparator: { fundingSeparators.contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count > 1 else { return nil }
        return "支付方式“\(method)”包含多个资金来源，账单没有拆分金额，请人工确认"
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func headerLineIndex(in lines: [String]) -> Int? {
        lines.prefix(80).firstIndex { line in
            let fields = CSVLine.split(line)
            return fields.first == "交易时间" && fields.contains("交易类型")
                && Column.direction.names.contains(where: fields.contains)
                && Column.status.names.contains(where: fields.contains)
        }
    }

    static func parseDate(_ text: String) -> Date? {
        if let date = AlipayStatementParser.parseDate(text) { return date }
        // .xlsx cells may hold an Excel serial date instead of text.
        return XLSXReader.date(fromSerial: text.trimmingCharacters(in: .whitespaces), timeZone: timeZone)
    }

    /// "¥12.00" / "￥1,234.50" → minor units.
    static func parseAmountMinor(_ text: String) -> Int64? {
        AlipayStatementParser.parseAmountMinor(text.replacingOccurrences(of: "￥", with: ""))
    }
}

/// The differences between WeChat Pay's bill export and QQ Wallet's, which
/// shares WeChat's columns but differs in wording.
struct TencentBillFlavor {
    let sourceID: String
    let displayName: String
    let settlement: (String) -> StatementSettlement
    /// Whether a row moves money between the user's own accounts although the
    /// export marks it 收入 or 支出.
    let isMovement: (_ type: String, _ counterparty: String) -> Bool
    /// The payment method used for account mapping ("" when not stated).
    let paymentMethod: (_ method: String, _ direction: StatementDirection) -> String

    static let weChat = TencentBillFlavor(
        sourceID: WeChatStatementParser.sourceID, displayName: WeChatStatementParser.displayName,
        settlement: WeChatStatementParser.settlement(for:), isMovement: { _, _ in false }, paymentMethod: { method, _ in method })

    static let qqWallet = TencentBillFlavor(
        sourceID: QQWalletStatementParser.sourceID, displayName: QQWalletStatementParser.displayName,
        settlement: QQWalletStatementParser.settlement(for:), isMovement: QQWalletStatementParser.isMovement(type:counterparty:),
        paymentMethod: QQWalletStatementParser.paymentMethod(_:direction:))
}
