import Foundation

/// Reads screenshots of the Octopus app's transaction list (八達通 App →
/// 交易紀錄). Each entry shows the merchant on the left, the signed HKD amount
/// on the right ("-12.3", "+200.0") and the time ("2030-01-31 18:30") under
/// the merchant.
///
/// Entries cut off at the top or bottom edge of a screenshot are reported
/// and left out; overlapping screenshots usually show them whole. An entry
/// with a weakly recognised amount, time or merchant goes to review.
enum OctopusScreenshotParser: ScreenshotStatementParser {
    static let sourceID = "octopus"
    static let displayName = "八达通"
    static let paymentMethod = "八达通"
    /// Inflows from the card issuer are top-ups (增值), money moved onto
    /// the card from the user's own bank or wallet.
    static let topUpCounterparties = ["八達通卡有限公司", "八达通卡有限公司", "Octopus Cards Limited"]

    private static let leftEdge = 0.14
    private static let rightColumn = 0.6
    /// The status bar and the app's title area.
    private static let topMargin = 0.04

    static func parse(screens: [[OCRLine]]) -> ParsedStatement? {
        let isOctopus = screens.contains { lines in
            lines.contains { $0.y < 0.15 && ($0.text.hasPrefix("Octopus") || $0.text.contains("八達通") || $0.text.contains("八达通")) }
        }
        guard isOctopus else { return nil }

        var perScreen: [[StatementRow]] = []
        var errors: [StatementRowError] = []
        for (screenIndex, lines) in screens.enumerated() {
            let content = lines.filter { $0.y > topMargin && $0.x >= leftEdge }
            let left = content.filter { $0.x < rightColumn }
            let right = content.filter { $0.x >= rightColumn }
            let dates = left.filter { parseDate($0.text) != nil || looksLikeDate($0.text) }
            var rows: [StatementRow] = []
            var usedAmounts = Set<Int>()
            for (entryIndex, dateLine) in dates.enumerated() {
                let line = (screenIndex + 1) * 1000 + entryIndex + 1
                let place = "第 \(screenIndex + 1) 张截图第 \(entryIndex + 1) 笔"
                // The merchant is the left line right above the time.
                let merchant = left.last { $0.maxY <= dateLine.y + 0.005 && dateLine.y - $0.maxY < 0.03 && !dates.contains($0) }
                let amountIndex = right.indices.first { index in
                    !usedAmounts.contains(index) && right[index].midY > (merchant?.y ?? dateLine.y - 0.04) - 0.01
                        && right[index].midY < dateLine.maxY
                }
                guard let merchant, let amountIndex else {
                    errors.append(StatementRowError(line: line, message: "\(place)在截图边缘不完整，已忽略"))
                    continue
                }
                usedAmounts.insert(amountIndex)
                let amountLine = right[amountIndex]
                guard let occurredAt = parseDate(dateLine.text) else {
                    errors.append(StatementRowError(line: line, message: "\(place)的时间“\(dateLine.text)”无法识别"))
                    continue
                }
                guard let (amountMinor, sign) = parseAmount(amountLine.text) else {
                    errors.append(StatementRowError(line: line, message: "\(place)的金额“\(amountLine.text)”无法识别"))
                    continue
                }
                if amountMinor == 0 {
                    errors.append(StatementRowError(line: line, message: "\(place)金额为 0，未导入"))
                    continue
                }
                let counterparty = merchant.text.trimmingCharacters(in: .whitespaces)
                var direction: StatementDirection = sign == "+" ? .inflow : .outflow
                let signMissing = sign == nil
                let isTopUp = direction == .inflow && topUpCounterparties.contains(counterparty)
                if isTopUp { direction = .neutral }
                var row = StatementRow(
                    line: line, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: "HKD",
                    direction: direction, counterparty: counterparty, note: "",
                    sourceCategory: isTopUp ? "增值" : "", paymentMethod: paymentMethod, status: "已完成",
                    sourceTransactionID: "",
                    fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: "", occurredAt: occurredAt,
                                                           amountMinor: amountMinor, direction: direction,
                                                           counterparty: counterparty))
                row.settlement = .settled
                let weakest = min(merchant.confidence, amountLine.confidence, dateLine.confidence)
                if signMissing {
                    row.reviewReason = "截图里金额没有认出正负号，无法确定是支出还是收入，请核对"
                } else if weakest < ScreenshotImport.minimumConfidence {
                    row.reviewReason = "截图文字识别把握不大（\(Int(weakest * 100))%），请核对商户、金额和时间"
                }
                rows.append(row)
            }
            perScreen.append(rows)
        }
        let merged = ScreenshotImport.mergeOverlaps(perScreen) { $0.fingerprint }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)截图",
                               rows: StatementFingerprint.disambiguate(merged), errors: errors)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        return formatter
    }()

    /// Reads "2030-01-31 18:30" at the start of the line. Text recognition
    /// sometimes drops the space, or appends a floating button drawn over the
    /// list; anything else that does not match is rejected.
    static func parseDate(_ text: String) -> Date? {
        let pattern = #"^\s*(\d{4})-(\d{2})-(\d{2})\s*(\d{2}):(\d{2})(?![0-9])"#
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        let digits = text[match].filter(\.isNumber)
        let normalized = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.dropFirst(6).prefix(2)) "
            + "\(digits.dropFirst(8).prefix(2)):\(digits.dropFirst(10).prefix(2))"
        return dateFormatter.date(from: normalized)
    }

    /// A time line misread so badly that it no longer parses still has
    /// its shape: mostly digits with dashes and a colon.
    static func looksLikeDate(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        return digits >= 10 && text.contains("-") && text.contains(":")
    }

    /// "-12.3" / "+200.0" / "−5" → (minor units, sign). A missing sign is
    /// returned as nil: the caller sends such rows to review rather than
    /// guessing the direction.
    static func parseAmount(_ text: String) -> (Int64, Character?)? {
        var cleaned = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "$", with: "")
        var sign: Character?
        if let first = cleaned.first, first == "+" || first == "-" {
            sign = first
            cleaned.removeFirst()
        }
        guard let minor = AlipayStatementParser.parseAmountMinor(cleaned) else { return nil }
        return (minor, sign)
    }
}
