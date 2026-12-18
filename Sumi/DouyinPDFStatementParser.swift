import Foundation

/// Parses Douyin Pay's transaction certificate (抖音支付「支付交易流水」PDF),
/// requested in Douyin under 我 → 钱包 → 账单 → 开具交易流水证明.
///
/// Every transaction is one ruled row rectangle spanning the whole table;
/// cell text is centred in its column and may wrap onto a second line. The
/// header row (交易时间, 收/支/其他, 金额（元）, 收/付款方式, 交易单号, 交易对方,
/// 商家单号) is repeated on every page; each piece of text belongs to the
/// column whose header centre is nearest to its own centre.
enum DouyinPDFStatementParser: PDFStatementParser {
    static let sourceID = "douyin"
    static let displayName = "抖音支付"

    enum Column: String, CaseIterable {
        case time = "交易时间"
        case direction = "收/支/其他"
        case amount = "金额（元）"
        case method = "收/付款方式"
        case orderID = "交易单号"
        case counterparty = "交易对方"
        case merchantOrderID = "商家单号"
    }

    /// Refunds name no payment method ("退款"): they go back the way the
    /// purchase was paid, which the certificate does not say.
    static let refundMethod = "退款"

    static func parse(pages: [PDFTableExtractor.Page]) throws -> ParsedStatement? {
        let texts = pages.flatMap(\.pieces).map(\.text)
        guard texts.contains("支付交易流水"), texts.contains(where: { $0.hasPrefix("抖音支付") }) else { return nil }

        var centres: [Column: Double]?
        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        var ordinal = 0
        for page in pages {
            let rects = page.rects.filter { $0.width > 100 && $0.height > 4 }.sorted { $0.y > $1.y }
            for rect in rects {
                let pieces = page.pieces.filter { rect.contains($0) }
                if pieces.isEmpty { continue }
                if let header = header(in: pieces) { centres = header; continue }
                guard let centres else { continue }
                ordinal += 1
                var cells: [Column: [PDFTableExtractor.TextPiece]] = [:]
                for piece in pieces {
                    let centre = piece.x + piece.width / 2
                    let column = centres.min { abs($0.value - centre) < abs($1.value - centre) }!.key
                    cells[column, default: []].append(piece)
                }
                func value(_ column: Column) -> String {
                    (cells[column] ?? []).sorted { $0.y > $1.y + 1 || (abs($0.y - $1.y) <= 1 && $0.x < $1.x) }
                        .map(\.text).joined(separator: column == .time ? " " : "")
                }
                switch row(ordinal: ordinal, value: value) {
                case .row(let row): rows.append(row)
                case .error(let error): errors.append(error)
                }
            }
        }
        guard centres != nil else { return nil }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)交易流水",
                               rows: StatementFingerprint.disambiguate(rows), errors: errors)
    }

    private enum Outcome {
        case row(StatementRow)
        case error(StatementRowError)
    }

    private static func row(ordinal: Int, value: (Column) -> String) -> Outcome {
        let orderID = value(.orderID)
        guard let occurredAt = AlipayStatementParser.parseDate(value(.time)) else {
            return .error(StatementRowError(line: ordinal, message: "无法识别交易时间“\(value(.time))”"))
        }
        guard !orderID.isEmpty, orderID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return .error(StatementRowError(line: ordinal, message: "无法识别交易单号“\(orderID)”"))
        }
        guard let amountMinor = AlipayStatementParser.parseAmountMinor(value(.amount)) else {
            return .error(StatementRowError(line: ordinal, message: "无法识别金额“\(value(.amount))”"))
        }
        let direction: StatementDirection
        switch value(.direction) {
        case "支出": direction = .outflow
        case "收入": direction = .inflow
        case "其他": direction = .neutral
        default: return .error(StatementRowError(line: ordinal, message: "无法识别收/支类型“\(value(.direction))”"))
        }
        let method = value(.method)
        let counterparty = value(.counterparty)
        let isRefund = direction == .inflow && method == refundMethod
        var row = StatementRow(
            line: ordinal, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "CNY",
            direction: direction, counterparty: counterparty, note: "",
            sourceCategory: isRefund ? "退款" : "", paymentMethod: method, status: "已完成", sourceTransactionID: orderID,
            fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: orderID, occurredAt: occurredAt,
                                                   amountMinor: amountMinor, direction: direction,
                                                   counterparty: counterparty))
        // The certificate only lists completed transactions.
        row.settlement = .settled
        // 其他 rows (card repayments, transfers …) are told apart by whom
        // they went to.
        row.itemDescription = direction == .neutral ? counterparty : ""
        if isRefund {
            row.reviewReason = "退款原路退回，流水没有写退到哪个账户，请人工确认"
        }
        return .row(row)
    }

    private static func header(in pieces: [PDFTableExtractor.TextPiece]) -> [Column: Double]? {
        var centres: [Column: Double] = [:]
        for piece in pieces {
            if let column = Column(rawValue: piece.text) { centres[column] = piece.x + piece.width / 2 }
        }
        return centres.count == Column.allCases.count ? centres : nil
    }
}
