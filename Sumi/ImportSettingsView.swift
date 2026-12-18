import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 更多 → 导入设置: the account mappings and 不计收支 choices Sumi remembers
/// per import source, the import history, and export/import of those
/// settings as a JSON file.
struct ImportSettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ImportAccountMapping.sourceMethodKey) private var mappings: [ImportAccountMapping]
    @Query(sort: \ImportTransferMapping.sourceTypeKey) private var choices: [ImportTransferMapping]
    @Query(sort: \ImportBatch.importedAt, order: .reverse) private var batches: [ImportBatch]
    @Query(sort: \Account.name) private var allAccounts: [Account]
    @Query(sort: \Ledger.name) private var allLedgers: [Ledger]
    @State private var exportDocument: ImportSettingsDocument?
    @State private var showsExporter = false
    @State private var showsImporter = false
    @State private var message: String?

    private var accounts: [Account] { allAccounts.filter { !$0.isArchived } }
    private var ledgers: [Ledger] { allLedgers.filter { !$0.isArchived } }

    private var sourceIDs: [String] {
        Set(mappings.map(\.sourceID) + choices.map(\.sourceID))
            .sorted { ImportSettingsService.sourceName($0).localizedStandardCompare(ImportSettingsService.sourceName($1)) == .orderedAscending }
    }

    var body: some View {
        List {
            if sourceIDs.isEmpty {
                Section {
                    Text("还没有保存的导入设置。第一次导入某个来源的账单时，你选的账本、账户对应和不计收支的处理方式会保存在这里，下次自动套用。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(sourceIDs, id: \.self) { sourceID in
                sourceSection(sourceID)
            }
            Section {
                Button { exportSettings() } label: { Label("导出导入设置", systemImage: "square.and.arrow.up") }
                    .disabled(sourceIDs.isEmpty)
                Button { showsImporter = true } label: { Label("从文件恢复导入设置", systemImage: "square.and.arrow.down") }
            } header: { Text("备份") } footer: {
                Text("只包含账户对应和不计收支的处理方式，不包含任何交易。在另一台设备上按账户、账本和分类的名称对应。")
            }
            Section("导入历史") {
                if batches.isEmpty {
                    Text("还没有导入记录。").foregroundStyle(.secondary)
                }
                ForEach(batches) { batch in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(batch.sourceName).lineLimit(2)
                        Text(Self.batchSummary(batch)).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle("导入设置")
        .fileExporter(isPresented: $showsExporter, document: exportDocument, contentType: .json,
                      defaultFilename: "Sumi-Import-Settings") { result in
            if case .failure(let error) = result { message = "导出失败：\(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let file = try ImportSettingsService.decode(Data(contentsOf: url))
                let outcome = try ImportSettingsService.restore(file, context: context)
                message = Self.restoreMessage(outcome)
            } catch { message = error.localizedDescription }
        }
        .alert("导入设置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
    }

    @ViewBuilder private func sourceSection(_ sourceID: String) -> some View {
        let sourceMappings = mappings.filter { $0.sourceID == sourceID }
        let ledgerRow = sourceMappings.first { $0.methodKey == ImportAccountMapping.ledgerKey }
        let accountRows = sourceMappings.filter { $0.methodKey != ImportAccountMapping.ledgerKey }
        let typeRows = choices.filter { $0.sourceID == sourceID }
        Section(ImportSettingsService.sourceName(sourceID)) {
            if let ledgerRow {
                Picker("导入到账本", selection: Binding(get: { ledgerRow.ledgerID }, set: { ledgerRow.ledgerID = $0; touch(ledgerRow) })) {
                    Text("未选择").tag(UUID?.none)
                    ForEach(ledgers) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            ForEach(accountRows) { row in
                Picker(selection: Binding(get: { row.accountID }, set: { row.accountID = $0; touch(row) })) {
                    Text("未选择").tag(UUID?.none)
                    ForEach(accounts) { Text("\($0.name)（\($0.currencyCode)）").tag(Optional($0.id)) }
                } label: {
                    Label(row.methodKey, systemImage: "creditcard")
                }
            }
            .onDelete { offsets in delete(offsets.map { accountRows[$0] }) }
            ForEach(typeRows) { row in
                NavigationLink {
                    ImportTypeChoiceEditor(choice: row, ledgerID: ledgerRow?.ledgerID)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ImportSettingsService.typeTitle(row.typeKey))
                        Text(routeSummary(row)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in delete(offsets.map { typeRows[$0] }) }
        }
    }

    private func routeSummary(_ row: ImportTransferMapping) -> String {
        let name = { (id: UUID) in allAccounts.first { $0.id == id }?.name ?? "已删除的账户" }
        return row.route.isIncome ? "记为收入 → \(name(row.toAccountID))" : "转账：\(name(row.fromAccountID)) → \(name(row.toAccountID))"
    }

    private func touch(_ row: ImportAccountMapping) {
        row.updatedAt = .now
        save()
    }

    private func delete(_ rows: [any PersistentModel]) {
        rows.forEach { context.delete($0) }
        save()
    }

    private func save() {
        do { try context.save() } catch { message = "保存失败：\(error.localizedDescription)" }
    }

    private func exportSettings() {
        do {
            exportDocument = ImportSettingsDocument(data: try ImportSettingsService.encode(ImportSettingsService.export(context: context)))
            showsExporter = true
        } catch { message = "导出失败：\(error.localizedDescription)" }
    }

    static func batchSummary(_ batch: ImportBatch) -> String {
        var parts = [batch.importedAt.formatted(date: .abbreviated, time: .shortened), "共 \(batch.totalRows.formatted())",
                     "导入 \(batch.acceptedRows.formatted())"]
        if batch.duplicateRows > 0 { parts.append("重复 \(batch.duplicateRows.formatted())") }
        if batch.reviewRows > 0 { parts.append("待复核 \(batch.reviewRows.formatted())") }
        return parts.joined(separator: " · ")
    }

    static func restoreMessage(_ outcome: ImportSettingsRestoreResult) -> String {
        var text = "已恢复 \(outcome.restored) 项导入设置。"
        if !outcome.skipped.isEmpty {
            text += "\n\(outcome.skipped.count) 项在这台设备上找不到对应的账户、账本或分类，已跳过：\n" + outcome.skipped.joined(separator: "\n")
        }
        return text
    }
}

/// Edits how one 不计收支 type is recorded.
private struct ImportTypeChoiceEditor: View {
    @Environment(\.modelContext) private var context
    @Bindable var choice: ImportTransferMapping
    /// The source's target ledger, which decides the income categories offered.
    let ledgerID: UUID?
    @Query(sort: \Account.name) private var allAccounts: [Account]
    @Query(sort: \LedgerCategory.name) private var allCategories: [LedgerCategory]

    private var accounts: [Account] { allAccounts.filter { !$0.isArchived } }
    private var incomeCategories: [LedgerCategory] { ImportSettingsService.incomeCategories(allCategories, ledgerID: ledgerID) }

    var body: some View {
        Form {
            Section {
                Text(ImportSettingsService.typeTitle(choice.typeKey))
                Text(ImportSettingsService.sourceName(choice.sourceID)).foregroundStyle(.secondary)
            }
            Picker("记为", selection: Binding(get: { choice.route.treatment }, set: { update(treatment: $0) })) {
                Text("转账").tag(StatementTransferRoute.Treatment.transfer)
                Text("收入").tag(StatementTransferRoute.Treatment.income)
            }
            .pickerStyle(.segmented)
            if choice.route.isIncome {
                accountPicker("收入账户", selection: Binding(get: { choice.toAccountID }, set: { choice.route = .income(accountID: $0, categoryID: choice.incomeCategoryID); saved() }))
                Picker("收入分类", selection: Binding(get: { choice.incomeCategoryID }, set: { choice.route = .income(accountID: choice.toAccountID, categoryID: $0); saved() })) {
                    Text("默认（\(StatementImportService.defaultIncomeCategoryName)）").tag(UUID?.none)
                    ForEach(incomeCategories) { Text($0.name).tag(Optional($0.id)) }
                }
            } else {
                // A transfer needs two different accounts: each picker leaves
                // out the account chosen on the other side.
                accountPicker("转出账户", excluding: choice.toAccountID, selection: Binding(get: { choice.fromAccountID }, set: { choice.route = StatementTransferRoute(fromAccountID: $0, toAccountID: choice.toAccountID); saved() }))
                accountPicker("转入账户", excluding: choice.fromAccountID, selection: Binding(get: { choice.toAccountID }, set: { choice.route = StatementTransferRoute(fromAccountID: choice.fromAccountID, toAccountID: $0); saved() }))
                if choice.fromAccountID == choice.toAccountID {
                    Text("转出和转入不能是同一个账户，请选择转出账户。").font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("不计收支类型")
    }

    private func accountPicker(_ title: String, excluding excluded: UUID? = nil, selection: Binding<UUID>) -> some View {
        let options = accounts.filter { $0.id != excluded || $0.id == selection.wrappedValue }
        return Picker(title, selection: selection) {
            if !options.contains(where: { $0.id == selection.wrappedValue }) {
                Text("已删除的账户").tag(selection.wrappedValue)
            }
            ForEach(options) { Text("\($0.name)（\($0.currencyCode)）").tag($0.id) }
        }
    }

    private func update(treatment: StatementTransferRoute.Treatment) {
        if treatment == .income {
            choice.route = .income(accountID: choice.toAccountID, categoryID: nil)
        } else {
            // An income route keeps one account; a transfer starts from
            // another one, which the user can then change.
            let from = choice.fromAccountID != choice.toAccountID ? choice.fromAccountID
                : accounts.first { $0.id != choice.toAccountID }?.id ?? choice.fromAccountID
            choice.route = StatementTransferRoute(fromAccountID: from, toAccountID: choice.toAccountID)
        }
        saved()
    }

    private func saved() {
        choice.updatedAt = .now
        try? context.save()
    }
}
