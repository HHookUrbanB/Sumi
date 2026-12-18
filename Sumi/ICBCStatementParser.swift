import Foundation

/// Parses ICBC's 历史明细（电子版）PDFs for debit cards (借记账户历史明细)
/// and credit cards (信用卡历史明细).
///
/// Both are ruled tables with the header repeated on every page, drawn
/// sideways on rotated pages. Columns are matched by header text. A stamp
/// ("中国工商银行 <number> <time> …") is printed across the table and
/// ignored. Each page states how many transactions it holds and their
/// totals, which are checked against what was read.
///
/// There is no transaction number; time, amount and the balance after the
/// transaction identify a row. Movements between the user's own accounts,
/// wallets, funds and loans are neutral, so they can be recorded as
/// transfers.
enum ICBCStatementParser: PDFStatementParser {
    static let sourceID = "icbc"
    static let displayName = "工商银行"

    static let debitTitle = "中国工商银行借记账户历史明细"
    static let creditTitle = "中国工商银行信用卡历史明细"

    static let currencies = [
        "人民币": "CNY", "美元": "USD", "港币": "HKD", "英镑": "GBP", "欧元": "EUR", "日元": "JPY",
        "新加坡元": "SGD", "澳大利亚元": "AUD", "澳元": "AUD", "加拿大元": "CAD", "加元": "CAD",
        "瑞士法郎": "CHF", "新西兰元": "NZD", "澳门元": "MOP", "泰国铢": "THB", "泰铢": "THB", "韩元": "KRW",
        "瑞典克朗": "SEK", "丹麦克朗": "DKK", "挪威克朗": "NOK",
    ]

    struct Holder {
        var card: String
        var name: String
        var cardTail: String { String(card.suffix(4)) }
    }

