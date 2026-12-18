import Foundation

/// Parses HSBC Hong Kong's monthly bank statement PDF (HSBC One and other
/// integrated accounts), downloaded from HSBC HK App → eStatements.
///
/// The statement has no ruled table: each "Account Transaction History"
/// section prints a header row (Date, Transaction Details, Deposit,
/// Withdrawal, Balance; foreign-currency savings add a CCY column) and then
/// text lines. A transaction is one or more detail lines, the last of which
/// carries its deposit or withdrawal amount; the date is printed only on the
/// first transaction of each day and the balance only at the end of a day.
/// Columns are recognised by the x position of the header words. Investment
/// statements and fund-transfer advices hold no account transactions and are
/// not recognised.
enum HSBCStatementParser: PDFStatementParser {
    static let sourceID = "hsbc"
    static let displayName = "汇丰银行（香港）"
    static let bankName = "The Hongkong and Shanghai Banking Corporation Limited"

    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let fullMonths = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]
    private static let timeZone = TimeZone(identifier: "Asia/Hong_Kong")!

    /// A word: pieces on one line with no space-sized gap between them.
    struct Run {
        var x: Double
        var end: Double
        var text: String
    }

    struct Columns {
        var currency: Double?
        var date: Double
        var details: Double
        var deposit: Double
        var withdrawal: Double
        var balance: Double

        enum Kind { case currency, date, details, deposit, withdrawal, balance }

        func kind(of run: Run) -> Kind {
            if let currency, run.x < date - 3, run.x >= currency - 3 { return .currency }
            if run.x < details - 3 { return .date }
            if run.end < deposit - 8 { return .details }
            // Amounts are right-aligned under their header word.
            if run.x < withdrawal - 3 { return .deposit }
            if run.x < balance - 15 { return .withdrawal }
            return .balance
        }
    }

    static func parse(pages: [PDFTableExtractor.Page]) throws -> ParsedStatement? {
        let pageLines = pages.map(lines(of:))
        let allText = pageLines.flatMap { $0 }.map { $0.map(\.text).joined(separator: " ") }
        guard allText.contains(where: { $0.contains(bankName) }),
              allText.contains(where: { $0.contains("Transaction History") }),
              pageLines.flatMap({ $0 }).contains(where: { columns(in: $0) != nil }) else { return nil }
        guard let statementDate = allText.lazy.compactMap(statementDate(in:)).first else {
            return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)月结单", rows: [],
                                   errors: [StatementRowError(line: 1, message: "找不到月结单日期，无法确定交易年份")])
        }

        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        var columns: Columns?
        var section = ""
        var previousLine = ""
        var currency = ""
        var day: (day: Int, month: Int)?
        var pending: [String] = []
        var ordinal = 0

        for page in pageLines {
            for line in page {
                let lineText = line.map(\.text).joined(separator: " ")
                defer { previousLine = lineText }
                if let found = Self.columns(in: line) {
                    // The heading above the first header names the account
                    // ("HKD Savings", "Foreign Currency Savings"); later pages
                    // repeat the header only.
                    if !previousLine.isEmpty, previousLine != "Date Transaction Details Deposit Withdrawal Balance", !previousLine.contains("Page"), previousLine.rangeOfCharacter(from: .decimalDigits) == nil,
                       previousLine.count < 40 { section = previousLine }
                    columns = found
                    pending = []
                    continue
                }
                guard let table = columns else { continue }
                if lineText.hasPrefix(bankName) || lineText.hasPrefix("Total Relationship Balance") {
                    columns = nil
                    continue
                }
                var dateWords: [String] = [], currencyText = "", details: [String] = []
                var deposit: String?, withdrawal: String?
                for run in line {
                    switch table.kind(of: run) {
                    case .currency: currencyText = run.text
                    case .date: dateWords.append(run.text)
                    case .details: details.append(run.text)
                    case .deposit: deposit = run.text
                    case .withdrawal: withdrawal = run.text
                    case .balance: break
                    }
                }
                let dateText = dateWords.joined(separator: " ")
                if !currencyText.isEmpty { currency = currencyText }
                if table.currency == nil { currency = sectionCurrency(section) }
                if dateText.contains("\u{FFFD}") {
                    // Not a heading: report the rows instead of dropping them.
                    day = nil
                } else if !dateText.isEmpty {
                    guard let parsed = dayMonth(dateText) else {
                        // A new heading in the date column ends the section.
                        columns = nil
                        continue
                    }
                    day = parsed
                }
                let detailText = details.joined(separator: " ")
                if detailText.hasPrefix("B/F BALANCE") || detailText.hasPrefix("C/F BALANCE") {
                    pending = []
                    continue
                }
                if !detailText.isEmpty { pending.append(detailText) }
                guard deposit != nil || withdrawal != nil else { continue }
                ordinal += 1
                let description = pending
                pending = []
                let amountText = deposit ?? withdrawal ?? ""
                guard let amountMinor = AlipayStatementParser.parseAmountMinor(amountText), amountMinor > 0 else {
                    errors.append(StatementRowError(line: ordinal, message: "无法识别金额“\(amountText)”"))
                    continue
                }
                guard let day, let occurredAt = date(day: day, statement: statementDate) else {
                    errors.append(StatementRowError(line: ordinal, message: "交易缺少日期"))
                    continue
                }
                guard currency.count == 3 else {
                    errors.append(StatementRowError(line: ordinal, message: "无法确定币种"))
                    continue
                }
                var direction: StatementDirection = deposit != nil ? .inflow : .outflow
                if isMovement(description, foreignCurrencySection: table.currency != nil) { direction = .neutral }
                let parts = describe(description)
                let method = table.currency == nil ? section : "\(section) \(currency)"
                var row = StatementRow(
                    line: ordinal, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: currency,
                    direction: direction, counterparty: parts.counterparty, note: description.joined(separator: " · "),
                    sourceCategory: parts.category, paymentMethod: "汇丰 \(method)", status: "已入账",
                    sourceTransactionID: "",
                    fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: "", occurredAt: occurredAt,
                                                           amountMinor: amountMinor, direction: direction,
                                                           counterparty: "\(method)|\(description.joined(separator: "|"))"))
                row.settlement = .settled
                rows.append(row)
            }
        }
        guard !rows.isEmpty || !errors.isEmpty else { return nil }
        return ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)月结单",
                               rows: numberRepeats(rows), errors: errors)
    }

    /// A statement lists every transaction once, in a fixed order, so equal
    /// rows (two identical purchases on one day) are real and are numbered
    /// "#2", "#3"… instead of being sent to review; re-importing the same
    /// statement yields the same numbers.
    static func numberRepeats(_ rows: [StatementRow]) -> [StatementRow] {
        var seen: [String: Int] = [:]
        return rows.map { row in
            var row = row
            let count = seen[row.fingerprint, default: 0] + 1
            seen[row.fingerprint] = count
            if count > 1 { row.fingerprint += "#\(count)" }
            return row
        }
    }

    /// Currency exchanges move money between the user's own currency
    /// accounts: the HKD side reads "… EXCHANGE CREDIT/DEBIT", the
    /// foreign-currency side a bare DEPOSIT or WITHDRAWAL line. They become
    /// neutral so they can be routed as transfers.
    static func isMovement(_ lines: [String], foreignCurrencySection: Bool) -> Bool {
        if lines.contains(where: { $0.contains("EXCHANGE") }) { return true }
        return foreignCurrencySection && (lines == ["DEPOSIT"] || lines == ["WITHDRAWAL"])
    }

    /// Lines starting with a channel code ("POS MDC (05SEP25)P", "EPS …")
    /// name the merchant on the next line.
    static let channelPrefixes = ["POS ", "EPS ", "ATM ", "CUP ", "JETCO "]

    static func describe(_ lines: [String]) -> (counterparty: String, category: String) {
        guard let first = lines.first else { return ("", "") }
        let isChannel = channelPrefixes.contains { first.hasPrefix($0) }
        let counterparty = isChannel && lines.count > 1 ? lines[1] : first
        // The category is the first line's words before any digit or bracket.
        let head = first.prefix { !$0.isNumber && $0 != "(" }.trimmingCharacters(in: .whitespaces)
        return (counterparty, head)
    }

    static func sectionCurrency(_ section: String) -> String {
        let code = String(section.prefix(3))
        return code.count == 3 && code.allSatisfy({ $0.isUppercase && $0.isLetter }) ? code : ""
    }

    static func dayMonth(_ text: String) -> (day: Int, month: Int)? {
        let parts = text.split(separator: " ")
        guard parts.count == 2, let day = Int(parts[0]), (1...31).contains(day),
              let month = months.firstIndex(of: String(parts[1])) else { return nil }
        return (day, month + 1)
    }

    /// "5 October 2030" → (10, 2030).
    static func statementDate(in text: String) -> (month: Int, year: Int)? {
        let parts = text.split(separator: " ")
        guard parts.count == 3, let day = Int(parts[0]), (1...31).contains(day),
              let month = fullMonths.firstIndex(of: String(parts[1])), let year = Int(parts[2]),
              (1990...2200).contains(year) else { return nil }
        return (month + 1, year)
    }

    /// Transactions after the statement month belong to the previous year
    /// (a January statement lists December).
    static func date(day: (day: Int, month: Int), statement: (month: Int, year: Int)) -> Date? {
        let year = day.month > statement.month ? statement.year - 1 : statement.year
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: day.month, day: day.day, hour: 12)
        guard let date = calendar.date(from: components), calendar.component(.day, from: date) == day.day else { return nil }
        return date
    }

    /// The header row's column positions, if `line` is one.
    static func columns(in line: [Run]) -> Columns? {
        // A header word may be drawn alone or together with the next one.
        func x(_ word: String) -> Double? { line.first { $0.text == word || $0.text.hasPrefix(word + " ") }?.x }
        guard let details = x("Transaction"), line.contains(where: { $0.text.hasSuffix("Details") }), let deposit = x("Deposit"), let withdrawal = x("Withdrawal"),
              let balance = x("Balance"), let date = x("Date") else { return nil }
        return Columns(currency: x("CCY"), date: date, details: details, deposit: deposit, withdrawal: withdrawal,
                       balance: balance)
    }

    /// The page's text as lines (top to bottom) of runs (left to right).
    static func lines(of page: PDFTableExtractor.Page) -> [[Run]] {
        // Words, not phrases: header words of neighbouring columns can be
        // closer together than words of one description.
        let pieces = page.pieces.sorted { $0.y > $1.y }
        var groups: [[PDFTableExtractor.TextPiece]] = []
        for piece in pieces {
            if let top = groups.last?.first, top.y - piece.y < 2.5 { groups[groups.count - 1].append(piece) } else { groups.append([piece]) }
        }
        return groups.map { group in
            var runs: [Run] = []
            for piece in group.sorted(by: { $0.x < $1.x }) {
                let width = piece.width > 0 ? piece.width : Double(piece.text.count) * 4
                if var last = runs.last, piece.x - last.end < 1 {
                    // About a space's width apart starts a new word.
                    last.text += piece.text
                    last.end = max(last.end, piece.x + width)
                    runs[runs.count - 1] = last
                } else {
                    runs.append(Run(x: piece.x, end: piece.x + width, text: piece.text))
                }
            }
            return runs
        }
    }
}
