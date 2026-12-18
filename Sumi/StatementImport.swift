import CryptoKit
import Foundation
import SwiftData

// MARK: - Neutral statement rows

/// Money direction as the statement states it. `neutral` covers rows the
/// source itself excludes from income/expense (transfers, repayments, moves
/// between the user's own balances); they need a human decision.
enum StatementDirection: String, Codable, Equatable {
    case outflow, inflow, neutral
}

/// A parser's own reading of the status text, for sources whose wording the
/// shared keyword rules do not cover (e.g. 已存入零钱, 对方已退还).
enum StatementSettlement: Equatable {
    /// Money moved; import normally.
    case settled
    /// Not final yet; goes to review.
    case pending
    /// No money moved (closed, failed, returned); skipped.
    case failed
}

/// One parsed statement line in a source-independent shape.
struct StatementRow: Identifiable, Equatable {
    /// 1-based line number in the original file, for error messages.
    let line: Int
    let occurredAt: Date
    let amountMinor: Int64
    let currencyCode: String
    let direction: StatementDirection
    let counterparty: String
    let note: String
    /// The source's own category label, used only for suggestions.
    let sourceCategory: String
    /// Raw payment method / funding instrument text from the source.
    let paymentMethod: String
    /// Raw status text from the source, e.g. 交易成功 / 交易关闭.
    let status: String
    /// Stable transaction identifier from the source, if any.
    let sourceTransactionID: String
    /// Dedupe key stored in `SumiTransaction.sourceFingerprint`.
    var fingerprint: String
    /// Some text could not be decoded (U+FFFD), so it may be classified or
    /// mapped wrongly.
    var hasUnreadableText: Bool {
        [counterparty, note, sourceCategory, groupingCategory, paymentMethod, status, itemDescription, currencyCode]
            .contains { $0?.contains("\u{FFFD}") == true }
    }
    static let unreadableTextReason = "有些文字无法识别，分类可能不准，请对照原文件确认"
    /// Set when the row has no source ID and an otherwise identical row exists
    /// in the same file; such rows cannot be told apart safely.
    var isAmbiguousTwin = false
    /// Set by parsers that classify their own statuses; nil uses the shared
    /// keyword rules in `StatementPreviewBuilder`.
    var settlement: StatementSettlement? = nil
    /// The item description alone (without remarks), used to group 不计收支
    /// rows into types. Nil falls back to the first part of `note`.
    var itemDescription: String? = nil
    /// Category used to group 不计收支 rows; nil uses `sourceCategory`.
    var groupingCategory: String? = nil
    /// Set by a parser when the row cannot be imported safely as-is (e.g. one
    /// payment funded by several accounts); the row goes to review.
    var reviewReason: String? = nil

    var id: Int { line }
}

struct StatementRowError: Identifiable, Equatable {
    let line: Int
    let message: String
    var id: Int { line }
}

struct ParsedStatement {
    let sourceID: String
    let sourceName: String
    let rows: [StatementRow]
    let errors: [StatementRowError]
    /// Something about this source the user should know before confirming.
    var notice: String? = nil
}

enum StatementImportError: LocalizedError, Equatable {
    case unreadableEncoding
    case unreadableSpreadsheet
    case unreadablePDF
    case unknownSource
    case missingHeader(String)
    case emptyFile
    case fileTooLarge(Int)
    case nothingToImport
    case unmappedPaymentMethod(String)
    case missingLedger
    case changedSinceReview
    case currencyMismatch(String)
    case invalidTransferRoute(String)

    var errorDescription: String? {
        switch self {
        case .unreadableEncoding: "无法识别文件编码。请使用平台导出的原始 CSV 文件。"
        case .unreadablePDF: "无法读取这个 PDF。请使用平台生成的原始电子版账单（不是扫描件或截图）。"
        case .unreadableSpreadsheet: "无法读取这个 Excel 文件。请使用平台导出的原始 .xlsx，或另存为 CSV 后再导入。"
        case .unknownSource: "暂不支持这种账单格式。目前支持：\(StatementParserRegistry.supportedNames)。"
        case .missingHeader(let source): "没有找到\(source)账单的表头行，文件可能被修改过。"
        case .emptyFile: "文件里没有交易记录。"
        case .fileTooLarge(let limit): "文件超过 \(limit / 1_048_576) MB，请分段导出后再导入。"
        case .nothingToImport: "没有可写入的新记录。"
        case .unmappedPaymentMethod(let method): "还没有为“\(method.isEmpty ? "未注明" : method)”选择入账账户。"
        case .missingLedger: "请选择目标账本。"
        case .changedSinceReview: "预览后账本已变化，请重新选择文件生成预览。"
        case .currencyMismatch(let currency): "所选账户币种与账单币种（\(currency)）不一致。Sumi 不会自动换算，请选择 \(currency) 账户。"
        case .invalidTransferRoute(let label): "“\(label)”的转出和转入账户不能相同。"
        }
    }
}