    static func parse(pages: [PDFTableExtractor.Page]) throws -> ParsedStatement? {
        let texts = pages.first?.pieces.map(\.text) ?? []
        let isCredit = texts.contains { $0.hasPrefix(creditTitle) }
        guard isCredit || texts.contains(where: { $0.hasPrefix(debitTitle) }) else { return nil }

        var holder: Holder?
        var rows: [StatementRow] = []
        var errors: [StatementRowError] = []
        var ordinal = 0
        for (index, page) in pages.enumerated() {
            var page = page
            page.pieces.removeAll { isStamp($0.text) }
            let table = PDFTableExtractor.table(from: [page])
            if let found = table.looseLines.lazy.compactMap(Self.holder(in:)).first { holder = found }
            guard let holder else { throw StatementImportError.missingHeader("卡号 / 户名") }
            var columns: [String: Int]?
            var isHeaderDamaged = false
            var totals = PageTotals()
            for cells in table.rows {
                let values = cells.map { $0.text.replacingOccurrences(of: "\n", with: "") }
                if values.contains("摘要"), values.contains("对方户名") {
                    isHeaderDamaged = values.contains { $0.contains("\u{FFFD}") }
                    columns = Dictionary(values.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                    continue
                }
                guard let columns, values.contains(where: { !$0.isEmpty }) else { continue }
                ordinal += 1
                func value(_ column: String) -> String {
                    guard let position = columns[column], position < cells.count else { return "" }
                    // The time is printed under the date; other cells only wrap.
                    let separator = column.hasSuffix("日期") ? " " : ""
                    let text = cells[position].text.replacingOccurrences(of: "\n", with: separator)
                    return text == "（空）" || text == "(空)" ? "" : text
                }
                switch isCredit ? creditRow(ordinal, holder, value) : debitRow(ordinal, holder, value) {
                case .success(var parsed):
                    // Any cell can decide the classification, account or
                    // fingerprint, and not all of them are kept in the row.
                    if isHeaderDamaged || (values + [holder.name, holder.card]).contains(where: { $0.contains("\u{FFFD}") }) {
                        parsed.row.reviewReason = StatementRow.unreadableTextReason
                    }
                    totals.add(parsed)
                    rows.append(parsed.row)
                case .failure(let error):
                    totals.count += 1
                    totals.hasErrors = true
                    errors.append(error.error)
                }
            }
            if let problem = totals.mismatch(with: table.looseLines) {
                errors.append(StatementRowError(line: ordinal, message: "第 \(index + 1) 页\(problem)，请核对这一页"))
            }
        }
        guard !rows.isEmpty || !errors.isEmpty else { throw StatementImportError.emptyFile }
        var statement = ParsedStatement(sourceID: sourceID, sourceName: "\(displayName)\(isCredit ? "信用卡" : "借记卡")历史明细",
                                        rows: HSBCStatementParser.numberRepeats(rows), errors: errors)
        statement.notice = notice(for: rows)
        return statement
    }

    // MARK: - Rows

    private struct Parsed {
        var row: StatementRow
        var isInflow: Bool
        /// The amount the page totals are built from.
        var totalMinor: Int64
    }

    private struct RowFailure: Error { let error: StatementRowError }

    private static func debitRow(_ ordinal: Int, _ holder: Holder, _ value: (String) -> String) -> Result<Parsed, RowFailure> {
        let amountText = value("收入/支出金额")
        guard let sign = amountText.first, sign == "+" || sign == "-" else {
            return failure(ordinal, "无法识别收入/支出金额“\(amountText)”")
        }
        let isTimeDeposit = value("储种") == "定期"
        return makeRow(ordinal, holder, date: value("交易日期"), amount: String(amountText.dropFirst()), currency: value("币种"),
                       balance: value("余额"), isInflow: sign == "+", summary: value("摘要"),
                       counterparty: value("对方户名"), otherAccount: value("对方账号"), place: "", account: value("账号"),
                       method: "工商银行\(isTimeDeposit ? "定期存款" : "储蓄卡")(\(holder.cardTail))",
                       isTimeDeposit: isTimeDeposit, isCredit: false, original: nil)
    }

    private static func creditRow(_ ordinal: Int, _ holder: Holder, _ value: (String) -> String) -> Result<Parsed, RowFailure> {
        let isInflow: Bool
        switch value("收支") {
        case "借": isInflow = false
        case "贷": isInflow = true
        default: return failure(ordinal, "无法识别收支“\(value("收支"))”")
        }
        // The posted amount is what the account owes; a purchase in another
        // currency keeps its original amount in the note.
        let original = value("交易币种") == value("入账币种") ? nil : "\(value("交易币种")) \(value("交易金额"))"
        return makeRow(ordinal, holder, date: value("入账日期"), amount: value("入账金额"), currency: value("入账币种"),
                       balance: value("账户余额"), isInflow: isInflow, summary: value("摘要"),
                       counterparty: value("对方户名"), otherAccount: value("对方账号"), place: value("交易场所"),
                       account: value("交易卡号"),
                       method: "工商银行信用卡(\(holder.cardTail))", isTimeDeposit: false, isCredit: true, original: original,
                       totalAmount: value("交易金额"))
    }

    private static func failure(_ ordinal: Int, _ message: String) -> Result<Parsed, RowFailure> {
        .failure(RowFailure(error: StatementRowError(line: ordinal, message: message)))
    }

    private static func makeRow(_ ordinal: Int, _ holder: Holder, date: String, amount: String, currency: String,
                                balance: String, isInflow: Bool, summary rawSummary: String, counterparty rawCounterparty: String,
                                otherAccount: String, place: String, account: String, method: String, isTimeDeposit: Bool, isCredit: Bool,
                                original: String?, totalAmount: String? = nil) -> Result<Parsed, RowFailure> {
        guard let occurredAt = AlipayStatementParser.parseDate(date) else { return failure(ordinal, "无法识别日期“\(date)”") }
        guard let amountMinor = AlipayStatementParser.parseAmountMinor(amount) else {
            return failure(ordinal, "无法识别金额“\(amount)”")
        }
        guard let code = currencies[currency] else { return failure(ordinal, "不支持的币种“\(currency)”") }
        // "张三支付宝转账": the holder's own name adds nothing and must not
        // end up in a remembered type.
        let summary = rawSummary.hasPrefix(holder.name) && rawSummary != holder.name
            ? String(rawSummary.dropFirst(holder.name.count)) : rawSummary
        let isOwn = isHolder(rawCounterparty, name: holder.name)
        let kind = classify(summary: summary, counterparty: rawCounterparty, place: place, isOwn: isOwn,
                            isInflow: isInflow, isTimeDeposit: isTimeDeposit, isCredit: isCredit)
        var counterparty = rawCounterparty.isEmpty ? place : rawCounterparty
        // 数字人民币消费(商户: the payee column only repeats the holder.
        if summary.hasPrefix("数字人民币消费"), let bracket = summary.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            counterparty = summary[summary.index(after: bracket)...].trimmingCharacters(in: CharacterSet(charactersIn: ")）"))
        }
        let direction: StatementDirection
        let category: String
        var review: String?
        switch kind {
        case .spending: direction = .outflow; category = ""
        case .income(let name): direction = .inflow; category = name
        case .refund: direction = .inflow; category = "退款"
        case .movement(let name): direction = .neutral; category = name
        case .reversal:
            direction = isInflow ? .inflow : .outflow
            category = ""
            review = "这是一笔冲正（撤销之前的交易），请和原交易一起核对"
        }
        let movementMethod = code == "CNY" ? method : "\(method) \(code)"
        let material = "\(account)|\(code)|\(balance)|\(isInflow ? "+" : "-")"
        var row = StatementRow(
            line: ordinal, occurredAt: occurredAt, amountMinor: amountMinor, currencyCode: code, direction: direction,
            counterparty: counterparty, note: [summary, original].compactMap { $0 }.joined(separator: " · "),
            sourceCategory: category, paymentMethod: movementMethod, status: amountMinor == 0 ? "金额为 0" : "已入账",
            sourceTransactionID: "",
            fingerprint: StatementFingerprint.make(sourceID: sourceID, transactionID: "", occurredAt: occurredAt,
                                                   amountMinor: amountMinor, direction: isInflow ? .inflow : .outflow,
                                                   counterparty: material))
        row.settlement = amountMinor == 0 ? .failed : .settled
        row.reviewReason = review
        if direction == .neutral {
            // Which way the money went and who holds the other side decide
            // the route.
            let side = otherSide(of: category, summary: summary, counterparty: rawCounterparty, place: place)
            row.itemDescription = [isInflow ? "转入" : "转出", side].filter { !$0.isEmpty }.joined(separator: " ")
            if needsOtherAccount(category: category, summary: summary, side: side), let tail = accountTail(otherAccount) {
                // Not in the description: types drop its digits.
                row.groupingCategory = "\(category)（对方尾号 \(tail)）"
            }
        }
        // Credit card pages add up the amounts as charged, not as posted.
        let totalMinor = totalAmount.flatMap(AlipayStatementParser.parseAmountMinor) ?? amountMinor
        return .success(Parsed(row: row, isInflow: isInflow, totalMinor: totalMinor))
    }

