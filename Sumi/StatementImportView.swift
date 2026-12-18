import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Reads a picked statement file into a read-only preview. Nothing is written
/// to the ledger here.
enum StatementFileReader {
    static func preview(from url: URL, context: ModelContext) throws -> StatementPreview {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let statement = try StatementParserRegistry.parse(data: data)
        return StatementPreviewBuilder.build(statement, fileName: url.lastPathComponent,
                                             existingFingerprints: try StatementImportService.existingFingerprints(in: context))
    }
}

struct StatementImportPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.createdAt) private var ledgers: [Ledger]
    @Query(sort: \Account.sortOrder) private var accounts: [Account]
    @Query private var categories: [LedgerCategory]
    let preview: StatementPreview
    let onFinish: (String) -> Void

    @State private var ledgerID: UUID?
    @State private var accountByMethod: [String: UUID] = [:]
    @State private var typeMode: [String: TypeMode] = [:]
    @State private var transferFrom: [String: UUID] = [:]
    /// Transfer destination, or the receiving account when recorded as income.
    @State private var transferTo: [String: UUID] = [:]
    @State private var incomeCategory: [String: UUID] = [:]

    private enum TypeMode: String, CaseIterable, Identifiable {
        case skip, transfer, income
        var id: String { rawValue }
        var title: String {
            switch self {
            case .skip: "不导入"
            case .transfer: "转账"
            case .income: "收入"
            }
        }
    }
    @State private var applyCategorySuggestions = true
    @State private var confirmsImport = false
    @State private var errorMessage: String?
    @State private var isImporting = false
    @State private var loadedMappings = false
    @AppStorage("statementImportDuplicateWindowDays") private var windowDays = StatementDuplicateMatcher.defaultWindowDays
    @State private var ledgerEntries: [StatementLedgerEntry] = []
    @State private var likelyDuplicates: [Int: StatementDuplicateMatch] = [:]
    /// Likely duplicates the user decided to import anyway.
    @State private var confirmedRowIDs: Set<Int> = []

    private static let listLimit = 200

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("来源", value: preview.sourceName)
                    LabeledContent("文件", value: preview.fileName)
                    LabeledContent("将导入", value: "\(importCount) 笔")
                    if !preview.transferRows.isEmpty {
                        LabeledContent("其中不计收支类型", value: "\(preview.transferRows.filter { routes[$0.transferTypeKey ?? ""] != nil && !excludedRowIDs.contains($0.id) }.count) 笔")
                        LabeledContent("不计收支类型未设置（不导入）", value: "\(unroutedCount) 笔")
                    }
                    LabeledContent("已存在（跳过）", value: "\(preview.duplicateRows.count) 笔")
                    if !likelyDuplicates.isEmpty {
                        LabeledContent("可能重复（默认不导入）", value: "\(likelyDuplicates.count) 笔")
                    }
                    LabeledContent("待人工处理", value: "\(preview.uncertainRows.count) 笔")
                    LabeledContent("关闭或失败（跳过）", value: "\(preview.skippedRows.count) 笔")
                    if !preview.errors.isEmpty { LabeledContent("无法解析", value: "\(preview.errors.count) 行") }
                } header: { Text("预览") } footer: {
                    Text("这里只是预览，确认导入前不会写入账本。重复记录按来源订单号识别，重复导入同一文件不会产生重复交易。")
                }

                if let notice = preview.notice {
                    Section { Label(notice, systemImage: "exclamationmark.triangle").font(.footnote) }
                }

                Section("入账位置") {
                    Picker("目标账本", selection: $ledgerID) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    ForEach(preview.requiredMethodKeys, id: \.self) { key in
                        Picker(key.isEmpty ? "未注明付款方式" : key, selection: binding(for: key)) {
                            Text("请选择账户").tag(UUID?.none)
                            ForEach(accounts(for: key)) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    Toggle("按已有分类给出建议", isOn: $applyCategorySuggestions)
                    Text("每种付款方式选择一次对应账户，选择会保存在本机，下次导入自动带出。只能选择与账单同币种的账户，Sumi 不做汇率换算。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                if !preview.transferTypes.isEmpty {
                    Section {
                        ForEach(preview.transferTypes) { type in transferTypeRow(type) }
                    } header: { Text("转账类型（不计收支）") } footer: {
                        Text("账单标为“不计收支”的记录（余额宝转入转出、信用卡还款、提现、理财收益等）按类型分组。每种类型选择一次：记为转账（选择转出和转入账户，不计入收支），或记为收入（选择入账账户和收入分类，例如每日理财收益）。选择保存在本机，未设置的类型本次不导入。")
                    }
                }

                duplicateSection
                rowSection("将导入 · 收支", rows: preview.incomeExpenseRows.filter { likelyDuplicates[$0.id] == nil })
                rowSection("将导入 · 不计收支类型", rows: preview.transferRows.filter {
                    routes[$0.transferTypeKey ?? ""] != nil && likelyDuplicates[$0.id] == nil
                })
                rowSection("不计收支类型未设置（本次不导入）", rows: preview.transferRows.filter { routes[$0.transferTypeKey ?? ""] == nil })
                rowSection("待人工处理（本次不导入）", rows: preview.uncertainRows)
                rowSection("已存在", rows: preview.duplicateRows)
                rowSection("关闭或失败", rows: preview.skippedRows)
                if !preview.errors.isEmpty {
                    Section("无法解析的行") {
                        ForEach(preview.errors.prefix(Self.listLimit)) { error in
                            Text("第 \(error.line) 行：\(error.message)").font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { confirmsImport = true }.disabled(!canConfirm || isImporting)
                }
            }
            .confirmationDialog("导入 \(importCount) 笔交易？", isPresented: $confirmsImport, titleVisibility: .visible) {
                Button("确认导入") { commit() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("只写入“将导入”中的记录，并记录一个导入批次。已存在、未勾选的可能重复、待人工处理、关闭以及未设置类型的转账不会写入。")
            }
            .alert("无法导入", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好") { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
            .onAppear {
                loadMappings()
                do { ledgerEntries = try StatementDuplicateMatcher.entries(in: context) }
                catch { errorMessage = error.localizedDescription }
                findDuplicates()
            }
            .onChange(of: accountByMethod) { findDuplicates() }
            .onChange(of: routes) { findDuplicates() }
            .onChange(of: windowDays) { findDuplicates() }
        }
    }

    private func findDuplicates() {
        likelyDuplicates = StatementDuplicateMatcher.matches(for: preview, accountByMethod: accountByMethod, transferRoutes: routes,
                                                             entries: ledgerEntries, windowDays: windowDays)
    }

    private var excludedRowIDs: Set<Int> { Set(likelyDuplicates.keys).subtracting(confirmedRowIDs) }

    /// Shown once there is something to compare with, so the window can be
    /// widened even when nothing matches yet.
    @ViewBuilder
    private var duplicateSection: some View {
        let rows = preview.newRows.filter { likelyDuplicates[$0.id] != nil }
        if !ledgerEntries.isEmpty || !rows.isEmpty {
            Section {
                Picker("时间相差", selection: $windowDays) {
                    ForEach(StatementDuplicateMatcher.windowChoices, id: \.self) { Text($0 == 0 ? "同一天" : "\($0) 天以内").tag($0) }
                }
                if !rows.isEmpty {
                    let allConfirmed = rows.allSatisfy { confirmedRowIDs.contains($0.id) }
                    Button(allConfirmed ? "全部不导入" : "全部导入") {
                        if allConfirmed { confirmedRowIDs.subtract(rows.map(\.id)) } else { confirmedRowIDs.formUnion(rows.map(\.id)) }
                    }
                }
                // Every row is listed: each one needs a decision.
                ForEach(rows) { item in
                    Toggle(isOn: Binding(get: { confirmedRowIDs.contains(item.id) },
                                         set: { if $0 { confirmedRowIDs.insert(item.id) } else { confirmedRowIDs.remove(item.id) } })) {
                        StatementPreviewRowView(item: item, suggestion: suggestion(for: item), match: likelyDuplicates[item.id])
                    }
                }
            } header: { Text("可能重复 · \(rows.count)") } footer: {
                Text("账本里已有同一账户、同一方向、同一金额且时间接近的记录，可能来自其他平台的账单，或是自己账户互转的另一边。默认不导入；确定不是同一笔的，打开开关就会导入。已有记录不会被修改或删除。")
            }
        }
    }

    private func accounts(for key: String) -> [Account] {
        let currency = preview.currencyCode(forMethod: key)
        return accounts.filter { !$0.isArchived && $0.currencyCode == currency }
    }

    /// Complete choices only; a half-filled type blocks confirming.
    private var routes: [String: StatementTransferRoute] {
        var result: [String: StatementTransferRoute] = [:]
        let validCategories = Set(incomeCategories.map(\.id))
        for type in preview.transferTypes {
            switch mode(for: type.key) {
            case .skip:
                break
            case .transfer:
                if let from = transferFrom[type.key], let to = transferTo[type.key] {
                    result[type.key] = StatementTransferRoute(fromAccountID: from, toAccountID: to)
                }
            case .income:
                if let account = transferTo[type.key] {
                    let category = incomeCategory[type.key].flatMap { validCategories.contains($0) ? $0 : nil }
                    result[type.key] = .income(accountID: account, categoryID: category)
                }
            }
        }
        return result
    }

    private func mode(for key: String) -> TypeMode { typeMode[key] ?? .skip }

    /// Income categories of the chosen ledger (and shared ones).
    private var incomeCategories: [LedgerCategory] {
        guard let ledgerID else { return [] }
        return categories.filter { !$0.isArchived && $0.kind == .income && ($0.ledgerID == ledgerID || $0.ledgerID == nil) }
            .sorted { $0.name < $1.name }
    }

    private var defaultIncomeCategoryLabel: String {
        let name = StatementImportService.defaultIncomeCategoryName
        guard let ledgerID else { return name }
        return StatementImportService.defaultIncomeCategory(in: categories, ledgerID: ledgerID) == nil
            ? "\(name)（将新建）" : name
    }

    private var unroutedCount: Int { preview.unroutedTransferCount(routes: routes) }
    private var importCount: Int { preview.newRows.count - unroutedCount - excludedRowIDs.count }

    private var hasIncompleteRoute: Bool {
        preview.transferTypes.contains { type in
            let from = transferFrom[type.key], to = transferTo[type.key]
            switch mode(for: type.key) {
            case .skip: return false
            case .transfer: return from == nil || to == nil || from == to
            case .income: return to == nil
            }
        }
    }

    private var canConfirm: Bool {
        ledgerID != nil && importCount > 0 && !hasIncompleteRoute
            && preview.requiredMethodKeys.allSatisfy { accountByMethod[$0] != nil }
    }

    @ViewBuilder
    private func transferTypeRow(_ type: StatementTransferType) -> some View {
        let candidates = accounts.filter { !$0.isArchived && $0.currencyCode == type.currencyCode }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(type.label).font(.subheadline).lineLimit(2)
                Spacer()
                Text("\(type.count) 笔 · \((Decimal(type.totalMinor) / 100).formatted(.currency(code: type.currencyCode)))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Picker("记为", selection: Binding(get: { mode(for: type.key) }, set: { typeMode[type.key] = $0 })) {
                ForEach(TypeMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            switch mode(for: type.key) {
            case .skip:
                EmptyView()
            case .transfer:
                Picker("转出", selection: Binding(get: { transferFrom[type.key] }, set: { transferFrom[type.key] = $0 })) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(candidates) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("转入", selection: Binding(get: { transferTo[type.key] }, set: { transferTo[type.key] = $0 })) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(candidates) { Text($0.name).tag(Optional($0.id)) }
                }
                if let from = transferFrom[type.key], from == transferTo[type.key] {
                    Text("转出和转入不能是同一个账户").font(.caption2).foregroundStyle(.orange)
                } else if transferFrom[type.key] == nil || transferTo[type.key] == nil {
                    Text("请选择转出和转入账户，或改为不导入").font(.caption2).foregroundStyle(.orange)
                }
            case .income:
                Picker("入账账户", selection: Binding(get: { transferTo[type.key] }, set: { transferTo[type.key] = $0 })) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(candidates) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("收入分类", selection: Binding(get: { incomeCategory[type.key] }, set: { incomeCategory[type.key] = $0 })) {
                    Text(defaultIncomeCategoryLabel).tag(UUID?.none)
                    ForEach(incomeCategories.filter { $0.name != StatementImportService.defaultIncomeCategoryName }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                if transferTo[type.key] == nil {
                    Text("请选择入账账户，或改为不导入").font(.caption2).foregroundStyle(.orange)
                }
            }
        }
    }

    private func binding(for key: String) -> Binding<UUID?> {
        Binding(get: { accountByMethod[key] }, set: { accountByMethod[key] = $0 })
    }

    @ViewBuilder
    private func rowSection(_ title: String, rows: [StatementPreviewRow]) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows.prefix(Self.listLimit)) { item in StatementPreviewRowView(item: item, suggestion: suggestion(for: item)) }
                if rows.count > Self.listLimit {
                    Text("另有 \(rows.count - Self.listLimit) 笔未列出").font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("\(title) · \(rows.count)") }
        }
    }

    private func suggestion(for item: StatementPreviewRow) -> String? {
        guard applyCategorySuggestions, item.disposition == .new, let kind = item.kind, let ledgerID else { return nil }
        return StatementCategorySuggester.suggest(sourceCategory: item.row.sourceCategory, kind: kind,
                                                  categories: categories, ledgerID: ledgerID)?.name
    }

    private func loadMappings() {
        guard !loadedMappings else { return }
        loadedMappings = true
        let saved = (try? StatementImportService.savedMappings(sourceID: preview.sourceID, context: context)) ?? (ledgerID: nil, accounts: [:])
        let liveAccounts = Dictionary(uniqueKeysWithValues: accounts.filter { !$0.isArchived }.map { ($0.id, $0.currencyCode) })
        let liveLedgers = Set(ledgers.filter { !$0.isArchived }.map(\.id))
        ledgerID = saved.ledgerID.flatMap { liveLedgers.contains($0) ? $0 : nil }
            ?? (ledgers.filter { !$0.isArchived }.count == 1 ? ledgers.first { !$0.isArchived }?.id : nil)
        accountByMethod = saved.accounts.filter { key, id in
            liveAccounts[id] == preview.currencyCode(forMethod: key)
        }
        let savedRoutes = (try? StatementImportService.savedTransferRoutes(sourceID: preview.sourceID, context: context)) ?? [:]
        for type in preview.transferTypes {
            guard let route = savedRoutes[type.key],
                  route.accountIDs.allSatisfy({ liveAccounts[$0] == type.currencyCode }) else { continue }
            if route.isIncome {
                typeMode[type.key] = .income
                incomeCategory[type.key] = route.incomeCategoryID
            } else {
                typeMode[type.key] = .transfer
                transferFrom[type.key] = route.fromAccountID
            }
            transferTo[type.key] = route.toAccountID
        }
    }

    private func commit() {
        isImporting = true; defer { isImporting = false }
        do {
            let result = try StatementImportService.commit(preview, ledgerID: ledgerID, accountByMethod: accountByMethod,
                                                           transferRoutes: routes, excludedRowIDs: excludedRowIDs,
                                                           applyCategorySuggestions: applyCategorySuggestions, context: context)
            var message = "已导入 \(result.inserted) 笔，跳过已存在 \(result.skippedDuplicates) 笔。"
            if result.likelyDuplicates > 0 { message += "可能重复的 \(result.likelyDuplicates) 笔未导入。" }
            if result.leftForReview > 0 { message += "另有 \(result.leftForReview) 笔待人工处理或未设置转账类型，未写入。" }
            onFinish(message)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct StatementPreviewRowView: View {
    let item: StatementPreviewRow
    let suggestion: String?
    var match: StatementDuplicateMatch? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.row.counterparty.isEmpty ? (item.row.note.isEmpty ? "（无对方）" : item.row.note) : item.row.counterparty)
                    .lineLimit(1)
                Spacer()
                Text(amountText).monospacedDigit()
                    .foregroundStyle(item.row.direction == .inflow ? .green : .primary)
            }
            HStack(spacing: 6) {
                Text(item.row.occurredAt, format: .dateTime.year().month().day().hour().minute())
                if let typeKey = item.transferTypeKey {
                    Text("· \(StatementTransferTypeKey.label(for: typeKey))").lineLimit(1)
                } else if !item.row.paymentMethod.isEmpty { Text("· \(item.row.paymentMethod)").lineLimit(1) }
                if let suggestion { Text("· 建议分类：\(suggestion)") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let match { Text(matchText(match)).font(.caption2).foregroundStyle(.orange) }
            if let reason { Text(reason).font(.caption2).foregroundStyle(.orange) }
        }
    }

    private var amountText: String {
        let sign = item.row.direction == .inflow ? "+" : (item.row.direction == .outflow ? "-" : "")
        return sign + (Decimal(item.row.amountMinor) / 100).formatted(.currency(code: item.row.currencyCode))
    }

    private func matchText(_ match: StatementDuplicateMatch) -> String {
        let time = match.occurredAt.formatted(.dateTime.year().month().day().hour().minute())
        let source = match.sourceID.flatMap { ImportSettingsService.sourceNames[$0] }
        let detail = [time, source, match.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return (match.kind == .otherTransferSide ? "可能是同一笔转账：" : "可能和已有记录重复：") + detail
    }

    private var reason: String? {
        switch item.disposition {
        case .uncertain(let text), .skipped(let text): text
        case .new, .duplicate: nil
        }
    }
}

extension UTType {
    /// Statement exports arrive as .csv (sometimes labelled plain text), .xlsx or .pdf.
    static let statementImportTypes: [UTType] = [.commaSeparatedText, .plainText, .text, .spreadsheet, .pdf]
        + [UTType("org.openxmlformats.spreadsheetml.sheet")].compactMap { $0 }
}