// MARK: - Parsers

/// A statement format. Add a new source by adding one type that conforms and
/// registering it in `StatementParserRegistry.parsers`.
protocol StatementParser {
    static var sourceID: String { get }
    static var displayName: String { get }
    /// Cheap check on the decoded text (header lines) without full parsing.
    static func canParse(_ text: String) -> Bool
    static func parse(_ text: String) throws -> ParsedStatement
}

/// A statement format delivered as PDF. `parse` returns nil when the PDF is
/// not this format, so several PDF sources can be tried in turn.
protocol PDFStatementParser {
    static var displayName: String { get }
    static func parse(pages: [PDFTableExtractor.Page]) throws -> ParsedStatement?
}

enum StatementParserRegistry {
    static let parsers: [any StatementParser.Type] = [AlipayStatementParser.self, WeChatStatementParser.self, QQWalletStatementParser.self, JDStatementParser.self, SumiCSVStatementParser.self]
    static let maximumFileBytes = 20 * 1_048_576

    static let pdfParsers: [any PDFStatementParser.Type] = [WeChatPDFStatementParser.self, HSBCStatementParser.self, DouyinPDFStatementParser.self, ICBCStatementParser.self]

    static var supportedNames: String {
        // Platforms only; Sumi's own template is offered separately.
        let platforms = parsers.filter { ObjectIdentifier($0) != ObjectIdentifier(SumiCSVStatementParser.self) }
        return (platforms.map { $0.displayName } + pdfParsers.map { "\($0.displayName)（PDF）" }).joined(separator: "、")
    }

    static func isPDF(_ data: Data) -> Bool { data.prefix(5) == Data("%PDF-".utf8) }

    static func parse(data: Data) throws -> ParsedStatement {
        guard data.count <= maximumFileBytes else { throw StatementImportError.fileTooLarge(maximumFileBytes) }
        if isPDF(data) {
            let pages = try PDFTableExtractor.pages(from: data)
            for parser in pdfParsers {
                if let statement = try parser.parse(pages: pages) { return statement }
            }
            throw StatementImportError.unknownSource
        }
        // .xlsx exports are read as their first sheet rendered to CSV text.
        let text = XLSXReader.isXLSX(data) ? try XLSXReader.firstSheetCSV(data) : try decode(data)
        guard let parser = parsers.first(where: { $0.canParse(text) }) else { throw StatementImportError.unknownSource }
        return try parser.parse(text)
    }

    /// Platform exports are UTF-8 (with or without BOM) or GB18030/GBK.
    static func decode(_ data: Data) throws -> String {
        if let text = String(data: data, encoding: .utf8) {
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(data: data, encoding: gb18030) { return text }
        throw StatementImportError.unreadableEncoding
    }
}

enum StatementFingerprint {
    /// Prefers the source's own transaction ID; falls back to a hash of the
    /// row's content so identical exports always dedupe.
    static func make(sourceID: String, transactionID: String, occurredAt: Date, amountMinor: Int64,
                     direction: StatementDirection, counterparty: String) -> String {
        let id = transactionID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return "\(sourceID)|\(id)" }
        let material = "\(Int(occurredAt.timeIntervalSince1970))|\(amountMinor)|\(direction.rawValue)|\(counterparty)"
        let digest = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(sourceID)|h:\(digest.prefix(24))"
    }

    /// Rows without a source ID that share a content hash within one file get
    /// "#2", "#3"… so genuine twins are not collapsed into one; every member of
    /// such a group is flagged for review. The first occurrence keeps the plain
    /// hash, so fingerprints of unambiguous rows never change.
    static func disambiguate(_ rows: [StatementRow]) -> [StatementRow] {
        let groups = Dictionary(grouping: rows.indices.filter { rows[$0].sourceTransactionID.isEmpty }) { rows[$0].fingerprint }
        var result = rows
        for indices in groups.values where indices.count > 1 {
            for (occurrence, index) in indices.enumerated() {
                if occurrence > 0 { result[index].fingerprint += "#\(occurrence + 1)" }
                result[index].isAmbiguousTwin = true
            }
        }
        return result
    }
}

