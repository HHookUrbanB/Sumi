import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum HistoryReviewMeaning: String, CaseIterable, Identifiable {
    case expense, income, transfer, borrowing, lending, repayment, reimbursement, refund, investment, unclear
    var id: String { rawValue }
    var title: String {
        switch self {
        case .expense: "支出"
        case .income: "流入"
        case .transfer: "账户间转账"
        case .borrowing: "借入"
        case .lending: "借出"
        case .repayment: "归还借款 / 收回借出"
        case .reimbursement: "报销"
        case .refund: "退款"
        case .investment: "投资相关"
        case .unclear: "暂不确定"
        }
    }
}

/// A review is evidence about a transaction, not a replacement transaction.
/// It deliberately leaves amount, accounts, source text and current category untouched.
@Model final class TransactionReviewRecord {
    @Attribute(.unique) var transactionID: UUID
    var id: UUID
    var status: String
    var confirmedMeaningRawValue: String?
    var userNote: String
    var sourceKindRawValue: String
    var sourceCategoryID: UUID?
    var sourceUpdatedAt: Date
    var reviewedAt: Date

    init(transactionID: UUID, status: String, confirmedMeaning: HistoryReviewMeaning?, userNote: String,
         sourceKindRawValue: String, sourceCategoryID: UUID?, sourceUpdatedAt: Date, reviewedAt: Date = .now) {
        self.id = UUID(); self.transactionID = transactionID; self.status = status
        self.confirmedMeaningRawValue = confirmedMeaning?.rawValue; self.userNote = userNote
        self.sourceKindRawValue = sourceKindRawValue; self.sourceCategoryID = sourceCategoryID
        self.sourceUpdatedAt = sourceUpdatedAt; self.reviewedAt = reviewedAt
    }
}

@Model final class CategoryAliasRecord {
    @Attribute(.unique) var originalCategoryID: UUID
    var id: UUID
    var canonicalCategoryID: UUID
    var originalName: String
    var createdAt: Date
    init(originalCategoryID: UUID, canonicalCategoryID: UUID, originalName: String, createdAt: Date = .now) {
        self.id = UUID(); self.originalCategoryID = originalCategoryID
        self.canonicalCategoryID = canonicalCategoryID; self.originalName = originalName; self.createdAt = createdAt
    }
}

@Model final class CategoryMergeRecord {
    @Attribute(.unique) var id: UUID
    var ledgerID: UUID
    var sourceCategoryID: UUID
    var targetCategoryID: UUID
    var affectedTransactionIDs: [UUID]
    var mergedAt: Date
    var isReversed: Bool
    init(id: UUID = UUID(), ledgerID: UUID, sourceCategoryID: UUID, targetCategoryID: UUID,
         affectedTransactionIDs: [UUID], mergedAt: Date = .now, isReversed: Bool = false) {
        self.id = id; self.ledgerID = ledgerID; self.sourceCategoryID = sourceCategoryID
        self.targetCategoryID = targetCategoryID; self.affectedTransactionIDs = affectedTransactionIDs
        self.mergedAt = mergedAt; self.isReversed = isReversed
    }
}

@Model final class CategoryRenameRecord {
    @Attribute(.unique) var id: UUID
    var categoryID: UUID
    var ledgerID: UUID
    var oldName: String
    var newName: String
    var renamedAt: Date
    var isReversed: Bool
    init(id: UUID = UUID(), categoryID: UUID, ledgerID: UUID, oldName: String, newName: String,
         renamedAt: Date = .now, isReversed: Bool = false) {
        self.id = id; self.categoryID = categoryID; self.ledgerID = ledgerID
        self.oldName = oldName; self.newName = newName; self.renamedAt = renamedAt; self.isReversed = isReversed
    }
}

@MainActor enum CategoryRenameService {
    private static let exact: [String: String] = [
        "Food & Drinks":"餐饮", "Shopping":"购物", "Transport":"交通", "Mobile Service":"通信服务",
        "Parking":"停车", "Gifts":"礼物人情", "Living Expense":"生活费", "Gift Money":"礼金",
        "Investment Income":"投资收益", "Other Income":"其他收入"
    ]
    static func suggestions(context: ModelContext) throws -> [(LedgerCategory, String)] {
        try context.fetch(FetchDescriptor<LedgerCategory>()).compactMap { item in
            guard !item.isArchived, item.ledgerID != nil, let value = exact[item.name] else { return nil }
            return (item, value)
        }
    }
    static func rename(_ category: LedgerCategory, to newName: String, context: ModelContext) throws -> CategoryRenameRecord {
        guard let ledgerID = category.ledgerID, exact[category.name] == newName else { throw CategoryMergeError.unsafeMapping }
        let record = CategoryRenameRecord(categoryID: category.id, ledgerID: ledgerID, oldName: category.name, newName: newName)
        category.name = newName; context.insert(record)
        do { try context.save(); return record } catch { context.rollback(); throw error }
    }
    static func reverse(_ record: CategoryRenameRecord, context: ModelContext) throws {
        guard !record.isReversed,
              let category = try context.fetch(FetchDescriptor<LedgerCategory>()).first(where: { $0.id == record.categoryID }),
              category.ledgerID == record.ledgerID, category.name == record.newName else { return }
        category.name = record.oldName; record.isReversed = true
        do { try context.save() } catch { context.rollback(); throw error }
    }
}

