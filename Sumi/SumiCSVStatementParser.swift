import Foundation

/// Sumi's own CSV format for records no platform exports: cash, screenshots
/// typed up by hand, small banks, anything. Users fill the template (shared
/// from the 导入 screen, or docs/sumi-import-template.csv) in any spreadsheet
/// app and import it like a platform statement: same preview, account
/// mapping, de-duplication and confirmation.
///
/// Columns (Chinese or English header names, any order, extra columns are
/// ignored):
///   日期 date · 金额 amount · 币种 currency · 收支 direction · 分类 category
///   · 账户 account · 对方 counterparty · 备注 note · 交易号 transaction_id
/// 日期, 金额, 收支 and 账户 are required; lines starting with # are comments.
enum SumiCSVStatementParser: StatementParser {
    static let sourceID = "sumi-csv"
    static let displayName = "Sumi 通用模板"

    enum Column: CaseIterable {
        case date, amount, currency, direction, category, account, counterparty, note, transactionID

        var names: [String] {
            switch self {
            case .date: ["日期", "date"]
            case .amount: ["金额", "amount"]
            case .currency: ["币种", "currency"]
            case .direction: ["收支", "direction"]
            case .category: ["分类", "category"]
            case .account: ["账户", "account"]
            case .counterparty: ["对方", "counterparty"]
            case .note: ["备注", "note"]
            case .transactionID: ["交易号", "transaction_id"]
            }
        }
    }
    private static let requiredColumns: [Column] = [.date, .amount, .direction, .account]

    static let template = """
    # Sumi 通用导入模板 / Sumi import template (v1)
    # 每行一笔交易；以 # 开头的行会被忽略。One transaction per row; lines starting with # are ignored.
    # 日期 date: 2030-01-31 或/or 2030-01-31 18:30
    # 金额 amount: 正数，最多两位小数 / positive, up to 2 decimals
    # 币种 currency: CNY、HKD、USD…（留空为 CNY / empty means CNY）
    # 收支 direction: 支出/expense、收入/income、不计收支/transfer
    # 分类 category: 可留空；收入且分类为“退款”记为退款 / optional; income with category 退款 is a refund
    # 账户 account: 付款或收款账户名，导入时对应到 Sumi 里的账户；同名账户用了多种币种时按币种分开对应 / mapped to a Sumi account when importing, per currency if one name is used with several
    # 交易号 transaction_id: 可留空；有的话用来去重 / optional; used to skip duplicates
    日期,金额,币种,收支,分类,账户,对方,备注,交易号

    """

