import Foundation

/// Parses the WeChat Pay transaction certificate (微信支付交易明细证明) PDF,
/// the statement WeChat issues on request (钱包 → 账单 → 常见问题 → 下载账单 →
/// 用于证明材料).
///
/// The PDF is a ruled table, eight columns per row: 交易单号, 交易时间, 交易类型,
/// 收/支/其他, 交易方式, 金额(元), 交易对方, 商户单号. Long values wrap inside
/// their cell, and the header repeats on every page. Compared with the CSV
/// export it has no 商品, 备注 or 当前状态 column: the certificate lists only
/// completed transactions, so every row counts as settled. Rows share the
/// CSV's 交易单号, so the two formats dedupe against each other.
enum WeChatPDFStatementParser: PDFStatementParser {
    static let sourceID = WeChatStatementParser.sourceID
    static let displayName = "微信支付交易明细证明"

    private enum Column: CaseIterable {
        case orderID, time, type, direction, method, amount, counterparty, merchantOrderID

        var names: [String] {
            switch self {
            case .orderID: ["交易单号"]
            case .time: ["交易时间"]
            case .type: ["交易类型"]
            case .direction: ["收/支/其他", "收/支"]
            case .method: ["交易方式", "支付方式"]
            case .amount: ["金额(元)", "金额（元）", "金额"]
            case .counterparty: ["交易对方"]
            case .merchantOrderID: ["商户单号"]
            }
        }

        /// How wrapped lines inside the cell are put back together. The PDF
        /// wraps by character, so most values join with nothing in between.
        var lineJoiner: String { self == .time ? " " : "" }
    }

    static func parse(pages: [PDFTableExtractor.Page]) throws -> ParsedStatement? {
        let table = PDFTableExtractor.table(from: pages).rows
        guard let headerIndex = table.firstIndex(where: { header(in: $0) != nil }),
              let firstHeader = header(in: table[headerIndex]) else { return nil }
        let headerXs = table[headerIndex].map(\.x)

        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        var ordinal = 0
        for cells in table[(headerIndex + 1)...] {
            if header(in: cells) != nil { continue } // repeated on every page
            let aligned = cells.count == headerXs.count && zip(cells, headerXs).allSatisfy { abs($0.x - $1) < 1.5 }
            let text = cells.map(\.text).joined()
            guard aligned else {
                // Anything else after the table that carries a date is a row we
                // could not lay out confidently; report it instead of guessing.
                if text.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
                    ordinal += 1
                    errors.append(StatementRowError(line: ordinal, message: "第 \(ordinal) 条记录的表格结构无法识别，已跳过"))
                }
                continue
            }
            ordinal += 1
            func value(_ column: Column) -> String {
                guard let index = firstHeader[column] else { return "" }
                let joined = cells[index].text.split(separator: "\n").joined(separator: column.lineJoiner)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return joined == "/" ? "" : joined
            }
            switch makeRow(ordinal: ordinal, value: value) {
            case .row(let row): rows.append(row)
            case .error(let error): errors.append(error)
            }
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: displayName,
                               rows: StatementFingerprint.disambiguate(rows), errors: errors)
    }

    private enum Outcome { case row(StatementRow), error(StatementRowError) }

    private static func makeRow(ordinal: Int, value: (Column) -> String) -> Outcome {
        func failure(_ message: String) -> Outcome {
            .error(StatementRowError(line: ordinal, message: "第 \(ordinal) 条：\(message)"))
        }
        let orderID = value(.orderID)
        guard !orderID.isEmpty, orderID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return failure("无法识别交易单号")
        }
        guard let occurredAt = WeChatStatementParser.parseDate(value(.time)) else {
            return failure("无法识别交易时间“\(value(.time))”")
        }
        guard let amountMinor = WeChatStatementParser.parseAmountMinor(value(.amount)) else {
            return failure("无法识别金额“\(value(.amount))”")
        }
        let direction: StatementDirection
        switch value(.direction) {
        case "支出": direction = .outflow
        case "收入": direction = .inflow
        case "其他", "": direction = .neutral
        default: return failure("无法识别收/支类型“\(value(.direction))”")
        }
        let counterparty = value(.counterparty)
        let method = value(.method)
        var row = StatementRow(
            line: ordinal, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "CNY",
            direction: direction, counterparty: counterparty, note: "", sourceCategory: value(.type),
            paymentMethod: method, status: "已完成", sourceTransactionID: orderID,
            fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: orderID,
                                                   occurredAt: occurredAt, amountMinor: amountMinor,
                                                   direction: direction, counterparty: counterparty))
        // The certificate only lists completed transactions.
        row.settlement = .settled
        row.itemDescription = ""
        row.reviewReason = WeChatStatementParser.combinedFundingReason(method)
        return .row(row)
    }

    /// Column index by kind if `cells` is the table header.
    private static func header(in cells: [PDFTableExtractor.Cell]) -> [Column: Int]? {
        let texts = cells.map { $0.text.replacingOccurrences(of: "\n", with: "") }
        var map: [Column: Int] = [:]
        for column in Column.allCases {
            guard let index = texts.firstIndex(where: { column.names.contains($0) }) else { return nil }
            map[column] = index
        }
        return map
    }
}