/// Minimal RFC 4180 CSV line splitter (quotes, escaped quotes). Values are
/// trimmed of spaces and the tab characters some exports append.
enum CSVLine {
    static func split(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = Array(line).makeIterator()
        while let ch = iterator.next() {
            if inQuotes {
                if ch == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { current.append("\"") }
                        else { inQuotes = false; if next == "," { fields.append(current); current = "" } else { current.append(next) } }
                    } else { inQuotes = false }
                } else { current.append(ch) }
            } else if ch == "\"" && current.trimmingCharacters(in: .whitespaces).isEmpty {
                current = ""; inQuotes = true
            } else if ch == "," {
                fields.append(current); current = ""
            } else { current.append(ch) }
        }
        fields.append(current)
        return fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

// MARK: - Read-only preview

enum StatementRowDisposition: Equatable {
    /// Will be written on confirm.
    case new
    /// Already in the ledger (or earlier in this file); never written.
    case duplicate
    /// Needs a human decision; not written by this version of the importer.
    case uncertain(String)
    /// Closed / failed in the source; never written.
    case skipped(String)
}

struct StatementPreviewRow: Identifiable, Equatable {
    let row: StatementRow
    let disposition: StatementRowDisposition
    let kind: TransactionKind?
    /// Normalized payment-method key used for account mapping.
    let methodKey: String
    /// For rows the source marks as neither income nor expense: the type the
    /// user maps once to a from/to account pair. Nil for every other row.
    var transferTypeKey: String? = nil
    var id: Int { row.id }
}

/// One group of transfer-like rows (e.g. 投资理财 · 余额宝 · 余额宝-自动转入).
struct StatementTransferType: Identifiable, Equatable {
    let key: String
    let label: String
    let currencyCode: String
    let count: Int
    let totalMinor: Int64
    var id: String { key }
}

/// What a 不计收支 type becomes: a transfer between two accounts, or income
/// into one account (e.g. daily yield paid into a money-market fund).
struct StatementTransferRoute: Equatable, Hashable {
    enum Treatment: String, Codable { case transfer, income }

    let treatment: Treatment
    /// Transfer source. For income it equals `toAccountID` and is unused.
    let fromAccountID: UUID
    /// Transfer destination, or the account receiving the income.
    let toAccountID: UUID
    /// Income category; nil means the ledger's default income category
    /// (`StatementImportService.defaultIncomeCategoryName`, created if missing).
    let incomeCategoryID: UUID?

    init(fromAccountID: UUID, toAccountID: UUID) {
        treatment = .transfer
        self.fromAccountID = fromAccountID
        self.toAccountID = toAccountID
        incomeCategoryID = nil
    }

    static func income(accountID: UUID, categoryID: UUID? = nil) -> StatementTransferRoute {
        StatementTransferRoute(treatment: .income, fromAccountID: accountID, toAccountID: accountID,
                               incomeCategoryID: categoryID)
    }

    private init(treatment: Treatment, fromAccountID: UUID, toAccountID: UUID, incomeCategoryID: UUID?) {
        self.treatment = treatment
        self.fromAccountID = fromAccountID
        self.toAccountID = toAccountID
        self.incomeCategoryID = incomeCategoryID
    }

    var isIncome: Bool { treatment == .income }
    /// Accounts the route writes to.
    var accountIDs: [UUID] { isIncome ? [toAccountID] : [fromAccountID, toAccountID] }

    fileprivate static func stored(treatment: Treatment, fromAccountID: UUID, toAccountID: UUID,
                                   incomeCategoryID: UUID?) -> StatementTransferRoute {
        treatment == .income ? .income(accountID: toAccountID, categoryID: incomeCategoryID)
            : StatementTransferRoute(fromAccountID: fromAccountID, toAccountID: toAccountID)
    }
}

struct StatementPreview {
    let sourceID: String
    let sourceName: String
    let fileName: String
    let rows: [StatementPreviewRow]
    let errors: [StatementRowError]
    var notice: String? = nil

