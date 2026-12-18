import Foundation

/// Parses the official Alipay transaction-history export (支付宝交易明细 CSV).
///
/// Layout: a preamble of export information and notices, a dashed separator,
/// the header row starting with 交易时间, then one row per transaction. Files
/// are usually GB18030-encoded; `StatementParserRegistry.decode` handles that.
enum AlipayStatementParser: StatementParser {
    static let sourceID = "alipay"
    static let displayName = "支付宝"

    /// Columns located by name, so column order changes do not break parsing.
    private enum Column: String, CaseIterable {
        case time = "交易时间"
        case category = "交易分类"
        case counterparty = "交易对方"
        case item = "商品说明"
        case direction = "收/支"
        case amount = "金额"
        case method = "收/付款方式"
        case status = "交易状态"
        case orderID = "交易订单号"
        case merchantOrderID = "商家订单号"
        case remark = "备注"
    }
    private static let requiredColumns: [Column] = [.time, .direction, .amount, .status]

    static func canParse(_ text: String) -> Bool {
        headerLineIndex(in: lines(of: text)) != nil
    }

    static func parse(_ text: String) throws -> ParsedStatement {
        let lines = lines(of: text)
        guard let headerIndex = headerLineIndex(in: lines) else { throw StatementImportError.missingHeader(displayName) }
        let header = CSVLine.split(lines[headerIndex])
        var columns: [Column: Int] = [:]
        for column in Column.allCases {
            if let index = header.firstIndex(of: column.rawValue) { columns[column] = index }
        }
        guard requiredColumns.allSatisfy({ columns[$0] != nil }) else { throw StatementImportError.missingHeader(displayName) }

        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        for index in (headerIndex + 1)..<lines.count {
            let raw = lines[index]
            let lineNumber = index + 1
            if raw.trimmingCharacters(in: .whitespaces).isEmpty || raw.hasPrefix("---") { continue }
            let fields = CSVLine.split(raw)
            func value(_ column: Column) -> String {
                guard let i = columns[column], i < fields.count else { return "" }
                return fields[i]
            }
            guard let occurredAt = parseDate(value(.time)) else {
                // Older exports append short summary lines after the table;
                // only report lines shaped like a data row.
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
            let counterparty = value(.counterparty)
            let noteParts = [value(.item), value(.remark)].filter { !$0.isEmpty && $0 != "/" }
            let orderID = value(.orderID)
            rows.append(StatementRow(
                line: lineNumber, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "CNY",
                direction: direction, counterparty: counterparty == "/" ? "" : counterparty,
                note: noteParts.joined(separator: " · "), sourceCategory: value(.category),
                paymentMethod: value(.method), status: value(.status), sourceTransactionID: orderID,
                fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: orderID,
                                                       occurredAt: occurredAt, amountMinor: amountMinor,
                                                       direction: direction, counterparty: counterparty)))
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)账单",
                               rows: StatementFingerprint.disambiguate(rows), errors: errors)
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func headerLineIndex(in lines: [String]) -> Int? {
        lines.prefix(80).firstIndex { line in
            let fields = CSVLine.split(line)
            // 交易对方 tells Alipay apart from JD's export, which shares the
            // other column names.
            return fields.first == Column.time.rawValue && fields.contains(Column.direction.rawValue)
                && fields.contains(Column.amount.rawValue) && fields.contains(Column.counterparty.rawValue)
        }
    }

    private static let dateFormatters: [DateFormatter] = ["yyyy-MM-dd HH:mm:ss", "yyyy/M/d H:mm:ss", "yyyy/M/d H:mm", "yyyy-MM-dd HH:mm"].map {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = $0
        return formatter
    }

    static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for formatter in dateFormatters { if let date = formatter.date(from: trimmed) { return date } }
        return nil
    }

    /// "12.30" / "¥1,234.5" → minor units. Rejects negatives and > 2 decimals.
    static func parseAmountMinor(_ text: String) -> Int64? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "¥", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.range(of: #"^\d+(\.\d{1,2})?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return NSDecimalNumber(decimal: value * 100).int64Value
    }
}