    /// The empty template written to a temporary file, for sharing.
    static func templateFileURL() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Sumi导入模板.csv")
        // A BOM makes Excel open the UTF-8 file correctly.
        try Data(("\u{FEFF}" + template).utf8).write(to: url, options: .atomic)
        return url
    }

    static func canParse(_ text: String) -> Bool {
        headerLineIndex(in: lines(of: text)) != nil
    }

    static func parse(_ text: String) throws -> ParsedStatement {
        let lines = lines(of: text)
        guard let headerIndex = headerLineIndex(in: lines) else { throw StatementImportError.missingHeader(displayName) }
        let header = CSVLine.split(lines[headerIndex]).map { $0.lowercased() }
        var columns: [Column: Int] = [:]
        for column in Column.allCases {
            if let index = header.firstIndex(where: { column.names.contains($0) }) { columns[column] = index }
        }

        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        for index in (headerIndex + 1)..<lines.count {
            let raw = lines[index]
            let lineNumber = index + 1
            if isSkippable(raw) { continue }
            let fields = CSVLine.split(raw)
            if fields.allSatisfy(\.isEmpty) { continue }
            func value(_ column: Column) -> String {
                guard let i = columns[column], i < fields.count else { return "" }
                return fields[i]
            }
            guard let occurredAt = parseDate(value(.date)) else {
                errors.append(StatementRowError(line: lineNumber, message: "无法识别日期“\(value(.date))”"))
                continue
            }
            guard let amountMinor = AlipayStatementParser.parseAmountMinor(value(.amount)), amountMinor > 0 else {
                errors.append(StatementRowError(line: lineNumber, message: "金额须为正数且最多两位小数：“\(value(.amount))”"))
                continue
            }
            guard let direction = direction(value(.direction)) else {
                errors.append(StatementRowError(line: lineNumber, message: "收支须为 支出、收入 或 不计收支：“\(value(.direction))”"))
                continue
            }
            let currency = value(.currency).isEmpty ? "CNY" : value(.currency).uppercased()
            guard currency.count == 3, currency.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                errors.append(StatementRowError(line: lineNumber, message: "无法识别币种“\(value(.currency))”"))
                continue
            }
            let account = value(.account)
            guard !account.isEmpty else {
                errors.append(StatementRowError(line: lineNumber, message: "缺少账户"))
                continue
            }
            let counterparty = value(.counterparty)
            let transactionID = value(.transactionID)
            var row = StatementRow(
                line: lineNumber, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: currency,
                direction: direction, counterparty: counterparty, note: value(.note), sourceCategory: value(.category),
                paymentMethod: account, status: "已完成", sourceTransactionID: transactionID,
                fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: transactionID,
                                                       occurredAt: occurredAt, amountMinor: amountMinor,
                                                       direction: direction,
                                                       counterparty: "\(account)|\(counterparty)|\(value(.note))"))
            row.settlement = .settled
            rows.append(row)
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: displayName,
                               rows: StatementFingerprint.disambiguate(separateCurrencies(rows)), errors: errors)
    }

    /// A Sumi account holds one currency, so an account label used with
    /// several currencies is mapped per currency ("钱包 · HKD", "钱包 · USD").
    /// Labels used with one currency stay as typed.
    static func separateCurrencies(_ rows: [StatementRow]) -> [StatementRow] {
        let currencies = Dictionary(grouping: rows, by: \.paymentMethod).mapValues { Set($0.map(\.currencyCode)) }
        return rows.map { row in
            guard currencies[row.paymentMethod, default: []].count > 1 else { return row }
            var copy = StatementRow(
                line: row.line, occurredAt: row.occurredAt, amountMinor: row.amountMinor, currencyCode: row.currencyCode,
                direction: row.direction, counterparty: row.counterparty, note: row.note,
                sourceCategory: row.sourceCategory, paymentMethod: "\(row.paymentMethod) · \(row.currencyCode)",
                status: row.status, sourceTransactionID: row.sourceTransactionID, fingerprint: row.fingerprint)
            copy.settlement = row.settlement
            copy.itemDescription = row.itemDescription
            copy.groupingCategory = row.groupingCategory
            copy.reviewReason = row.reviewReason
            copy.isAmbiguousTwin = row.isAmbiguousTwin
            return copy
        }
    }

    static func direction(_ text: String) -> StatementDirection? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "支出", "expense": .outflow
        case "收入", "income": .inflow
        case "不计收支", "transfer", "neutral": .neutral
        default: nil
        }
    }

    private static let dateFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/M/d H:mm:ss", "yyyy/M/d H:mm", "yyyy/M/d",
    ].map {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = $0
        formatter.isLenient = false
        return formatter
    }

    /// A date without a time is taken as noon, so it stays on that day in
    /// any nearby time zone.
    static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        for formatter in dateFormatters {
            guard let date = formatter.date(from: trimmed) else { continue }
            return formatter.dateFormat.contains("H") ? date : date.addingTimeInterval(12 * 3600)
        }
        return nil
    }

    private static func isSkippable(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    /// The first line that is not a comment must be the header.
    private static func headerLineIndex(in lines: [String]) -> Int? {
        guard let index = lines.firstIndex(where: { !isSkippable($0) }) else { return nil }
        let fields = CSVLine.split(lines[index]).map { $0.lowercased() }
        return requiredColumns.allSatisfy({ column in column.names.contains(where: fields.contains) }) ? index : nil
    }
}