    var newRows: [StatementPreviewRow] { rows.filter { $0.disposition == .new } }
    var duplicateRows: [StatementPreviewRow] { rows.filter { $0.disposition == .duplicate } }
    var uncertainRows: [StatementPreviewRow] { rows.filter { if case .uncertain = $0.disposition { true } else { false } } }
    var skippedRows: [StatementPreviewRow] { rows.filter { if case .skipped = $0.disposition { true } else { false } } }
    /// New rows that become income, expense or refund.
    var incomeExpenseRows: [StatementPreviewRow] { newRows.filter { $0.transferTypeKey == nil } }
    /// New rows that become transfers once their type has a route.
    var transferRows: [StatementPreviewRow] { newRows.filter { $0.transferTypeKey != nil } }
    /// Statement currency of the rows mapped through a payment method.
    func currencyCode(forMethod key: String) -> String {
        incomeExpenseRows.first { $0.methodKey == key }?.row.currencyCode ?? "CNY"
    }
    /// Payment methods that need an account before confirming, in first-seen order.
    var requiredMethodKeys: [String] {
        var seen = Set<String>(); var keys: [String] = []
        for row in incomeExpenseRows where seen.insert(row.methodKey).inserted { keys.append(row.methodKey) }
        return keys
    }
    /// Transfer types in first-seen order. A type without a route is simply
    /// not imported.
    var transferTypes: [StatementTransferType] {
        var order: [String] = []
        var groups: [String: [StatementPreviewRow]] = [:]
        for row in transferRows {
            guard let key = row.transferTypeKey else { continue }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(row)
        }
        return order.map { key in
            let rows = groups[key] ?? []
            return StatementTransferType(key: key, label: StatementTransferTypeKey.label(for: key),
                                         currencyCode: rows.first?.row.currencyCode ?? "CNY", count: rows.count,
                                         totalMinor: rows.reduce(0) { $0 + $1.row.amountMinor })
        }
    }
    /// Rows of types the user has not routed; they stay out of the ledger.
    func unroutedTransferCount(routes: [String: StatementTransferRoute]) -> Int {
        transferRows.filter { routes[$0.transferTypeKey ?? ""] == nil }.count
    }
}

/// Groups transfer-like rows so the user decides once per kind of movement.
/// Key = source category | payment method | description head. The head drops
/// digits (dates, order numbers) so recurring rows share a type. Refunds and
/// spending in known spending categories (e.g. from shared pockets) collapse
/// into one type per category and payment method; every other category,
/// including an empty one, keeps the description head.
enum StatementTransferTypeKey {
    static let separator: Character = "|"
    /// Categories whose description tells movements apart (转入 vs 转出 …).
    static let movementCategories: Set<String> = ["投资理财", "信用借还", "账户存取", "转账红包"]

    static func make(for row: StatementRow, methodKey: String) -> String {
        let category = clean(row.groupingCategory ?? row.sourceCategory)
        let head = descriptionHead(row.itemDescription ?? row.note)
        let kind: String
        if category == "退款" || head.hasPrefix("退款") { kind = "退款" }
        else if isSpendingCategory(category) { kind = "" }
        else { kind = head }
        return [category, clean(methodKey), kind].joined(separator: String(separator))
    }

    /// Known spending categories group by category and method only. Empty or
    /// unrecognized categories keep the description so different movements
    /// (转入 vs 转出) never share one route.
    static func isSpendingCategory(_ category: String) -> Bool {
        !movementCategories.contains(category) && StatementCategorySuggester.hints[category] != nil
    }

    static func label(for key: String) -> String {
        let parts = key.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        let names = parts.enumerated().map { index, part in
            part.isEmpty ? (index == 1 ? "未注明付款方式" : "未分类") : part
        }
        return (parts.count == 3 && parts[2].isEmpty ? names.prefix(2) : names[...]).joined(separator: " · ")
    }

