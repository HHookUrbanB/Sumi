import Foundation

public enum ReconciliationDraftMode: String, CaseIterable, Codable, Sendable {
    case existingTransactionChange
    case newTransaction

    public var title: String {
        switch self {
        case .existingTransactionChange: "已有流水修改建议"
        case .newTransaction: "新流水草稿"
        }
    }
}

public enum ReconciliationDraftStatus: String, CaseIterable, Codable, Sendable {
    case draft, confirmed, rejected, withdrawn

    public var title: String {
        switch self {
        case .draft: "草稿"
        case .confirmed: "已确认"
        case .rejected: "不采用"
        case .withdrawn: "已撤销"
        }
    }
}

public struct DraftFieldValues: Codable, Equatable, Sendable {
    public var date: Date?
    public var amountMinor: Int64?
    public var currencyCode: String?
    public var paymentAccount: String?
    public var destinationAccount: String?
    public var transactionType: DesktopTransactionKind?
    public var category: String?
    public var counterparty: String?
    public var note: String?
    public var timePrecision: String?
    public var tags: [String]?
    public var components: [DraftAmountComponent]?
    public var relatedDraftIDs: [UUID]?

    public init(date: Date? = nil, amountMinor: Int64? = nil, currencyCode: String? = nil,
                paymentAccount: String? = nil, destinationAccount: String? = nil,
                transactionType: DesktopTransactionKind? = nil,
                category: String? = nil, counterparty: String? = nil, note: String? = nil,
                timePrecision: String? = nil, tags: [String]? = nil,
                components: [DraftAmountComponent]? = nil, relatedDraftIDs: [UUID]? = nil) {
        self.date = date; self.amountMinor = amountMinor; self.currencyCode = currencyCode
        self.paymentAccount = paymentAccount; self.destinationAccount = destinationAccount
        self.transactionType = transactionType
        self.category = category; self.counterparty = counterparty; self.note = note
        self.timePrecision = timePrecision; self.tags = tags; self.components = components
        self.relatedDraftIDs = relatedDraftIDs
    }

    /// Apply values exposed by the editor without dropping evidence it does not display.
    public func replacingEditableFields(amountMinor: Int64?, currencyCode: String?,
                                         paymentAccount: String?, transactionType: DesktopTransactionKind?,
                                         category: String?) -> Self {
        var result = self
        result.amountMinor = amountMinor
        result.currencyCode = currencyCode
        result.paymentAccount = paymentAccount
        result.transactionType = transactionType
        result.category = category
        return result
    }

    public init(transaction: DesktopTransaction) {
        self.init(date: transaction.occurredAt, amountMinor: transaction.amountMinor,
                  currencyCode: transaction.currencyCode, paymentAccount: transaction.account,
                  destinationAccount: transaction.destinationAccount, transactionType: transaction.kind, category: transaction.category,
                  counterparty: transaction.counterparty, note: transaction.note)
    }
}

public struct DraftAmountComponent: Codable, Equatable, Sendable {
    public var label: String
    public var amountMinor: Int64

    public init(label: String, amountMinor: Int64) {
        self.label = label
        self.amountMinor = amountMinor
    }
}

public struct ReconciliationDraft: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var mode: ReconciliationDraftMode
    public var date: Date
    public var sourceTransactionID: UUID?
    public var userPlainLanguagePurpose: String
    public var originalValue: DraftFieldValues?
    public var proposedValue: DraftFieldValues
    public var status: ReconciliationDraftStatus
    public var uncertainty: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), mode: ReconciliationDraftMode, date: Date,
                sourceTransactionID: UUID? = nil, userPlainLanguagePurpose: String,
                originalValue: DraftFieldValues? = nil, proposedValue: DraftFieldValues,
                status: ReconciliationDraftStatus = .draft, uncertainty: String = "",
                createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id; self.mode = mode; self.date = date; self.sourceTransactionID = sourceTransactionID
        self.userPlainLanguagePurpose = userPlainLanguagePurpose; self.originalValue = originalValue
        self.proposedValue = proposedValue; self.status = status; self.uncertainty = uncertainty
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public enum ReconciliationDraftError: Error, Equatable, LocalizedError {
    case existingChangeRequiresSource
    case newDraftCannotHaveSource
    case sourceTransactionMissing
    case originalValueRequired
    case editingSourceCannotChange
    case documentChangedOnDisk
    case emptyPurpose
    case negativeAmount
    case duplicate(UUID)

    public var errorDescription: String? {
        switch self {
        case .existingChangeRequiresSource: "已有流水修改建议必须关联来源 UUID。"
        case .newDraftCannotHaveSource: "新流水草稿不能冒用已有流水 UUID。"
        case .sourceTransactionMissing: "关联的来源流水不存在于当前只读快照。"
        case .originalValueRequired: "已有流水修改建议必须保留原值。"
        case .editingSourceCannotChange: "不能更换这条草稿的原始流水或草稿类型，请先新建草稿。"
        case .documentChangedOnDisk: "草稿已被另一个窗口更新。请重新打开逐日核账后再编辑。"
        case .emptyPurpose: "请先用大白话说明这笔钱的真实用途。"
        case .negativeAmount: "金额不能是负数；未知金额请留空。"
        case .duplicate: "检测到重复草稿，未另建一条。"
        }
    }
}