    // MARK: - Classification

    enum Kind: Equatable {
        case spending
        case income(String)
        case refund
        /// Between the user's own accounts, wallets, funds or loans.
        case movement(String)
        case reversal
    }

    static func classify(summary: String, counterparty: String, place: String, isOwn: Bool, isInflow: Bool,
                         isTimeDeposit: Bool, isCredit: Bool) -> Kind {
        func has(_ words: String...) -> Bool { words.contains { summary.contains($0) } }
        let plain: Kind = isInflow ? .income("") : .spending
        if has("冲正") { return .reversal }
        if has("手续费", "年费", "工本费", "换卡费") { return isInflow ? .refund : .spending }
        if isInflow, has("退款", "退货") { return .refund }
        if has("利息", "结息") { return isInflow ? .income("利息") : .spending }
        if isTimeDeposit || has("定期存入", "定期支取") { return .movement("定期存取") }
        if has("购汇", "结汇") { return .movement("外汇买卖") }
        if has("取现", "取款", "存款", "卡存", "卡取", "开户", "销户") { return .movement("账户存取") }
        if has("数字人民币兑") { return .movement("数字人民币") }
        // Purchases come first: their payee can be a wallet or the holder.
        if !isInflow, has("消费", "无卡支付", "缴费", "电子支付") { return .spending }
        if has("银证") { return .movement("证券转账") }
        if has("还款") { return .movement("信用借还") }
        if has("提现") { return .movement("钱包提现") }
        if has("理财", "基金", "金融付款", "赎回", "肯特瑞", "京东金融") || summary.hasPrefix("蚂蚁") { return .movement("投资理财") }
        if isOwn { return .movement("本人转账") }
        if has("充值"), isPaymentCompany(counterparty) { return .movement("钱包充值") }
        // A payment company or fund paying into the card under a bare
        // "银联入账" is usually the user's own money coming back.
        if isInflow, has("银联入账") || summary == "支付宝" {
            if counterparty.contains("基金") || counterparty.contains("快赎") { return .movement("投资理财") }
            if counterparty.contains("信托") || counterparty.contains("消费金融") { return .movement("信用借还") }
            if isPaymentCompany(counterparty) { return .movement("钱包提现") }
        }
        // Paid into the credit card from a wallet: a repayment made there.
        if isCredit, isInflow, summary.hasPrefix("转帐收入") || summary.hasPrefix("转账收入"), platform(of: place) != nil {
            return .movement("信用借还")
        }
        return plain
    }

    /// Names the other side of a movement as far as the choice of account
    /// depends on it, so wording variants ("提现", "余额提现") share one type.
    static func otherSide(of category: String, summary: String, counterparty: String, place: String) -> String {
        switch category {
        case "定期存取", "账户存取", "外汇买卖", "证券转账", "数字人民币": return ""
        case "本人转账": return StatementTransferTypeKey.descriptionHead(summary)
        default:
            if let product = ["余额宝", "零钱通", "QQ钱包"].first(where: { summary.contains($0) }) { return product }
            // The summary comes last: "银联入账" names the channel, not the payer.
            if let name = platform(of: counterparty) ?? platform(of: place) ?? platform(of: summary) { return name }
            return summary.contains("提现") ? "提现" : StatementTransferTypeKey.descriptionHead(summary)
        }
    }