    /// "余额宝-2026.01.02 · 备注" → "余额宝"; "余额宝-自动转入" stays.
    static func descriptionHead(_ note: String) -> String {
        let item = note.components(separatedBy: " · ").first ?? ""
        // Digits only: Character.isNumber is also true for CJK numerals
        // such as 一, 万 or 京, which are part of ordinary names.
        let head = item.prefix { !(("0"..."9").contains($0) || ("０"..."９").contains($0)) }
        let trimmed = String(head).trimmingCharacters(in: CharacterSet(charactersIn: " -_·:：(（[【#").union(.whitespaces))
        return clean(String(trimmed.prefix(16)))
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: String(separator), with: "/").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum StatementPreviewBuilder {
    /// Statuses where no money moved; such rows are skipped.
    static let failedStatusKeywords = ["关闭", "失败", "已退回", "冻结", "解冻", "下单成功", "撤销", "取消"]
    /// Terminal success statuses. Anything else (待付款, 进行中, 等待…, empty)
    /// is not settled yet and goes to review instead of being imported.
    static let settledStatusKeywords = ["成功", "完成"]

    /// Builds the preview without touching the store's contents.
    static func build(_ statement: ParsedStatement, fileName: String,
                      existingFingerprints: Set<String>) -> StatementPreview {
        var seen = existingFingerprints
        let rows = statement.rows.map { row -> StatementPreviewRow in
            let key = methodKey(for: row.paymentMethod)
            if let reason = skipReason(row) {
                return StatementPreviewRow(row: row, disposition: .skipped(reason), kind: nil, methodKey: key)
            }
            if seen.contains(row.fingerprint) {
                return StatementPreviewRow(row: row, disposition: .duplicate, kind: nil, methodKey: key)
            }
            if row.hasUnreadableText {
                return StatementPreviewRow(row: row, disposition: .uncertain(StatementRow.unreadableTextReason), kind: nil, methodKey: key)
            }
            let settled = row.settlement.map { $0 == .settled } ?? settledStatusKeywords.contains(where: { row.status.contains($0) })
            if !settled {
                let status = row.status.isEmpty ? "未注明" : row.status
                return StatementPreviewRow(row: row, disposition: .uncertain("状态为“\(status)”，交易尚未完成，本次不导入"),
                                           kind: nil, methodKey: key)
            }
            if let reason = row.reviewReason {
                return StatementPreviewRow(row: row, disposition: .uncertain(reason), kind: nil, methodKey: key)
            }
            if row.isAmbiguousTwin {
                return StatementPreviewRow(row: row, disposition: .uncertain("没有订单号，且同一时间有金额、对象都相同的另一笔记录，请人工确认"),
                                           kind: nil, methodKey: key)
            }
            switch row.direction {
            case .neutral:
                seen.insert(row.fingerprint)
                return StatementPreviewRow(row: row, disposition: .new, kind: .transfer, methodKey: key,
                                           transferTypeKey: StatementTransferTypeKey.make(for: row, methodKey: key))
            case .outflow:
                seen.insert(row.fingerprint)
                return StatementPreviewRow(row: row, disposition: .new, kind: .expense, methodKey: key)
            case .inflow:
                seen.insert(row.fingerprint)
                let isRefund = row.status.contains("退款") || row.sourceCategory.hasSuffix("退款")
                return StatementPreviewRow(row: row, disposition: .new, kind: isRefund ? .refund : .income, methodKey: key)
            }
        }
        return StatementPreview(sourceID: statement.sourceID, sourceName: statement.sourceName, fileName: fileName,
                                rows: rows, errors: statement.errors, notice: statement.notice)
    }

    static func skipReason(_ row: StatementRow) -> String? {
        if row.settlement == .failed { return "状态为“\(row.status)”，未实际发生资金变动" }
        if row.settlement != nil { return nil }
        guard let keyword = failedStatusKeywords.first(where: { row.status.contains($0) }) else { return nil }
        return "状态为“\(row.status)”，未实际发生资金变动（\(keyword)）"
    }

    /// "花呗&红包" → "花呗"; "储蓄卡(1234)" stays as-is so different cards map separately.
    static func methodKey(for paymentMethod: String) -> String {
        paymentMethod.split(separator: "&").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

// MARK: - In-app mapping (stored on device, never in code)

/// Remembers which Sumi account a statement's payment method maps to, and the
/// target ledger (`methodKey == ledgerKey`), per source.
@Model final class ImportAccountMapping {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var sourceMethodKey: String
    var sourceID: String
    var methodKey: String
    var accountID: UUID?
    var ledgerID: UUID?
    var updatedAt: Date

    static let ledgerKey = "__ledger__"

    init(id: UUID = UUID(), sourceID: String, methodKey: String, accountID: UUID? = nil,
         ledgerID: UUID? = nil, updatedAt: Date = .now) {
        self.id = id
        self.sourceMethodKey = "\(sourceID)|\(methodKey)"
        self.sourceID = sourceID
        self.methodKey = methodKey
        self.accountID = accountID
        self.ledgerID = ledgerID
        self.updatedAt = updatedAt
    }
}

/// Remembers, per source and 不计收支 type, how its rows are recorded: a
/// transfer between two accounts, or income into one account. Types without a
/// row here are not imported.
@Model final class ImportTransferMapping {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var sourceTypeKey: String
    var sourceID: String
    var typeKey: String
    var fromAccountID: UUID
    var toAccountID: UUID
    var treatmentRawValue: String = StatementTransferRoute.Treatment.transfer.rawValue
    var incomeCategoryID: UUID?
    var updatedAt: Date

    init(id: UUID = UUID(), sourceID: String, typeKey: String, route: StatementTransferRoute,
         updatedAt: Date = .now) {
        self.id = id
        self.sourceTypeKey = "\(sourceID)|\(typeKey)"
        self.sourceID = sourceID
        self.typeKey = typeKey
        self.fromAccountID = route.fromAccountID
        self.toAccountID = route.toAccountID
        self.treatmentRawValue = route.treatment.rawValue
        self.incomeCategoryID = route.incomeCategoryID
        self.updatedAt = updatedAt
    }

    var route: StatementTransferRoute {
        get {
            .stored(treatment: StatementTransferRoute.Treatment(rawValue: treatmentRawValue) ?? .transfer,
                    fromAccountID: fromAccountID, toAccountID: toAccountID, incomeCategoryID: incomeCategoryID)
        }
        set {
            fromAccountID = newValue.fromAccountID
            toAccountID = newValue.toAccountID
            treatmentRawValue = newValue.treatment.rawValue
            incomeCategoryID = newValue.incomeCategoryID
        }
    }
}

// MARK: - Category suggestions

enum StatementCategorySuggester {
    /// Source category label → names to look for among the ledger's own categories.
    static let hints: [String: [String]] = [
        "餐饮美食": ["餐饮", "饮食", "吃饭"],
        "交通出行": ["交通", "出行"],
        "爱车养车": ["交通", "汽车"],
        "日用百货": ["日用品", "购物"],
        "家居家装": ["家居维修", "居住", "购物"],
        "数码电器": ["数码家电", "数码", "购物"],
        "服饰装扮": ["服饰", "购物"],
        "美容美发": ["健康与生活", "购物"],
        "充值缴费": ["通信", "账单与服务"],
        "住房物业": ["房租", "水电燃气", "居住"],
        "医疗健康": ["医疗健康", "健康"],
        "教育培训": ["学习", "教育"],
        "文化休闲": ["娱乐人情", "娱乐"],
        "运动户外": ["娱乐人情", "运动"],
        "酒店旅游": ["长途出行", "旅行", "交通"],
        "生活服务": ["账单与服务", "生活"],
        "商业服务": ["账单与服务"],
        "公共服务": ["账单与服务"],
        "保险": ["保险", "账单与服务"],
        "公益捐赠": ["娱乐人情", "捐赠"],
        "母婴亲子": ["购物"],
        "宠物": ["购物", "宠物"],
        "转账红包": ["礼金", "娱乐人情"],
        "投资理财": ["投资收益"],
        "收入": ["其他收入", "工资"],
    ]

    /// Picks an existing category of the right kind; prefers sub-categories.
    static func suggest(sourceCategory: String, kind: TransactionKind,
                        categories: [LedgerCategory], ledgerID: UUID) -> LedgerCategory? {
        let wantedKind: CategoryKind = kind == .expense ? .expense : .income
        guard kind == .expense || kind == .income else { return nil }
        let pool = categories.filter { !$0.isArchived && $0.kind == wantedKind && ($0.ledgerID == ledgerID || $0.ledgerID == nil) }
        let names = [sourceCategory] + (hints[sourceCategory] ?? [])
        for name in names where !name.isEmpty {
            let matches = pool.filter { $0.name == name }
            if let match = matches.first(where: { $0.ledgerID == ledgerID }) ?? matches.first { return match }
        }
        return nil
    }
}

// MARK: - Confirmed write

enum StatementImportService {
    struct Result: Equatable {
        let batchID: UUID
        let inserted: Int
        let updated: Int
        let skippedDuplicates: Int
        let leftForReview: Int
        var likelyDuplicates = 0
    }

    /// Every statement row already recorded. A transfer merged from both of
    /// its sides keeps the second row's fingerprint on the destination.
    static func existingFingerprints(in context: ModelContext) throws -> Set<String> {
        var descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate {
            $0.sourceFingerprint != nil || $0.destinationSourceFingerprint != nil
        })
        descriptor.propertiesToFetch = [\.sourceFingerprint, \.destinationSourceFingerprint]
        return Set(try context.fetch(descriptor).flatMap { [$0.sourceFingerprint, $0.destinationSourceFingerprint].compactMap { $0 } })
    }

    /// Writes only the preview's `.new` rows, atomically, and records an
    /// ImportBatch. Re-checks fingerprints so a stale preview cannot duplicate.
    /// Transfer rows are written only for types in `transferRoutes`, as one
    /// `.transfer` per row (never as income plus expense). `excludedRowIDs`
    /// are likely duplicates the user did not choose to import.
    @MainActor
    static func commit(_ preview: StatementPreview, ledgerID: UUID?, accountByMethod: [String: UUID],
                       transferRoutes: [String: StatementTransferRoute] = [:], excludedRowIDs: Set<Int> = [],
                       applyCategorySuggestions: Bool, context: ModelContext) throws -> Result {
        guard let ledgerID else { throw StatementImportError.missingLedger }
        let unrouted = preview.unroutedTransferCount(routes: transferRoutes)
        let importable = preview.newRows.filter { $0.transferTypeKey == nil || transferRoutes[$0.transferTypeKey!] != nil }
        let rows = importable.filter { !excludedRowIDs.contains($0.id) }
        let excluded = importable.count - rows.count
        guard !rows.isEmpty else { throw StatementImportError.nothingToImport }
        for key in preview.requiredMethodKeys where accountByMethod[key] == nil {
            throw StatementImportError.unmappedPaymentMethod(key)
        }
        let usedTypes = Set(preview.transferRows.compactMap(\.transferTypeKey))
        let routes = transferRoutes.filter { usedTypes.contains($0.key) }
        for (key, route) in routes where !route.isIncome && route.fromAccountID == route.toAccountID {
            throw StatementImportError.invalidTransferRoute(StatementTransferTypeKey.label(for: key))
        }
        let accounts = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Account>()).map { ($0.id, $0) })
        let routedAccountIDs = routes.values.flatMap(\.accountIDs)
        for id in Set(accountByMethod.values).union(routedAccountIDs) where accounts[id] == nil {
            throw StatementImportError.changedSinceReview
        }
        let current = try existingFingerprints(in: context)
        let needsIncomeCategories = routes.values.contains(where: \.isIncome)
        let categories = applyCategorySuggestions || needsIncomeCategories
            ? try context.fetch(FetchDescriptor<LedgerCategory>()) : []
        for route in routes.values {
            guard let id = route.incomeCategoryID else { continue }
            guard let category = categories.first(where: { $0.id == id }), category.kind == .income,
                  category.ledgerID == nil || category.ledgerID == ledgerID else {
                throw StatementImportError.changedSinceReview
            }
        }
        var resolvedDefault: LedgerCategory?
        func incomeCategoryID(for route: StatementTransferRoute) -> UUID {
            if let id = route.incomeCategoryID { return id }
            if let found = resolvedDefault ?? Self.defaultIncomeCategory(in: categories, ledgerID: ledgerID) {
                resolvedDefault = found
                return found.id
            }
            let created = LedgerCategory(name: defaultIncomeCategoryName, kind: .income, ledgerID: ledgerID)
            context.insert(created)
            resolvedDefault = created
            return created.id
        }

        var inserted = 0
        var lateDuplicates = 0
        do {
            for preview in rows {
                let row = preview.row
                guard !current.contains(row.fingerprint) else { lateDuplicates += 1; continue }
                if let typeKey = preview.transferTypeKey {
                    guard let route = routes[typeKey] else { continue }
                    guard route.accountIDs.allSatisfy({ accounts[$0]?.currencyCode == row.currencyCode }) else {
                        throw StatementImportError.currencyMismatch(row.currencyCode)
                    }
                    if route.isIncome {
                        context.insert(SumiTransaction(kind: .income, occurredAt: row.occurredAt, amountMinor: row.amountMinor,
                                                       currencyCode: row.currencyCode, ledgerID: ledgerID,
                                                       accountID: route.toAccountID, categoryID: incomeCategoryID(for: route),
                                                       counterparty: row.counterparty, note: row.note,
                                                       sourceFingerprint: row.fingerprint))
                        inserted += 1
                        continue
                    }
                    context.insert(SumiTransaction(kind: .transfer, occurredAt: row.occurredAt, amountMinor: row.amountMinor,
                                                   currencyCode: row.currencyCode, ledgerID: ledgerID,
                                                   accountID: route.fromAccountID, destinationAccountID: route.toAccountID,
                                                   transferGroupID: UUID(), counterparty: row.counterparty, note: row.note,
                                                   sourceFingerprint: row.fingerprint))
                    inserted += 1
                    continue
                }
                guard let kind = preview.kind, let accountID = accountByMethod[preview.methodKey] else { continue }
                guard accounts[accountID]?.currencyCode == row.currencyCode else {
                    throw StatementImportError.currencyMismatch(row.currencyCode)
                }
                let category = applyCategorySuggestions
                    ? StatementCategorySuggester.suggest(sourceCategory: row.sourceCategory, kind: kind,
                                                         categories: categories, ledgerID: ledgerID) : nil
                context.insert(SumiTransaction(kind: kind, occurredAt: row.occurredAt, amountMinor: row.amountMinor,
                                               currencyCode: row.currencyCode,
                                               ledgerID: ledgerID, accountID: accountID, categoryID: category?.id,
                                               counterparty: row.counterparty, note: row.note,
                                               sourceFingerprint: row.fingerprint))
                inserted += 1
            }
            guard inserted > 0 else { throw StatementImportError.nothingToImport }
            let batch = ImportBatch(sourceName: "\(preview.sourceName) · \(preview.fileName)",
                                    totalRows: preview.rows.count, acceptedRows: inserted,
                                    duplicateRows: preview.duplicateRows.count + lateDuplicates + excluded,
                                    reviewRows: preview.uncertainRows.count + preview.errors.count + unrouted)
            context.insert(batch)
            try rememberMappings(sourceID: preview.sourceID, ledgerID: ledgerID, accountByMethod: accountByMethod, context: context)
            try rememberTransferRoutes(sourceID: preview.sourceID, types: usedTypes, routes: routes, context: context)
            try context.save()
            return Result(batchID: batch.id, inserted: inserted, updated: 0,
                          skippedDuplicates: preview.duplicateRows.count + lateDuplicates,
                          leftForReview: preview.uncertainRows.count + preview.errors.count + unrouted,
                          likelyDuplicates: excluded)
        } catch {
            context.rollback()
            throw error
        }
    }