struct CategoryRenameReviewView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CategoryRenameRecord.renamedAt, order: .reverse) private var records: [CategoryRenameRecord]
    @State private var suggestions: [(LedgerCategory, String)] = []
    @State private var confirming: (LedgerCategory, String)?
    @State private var error: String?
    var body: some View {
        List {
            Section("精确映射建议") {
                ForEach(suggestions, id: \.0.id) { item in
                    HStack { VStack(alignment: .leading) { Text("\(item.0.name) → \(item.1)"); Text("保留分类UUID与全部历史关联").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("预览") { confirming = item } }
                }
                if suggestions.isEmpty { Text("没有白名单内的英文分类").foregroundStyle(.secondary) }
            }
            Section("可撤销重命名") { ForEach(records.filter { !$0.isReversed }) { record in HStack { Text("\(record.oldName) → \(record.newName)"); Spacer(); Button("撤销", role: .destructive) { reverse(record) } } } }
            Text("只处理内置精确白名单，不猜近义词、不跨账本、不更换分类ID。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("英文分类中文化")
        .task { reload() }
        .confirmationDialog("确认重命名？", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("确认并保留原ID") { if let confirming { rename(confirming) } }; Button("取消", role: .cancel) { confirming = nil }
        }
        .alert("无法执行", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
    private func reload() { suggestions = (try? CategoryRenameService.suggestions(context: context)) ?? [] }
    private func rename(_ item: (LedgerCategory, String)) { do { _ = try CategoryRenameService.rename(item.0, to: item.1, context: context); confirming = nil; reload() } catch { self.error = error.localizedDescription } }
    private func reverse(_ record: CategoryRenameRecord) { do { try CategoryRenameService.reverse(record, context: context); reload() } catch { self.error = error.localizedDescription } }
}

struct CategoryMergeCandidate: Identifiable {
    let source: LedgerCategory; let target: LedgerCategory; let transactionCount: Int
    var id: String { "\(source.id)|\(target.id)" }
}

private enum CategoryMergeError: LocalizedError {
    case unsafeMapping
    var errorDescription: String? { "只允许合并同一账本、同一收支类型且标准化后同名的分类。" }
}

@MainActor enum CategoryMergeService {
    static func candidates(context: ModelContext) throws -> [CategoryMergeCandidate] {
        let categories = try context.fetch(FetchDescriptor<LedgerCategory>()).filter { !$0.isArchived && $0.ledgerID != nil }
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>())
        let groups = Dictionary(grouping: categories) { item in
            "\(item.ledgerID!.uuidString)|\(item.kindRawValue)|\(normalize(item.name))"
        }
        return groups.values.flatMap { group -> [CategoryMergeCandidate] in
            let ordered = group.sorted { $0.createdAt < $1.createdAt }
            guard let target = ordered.first, ordered.count > 1 else { return [] }
            return ordered.dropFirst().map { source in
                CategoryMergeCandidate(source: source, target: target,
                    transactionCount: transactions.lazy.filter { $0.categoryID == source.id }.count)
            }
        }.sorted { $0.source.name.localizedStandardCompare($1.source.name) == .orderedAscending }
    }
    static func merge(_ candidate: CategoryMergeCandidate, context: ModelContext) throws -> CategoryMergeRecord {
        guard let ledgerID = candidate.source.ledgerID,
              candidate.target.ledgerID == ledgerID,
              candidate.source.kind == candidate.target.kind,
              normalize(candidate.source.name) == normalize(candidate.target.name) else {
            throw CategoryMergeError.unsafeMapping
        }
        let affected = try context.fetch(FetchDescriptor<SumiTransaction>()).filter { $0.categoryID == candidate.source.id }
        let record = CategoryMergeRecord(ledgerID: ledgerID, sourceCategoryID: candidate.source.id,
                                         targetCategoryID: candidate.target.id, affectedTransactionIDs: affected.map(\.id))
        affected.forEach { $0.categoryID = candidate.target.id; $0.updatedAt = .now }
        candidate.source.isArchived = true
        context.insert(CategoryAliasRecord(originalCategoryID: candidate.source.id, canonicalCategoryID: candidate.target.id, originalName: candidate.source.name))
        context.insert(record)
        do { try context.save(); return record } catch { context.rollback(); throw error }
    }
    static func reverse(_ record: CategoryMergeRecord, context: ModelContext) throws {
        guard !record.isReversed else { return }
        let ids = Set(record.affectedTransactionIDs)
        try context.fetch(FetchDescriptor<SumiTransaction>()).filter { ids.contains($0.id) && $0.categoryID == record.targetCategoryID }.forEach { $0.categoryID = record.sourceCategoryID; $0.updatedAt = .now }
        if let source = try context.fetch(FetchDescriptor<LedgerCategory>()).first(where: { $0.id == record.sourceCategoryID }) { source.isArchived = false }
        if let alias = try context.fetch(FetchDescriptor<CategoryAliasRecord>()).first(where: { $0.originalCategoryID == record.sourceCategoryID }) { context.delete(alias) }
        record.isReversed = true
        do { try context.save() } catch { context.rollback(); throw error }
    }
    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
    }
}

struct CategoryMergeReviewView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CategoryMergeRecord.mergedAt, order: .reverse) private var records: [CategoryMergeRecord]
    @State private var candidates: [CategoryMergeCandidate] = []
    @State private var confirming: CategoryMergeCandidate?
    @State private var error: String?
    var body: some View {
        List {
            Section("待确认的同账本重复项") {
                ForEach(candidates) { item in
                    VStack(alignment: .leading) {
                        Text("\(item.source.name) → \(item.target.name)").font(.headline)
                        Text("将移动 \(item.transactionCount) 笔分类关联；只限同一账本、同类型、标准化后同名。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("预览并确认") { confirming = item }
                    }
                }
                if candidates.isEmpty { Text("没有可安全判定的同名重复分类").foregroundStyle(.secondary) }
            }
            Section("可撤销记录") {
                ForEach(records.filter { !$0.isReversed }) { record in
                    HStack { Text("已合并 \(record.affectedTransactionIDs.count) 笔"); Spacer(); Button("撤销", role: .destructive) { reverse(record) } }
                }
            }
            Text("不会按相似含义猜测合并，不跨账本、不跨收支类型。合并前请先导出Sumi备份；每次操作另有可撤销映射记录。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("重复分类合并")
        .task { reload() }
        .confirmationDialog("确认合并同名分类？", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            Button("确认合并", role: .destructive) { if let confirming { merge(confirming) } }
            Button("取消", role: .cancel) { confirming = nil }
        } message: { if let confirming { Text("\(confirming.source.name) 将归档，\(confirming.transactionCount) 笔流水改用保留分类；可在本页撤销。") } }
        .alert("无法执行", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
    private func reload() { do { candidates = try CategoryMergeService.candidates(context: context) } catch { self.error = error.localizedDescription } }
    private func merge(_ item: CategoryMergeCandidate) { do { _ = try CategoryMergeService.merge(item, context: context); confirming = nil; reload() } catch { self.error = error.localizedDescription } }
    private func reverse(_ record: CategoryMergeRecord) { do { try CategoryMergeService.reverse(record, context: context); reload() } catch { self.error = error.localizedDescription } }
}

struct HistoryReviewAuditDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor enum HistoryReviewAuditExporter {
    private struct Row: Codable {
        var transactionID: UUID; var status: String; var confirmedMeaning: String?
        var userNote: String; var sourceKind: String; var sourceCategoryID: UUID?
        var sourceUpdatedAt: Date; var reviewedAt: Date
    }
    static func document(context: ModelContext) throws -> HistoryReviewAuditDocument {
        let rows = try context.fetch(FetchDescriptor<TransactionReviewRecord>(sortBy: [SortDescriptor(\.reviewedAt)])).map {
            Row(transactionID: $0.transactionID, status: $0.status, confirmedMeaning: $0.confirmedMeaningRawValue,
                userNote: $0.userNote, sourceKind: $0.sourceKindRawValue, sourceCategoryID: $0.sourceCategoryID,
                sourceUpdatedAt: $0.sourceUpdatedAt, reviewedAt: $0.reviewedAt)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        return HistoryReviewAuditDocument(data: try encoder.encode(rows))
    }
}

@MainActor enum HistoryReviewService {
    static let batchSize = 10

    static func nextBatch(context: ModelContext) throws -> [SumiTransaction] {
        let reviewed = Set(try context.fetch(FetchDescriptor<TransactionReviewRecord>()).map(\.transactionID))
        var offset = 0
        var result: [SumiTransaction] = []
        while result.count < batchSize {
            var descriptor = FetchDescriptor<SumiTransaction>(sortBy: [
                SortDescriptor(\.occurredAt), SortDescriptor(\.id)
            ])
            descriptor.fetchLimit = 200
            descriptor.fetchOffset = offset
            let page = try context.fetch(descriptor)
            if page.isEmpty { break }
            for transaction in page where !reviewed.contains(transaction.id) {
                result.append(transaction)
                if result.count == batchSize { break }
            }
            offset += page.count
        }
        return result
    }

    static func save(transaction: SumiTransaction, meaning: HistoryReviewMeaning,
                     note: String, context: ModelContext) throws {
        let id = transaction.id
        guard try context.fetchCount(FetchDescriptor<TransactionReviewRecord>(predicate: #Predicate { $0.transactionID == id })) == 0 else { return }
        context.insert(TransactionReviewRecord(transactionID: id, status: "confirmed", confirmedMeaning: meaning,
            userNote: note.trimmingCharacters(in: .whitespacesAndNewlines), sourceKindRawValue: transaction.kindRawValue,
            sourceCategoryID: transaction.categoryID, sourceUpdatedAt: transaction.updatedAt))
        try context.save()
    }

    static func skip(transaction: SumiTransaction, note: String, context: ModelContext) throws {
        let id = transaction.id
        guard try context.fetchCount(FetchDescriptor<TransactionReviewRecord>(predicate: #Predicate { $0.transactionID == id })) == 0 else { return }
        context.insert(TransactionReviewRecord(transactionID: id, status: "skipped", confirmedMeaning: nil,
            userNote: note.trimmingCharacters(in: .whitespacesAndNewlines), sourceKindRawValue: transaction.kindRawValue,
            sourceCategoryID: transaction.categoryID, sourceUpdatedAt: transaction.updatedAt))
        try context.save()
    }
}

struct HistoryReviewView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query private var categories: [LedgerCategory]
    @State private var batch: [SumiTransaction] = []
    @State private var index = 0
    @State private var meaning = HistoryReviewMeaning.unclear
    @State private var note = ""
    @State private var errorMessage: String?

    private var transaction: SumiTransaction? { batch.indices.contains(index) ? batch[index] : nil }

    var body: some View {
        Form {
            if let transaction {
                Section("本批 \(index + 1) / \(batch.count)") {
                    LabeledContent("日期", value: transaction.occurredAt.formatted(date: .numeric, time: .shortened))
                    LabeledContent("金额", value: money(transaction.amountMinor, transaction.currencyCode))
                    LabeledContent("账户", value: accounts.first { $0.id == transaction.accountID }?.name ?? "未知账户")
                    LabeledContent("商户 / 对方", value: transaction.counterparty.isEmpty ? "未提供" : transaction.counterparty)
                    LabeledContent("来源类型", value: transaction.kind.title)
                    LabeledContent("当前分类", value: categories.first { $0.id == transaction.categoryID }?.name ?? "未分类")
                    if let source = transaction.sourceFingerprint, !source.isEmpty {
                        LabeledContent("来源", value: source)
                    }
                }
                Section("本人核实") {
                    Picker("这笔实际是", selection: $meaning) {
                        ForEach(HistoryReviewMeaning.allCases) { Text($0.title).tag($0) }
                    }
                    TextField("用大白话补充：例如替朋友垫付、公司报销", text: $note, axis: .vertical)
                }
                Section {
                    Label("这里只保存核实状态和备注，不会仅因“确认”就改金额、账户、资金方向或原始分类。", systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("确认并看下一笔") { confirm() }.buttonStyle(.borderedProminent)
                    Button("暂时跳过") { skip() }
                }
            } else {
                ContentUnavailableView("当前没有待核实流水", systemImage: "checkmark.circle",
                                       description: Text("已核实或跳过的记录保留审核轨迹。以后可继续导入新流水再核实。"))
            }
        }
        .navigationTitle("历史交易核实")
        .sumiInlineNavigationTitle()
        .task { load() }
        .alert("无法保存", isPresented: .constant(errorMessage != nil)) { Button("好") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private func confirm() {
        guard let transaction else { return }
        do { try HistoryReviewService.save(transaction: transaction, meaning: meaning, note: note, context: context); advance() }
        catch { errorMessage = error.localizedDescription }
    }
    private func skip() {
        guard let transaction else { return }
        do { try HistoryReviewService.skip(transaction: transaction, note: note, context: context); advance() }
        catch { errorMessage = error.localizedDescription }
    }
    private func advance() {
        meaning = .unclear; note = ""
        if index + 1 < batch.count { index += 1 } else { load() }
    }
    private func load() {
        do { batch = try HistoryReviewService.nextBatch(context: context); index = 0 }
        catch { errorMessage = error.localizedDescription }
    }
    private func money(_ minor: Int64, _ currency: String) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: currency))
    }
}

private extension View {
    @ViewBuilder func sumiInlineNavigationTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