    /// Wallets and other banks pay out under the holder's own name, so a
    /// "银联入账" from one looks like any other. Only the account number on the
    /// other side tells them apart, unless the text already names a platform.
    static func needsOtherAccount(category: String, summary: String, side: String) -> Bool {
        switch category {
        case "本人转账": return platform(of: summary) == nil || side.contains("银联")
        case "钱包提现": return side == "提现"
        default: return false
        }
    }

    /// The last four digits of an account number, which may be masked
    /// ("1000****0001").
    static func accountTail(_ account: String) -> String? {
        let digits = account.filter { !$0.isWhitespace }.suffix(4)
        return digits.count == 4 && digits.allSatisfy { ("0"..."9").contains($0) } ? String(digits) : nil
    }

    static let platforms: [(name: String, words: [String])] = [
        ("支付宝", ["支付宝", "蚂蚁", "天弘基金", "花呗", "借呗"]),
        ("微信", ["财付通", "微信"]),
        ("京东", ["京东", "网银在线", "肯特瑞"]),
        ("抖音", ["抖音", "字跳", "合众易宝"]),
        ("美团", ["美团", "钱袋宝", "大众点评"]),
        ("拼多多", ["拼多多"]),
        ("携程", ["携程", "程付通"]),
        ("银联", ["银联"]),
    ]

    /// The payment platform behind a counterparty name, if it is one.
    static func platform(of name: String) -> String? {
        platforms.first { entry in entry.words.contains { name.contains($0) } }?.name
    }

    static func isPaymentCompany(_ name: String) -> Bool {
        (name.contains("支付") || name.contains("财付通")) && platform(of: name) != nil
    }

    /// The holder's name as printed, or its pinyin as used abroad ("ZHANG SAN").
    static func isHolder(_ counterparty: String, name: String) -> Bool {
        guard !name.isEmpty, !counterparty.isEmpty else { return false }
        if counterparty == name { return true }
        guard counterparty.allSatisfy({ $0.isASCII }) else { return false }
        func latin(_ text: String) -> [String] {
            (text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? "")
                .lowercased().split { !$0.isLetter }.map(String.init)
        }
        let own = latin(name), other = latin(counterparty)
        guard own.count > 1, let family = own.first else { return false }
        let given = own.dropFirst().joined()
        return other.joined() == family + given || other.joined() == given + family
    }

    /// Bank rows paid through a platform also appear in that platform's own
    /// bill. `StatementDuplicateMatcher` finds them only when both statements
    /// map the card to the same account, so the preview says so.
    static func notice(for rows: [StatementRow]) -> String? {
        let count = rows.filter { $0.direction != .neutral && platform(of: $0.counterparty) != nil }.count
        guard count > 0 else { return nil }
        return "其中 \(count) 笔收支是通过支付宝、微信、京东等平台付的。如果也导入这些平台的账单，请把平台里的这张卡和这里选成同一个账户，后导入的那一份会把同一笔列为“可能重复”。"
    }

    // MARK: - Page furniture

    static func isStamp(_ text: String) -> Bool {
        text.range(of: #"^中国工商银行\s+\d+\s+\d{4}-\d{2}-\d{2}\s"#, options: .regularExpression) != nil
    }

    static func holder(in line: String) -> Holder? {
        guard let regex = try? NSRegularExpression(pattern: #"卡号[:：]?\s*(\d{12,19})\s*户名[:：]\s*(.+?)\s*起止日期"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let card = Range(match.range(at: 1), in: line), let name = Range(match.range(at: 2), in: line) else { return nil }
        return Holder(card: String(line[card]), name: String(line[name]))
    }

    /// What was read on a page, against "本页交易笔数：25" and
    /// "本页支出算术合计：… 本页收入算术合计：…".
    private struct PageTotals {
        var count = 0
        var inflow: Int64 = 0
        var outflow: Int64 = 0
        var hasErrors = false

        mutating func add(_ parsed: Parsed) {
            count += 1
            if parsed.isInflow { inflow += parsed.totalMinor } else { outflow += parsed.totalMinor }
        }

        func mismatch(with lines: [String]) -> String? {
            func printed(_ label: String) -> String? {
                for line in lines {
                    if let range = line.range(of: label + #"[:：]\s*[0-9,.]+"#, options: .regularExpression) {
                        return String(line[range].drop { $0 != ":" && $0 != "：" }.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                }
                return nil
            }
            if let text = printed("本页交易笔数"), let expected = Int(text), expected != count {
                return "写明有 \(expected) 笔交易，实际读到 \(count) 笔"
            }
            guard !hasErrors else { return nil }
            for (label, sum) in [("本页支出算术合计", outflow), ("本页收入算术合计", inflow)] {
                if let text = printed(label), let expected = AlipayStatementParser.parseAmountMinor(text), expected != sum {
                    return "的\(label.dropFirst(2).prefix(2))合计和读到的交易对不上"
                }
            }
            return nil
        }
    }
}