    static func savedMappings(sourceID: String, context: ModelContext) throws -> (ledgerID: UUID?, accounts: [String: UUID]) {
        let rows = try context.fetch(FetchDescriptor<ImportAccountMapping>(predicate: #Predicate { $0.sourceID == sourceID }))
        var accounts: [String: UUID] = [:]
        var ledgerID: UUID?
        for row in rows {
            if row.methodKey == ImportAccountMapping.ledgerKey { ledgerID = row.ledgerID }
            else if let accountID = row.accountID { accounts[row.methodKey] = accountID }
        }
        return (ledgerID, accounts)
    }

    /// Income category used when a type is recorded as income without an
    /// explicit category.
    static let defaultIncomeCategoryName = "投资收益"

    /// The ledger's own default income category, else a shared one.
    static func defaultIncomeCategory(in categories: [LedgerCategory], ledgerID: UUID) -> LedgerCategory? {
        let matches = categories.filter { !$0.isArchived && $0.kind == .income && $0.name == defaultIncomeCategoryName
            && ($0.ledgerID == ledgerID || $0.ledgerID == nil) }
        return matches.first { $0.ledgerID == ledgerID } ?? matches.first
    }

    static func savedTransferRoutes(sourceID: String, context: ModelContext) throws -> [String: StatementTransferRoute] {
        let rows = try context.fetch(FetchDescriptor<ImportTransferMapping>(predicate: #Predicate { $0.sourceID == sourceID }))
        return Dictionary(rows.map { ($0.typeKey, $0.route) }, uniquingKeysWith: { first, _ in first })
    }

    /// Saves the routes chosen for the types in this file; a type the user
    /// cleared in this preview forgets its old route.
    private static func rememberTransferRoutes(sourceID: String, types: Set<String>,
                                               routes: [String: StatementTransferRoute], context: ModelContext) throws {
        let existing = try context.fetch(FetchDescriptor<ImportTransferMapping>(predicate: #Predicate { $0.sourceID == sourceID }))
        for typeKey in types {
            let row = existing.first { $0.typeKey == typeKey }
            switch (row, routes[typeKey]) {
            case let (row?, route?):
                row.route = route; row.updatedAt = .now
            case let (nil, route?):
                context.insert(ImportTransferMapping(sourceID: sourceID, typeKey: typeKey, route: route))
            case let (row?, nil):
                context.delete(row)
            case (nil, nil):
                break
            }
        }
    }

    private static func rememberMappings(sourceID: String, ledgerID: UUID, accountByMethod: [String: UUID],
                                         context: ModelContext) throws {
        let existing = try context.fetch(FetchDescriptor<ImportAccountMapping>(predicate: #Predicate { $0.sourceID == sourceID }))
        func upsert(_ key: String, account: UUID?, ledger: UUID?) {
            if let row = existing.first(where: { $0.methodKey == key }) {
                row.accountID = account; row.ledgerID = ledger; row.updatedAt = .now
            } else {
                context.insert(ImportAccountMapping(sourceID: sourceID, methodKey: key, accountID: account, ledgerID: ledger))
            }
        }
        upsert(ImportAccountMapping.ledgerKey, account: nil, ledger: ledgerID)
        for (key, accountID) in accountByMethod { upsert(key, account: accountID, ledger: nil) }
    }
}