public struct ReconciliationDraftDocument: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var baseSnapshotLabel: String
    public var drafts: [ReconciliationDraft]

    public init(baseSnapshotLabel: String, drafts: [ReconciliationDraft] = []) {
        self.baseSnapshotLabel = baseSnapshotLabel; self.drafts = drafts
    }
}

public struct ReconciliationPatch: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var baseSnapshotLabel: String
    public var createdAt: Date
    public var confirmedDrafts: [ReconciliationDraft]
}

public enum ReconciliationDraftStore {
    public static func load(from url: URL, baseSnapshotLabel: String) throws -> ReconciliationDraftDocument {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ReconciliationDraftDocument(baseSnapshotLabel: baseSnapshotLabel)
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(ReconciliationDraftDocument.self, from: Data(contentsOf: url))
        guard document.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return document
    }

    public static func save(_ document: ReconciliationDraftDocument, to url: URL) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(document).write(to: url, options: [.atomic])
    }

    public static func save(_ document: ReconciliationDraftDocument, replacing expected: ReconciliationDraftDocument,
                            to url: URL) throws {
        let onDisk = try load(from: url, baseSnapshotLabel: expected.baseSnapshotLabel)
        guard onDisk == expected else { throw ReconciliationDraftError.documentChangedOnDisk }
        try save(document, to: url)
    }

    public static func upsert(_ candidate: ReconciliationDraft, in document: inout ReconciliationDraftDocument,
                              sourceTransactions: Set<UUID>) throws {
        try validate(candidate, sourceTransactions: sourceTransactions)
        if let duplicate = duplicateID(for: candidate, in: document.drafts), duplicate != candidate.id {
            throw ReconciliationDraftError.duplicate(duplicate)
        }
        var saved = candidate; saved.updatedAt = .now
        if let index = document.drafts.firstIndex(where: { $0.id == saved.id }) {
            let previous = document.drafts[index]
            guard saved.sourceTransactionID == previous.sourceTransactionID, saved.mode == previous.mode else {
                throw ReconciliationDraftError.editingSourceCannotChange
            }
            saved.createdAt = previous.createdAt
            saved.originalValue = previous.originalValue
            document.drafts[index] = saved
        } else {
            document.drafts.append(saved)
        }
    }

    public static func withdraw(_ id: UUID, in document: inout ReconciliationDraftDocument) {
        guard let index = document.drafts.firstIndex(where: { $0.id == id }) else { return }
        document.drafts[index].status = .withdrawn
        document.drafts[index].updatedAt = .now
    }

    public static func patch(from document: ReconciliationDraftDocument, at date: Date = .now) -> ReconciliationPatch {
        ReconciliationPatch(baseSnapshotLabel: document.baseSnapshotLabel, createdAt: date,
                            confirmedDrafts: document.drafts.filter { $0.status == .confirmed })
    }

    public static func drafts(on day: Date, in document: ReconciliationDraftDocument,
                              calendar: Calendar = .current) -> [ReconciliationDraft] {
        document.drafts.filter { calendar.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func validate(_ item: ReconciliationDraft, sourceTransactions: Set<UUID>) throws {
        guard !item.userPlainLanguagePurpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReconciliationDraftError.emptyPurpose
        }
        if let amount = item.proposedValue.amountMinor, amount < 0 { throw ReconciliationDraftError.negativeAmount }
        switch item.mode {
        case .existingTransactionChange:
            guard let source = item.sourceTransactionID else { throw ReconciliationDraftError.existingChangeRequiresSource }
            guard sourceTransactions.contains(source) else { throw ReconciliationDraftError.sourceTransactionMissing }
            guard item.originalValue != nil else { throw ReconciliationDraftError.originalValueRequired }
        case .newTransaction:
            guard item.sourceTransactionID == nil else { throw ReconciliationDraftError.newDraftCannotHaveSource }
        }
    }

    private static func duplicateID(for candidate: ReconciliationDraft, in items: [ReconciliationDraft]) -> UUID? {
        items.first { existing in
            guard existing.status != .withdrawn else { return false }
            if candidate.mode == .existingTransactionChange {
                return existing.mode == candidate.mode && existing.sourceTransactionID == candidate.sourceTransactionID
            }
            let calendar = Calendar(identifier: .gregorian)
            return existing.mode == .newTransaction &&
                calendar.isDate(existing.date, inSameDayAs: candidate.date) &&
                existing.proposedValue.amountMinor == candidate.proposedValue.amountMinor &&
                existing.proposedValue.currencyCode == candidate.proposedValue.currencyCode &&
                normalized(existing.proposedValue.paymentAccount) == normalized(candidate.proposedValue.paymentAccount) &&
                normalized(existing.userPlainLanguagePurpose) == normalized(candidate.userPlainLanguagePurpose)
        }?.id
    }

    private static func normalized(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

public enum DailyReconciliation {
    public static func transactions(on day: Date, in snapshot: DesktopLedgerSnapshot,
                                    calendar: Calendar = .current) -> [DesktopTransaction] {
        snapshot.transactions.filter { calendar.isDate($0.occurredAt, inSameDayAs: day) }
            .sorted { $0.occurredAt > $1.occurredAt }
    }
}
