import Charts
import SwiftUI
import SumiMacCore
import UniformTypeIdentifiers

struct DesktopLedgerView: View {
    @State private var snapshot: DesktopLedgerSnapshot
    @State private var isDemo = true
    @State private var snapshotRevision = UUID()
    @State private var filter = LedgerFilter()
    @State private var selection: Set<UUID> = []
    @State private var section: DesktopSection = .transactions
    @State private var startEnabled = false
    @State private var endEnabled = false
    @State private var startDate = Calendar.current.date(byAdding: .month, value: -3, to: Date())!
    @State private var endDate = Date()
    @State private var minimumText = ""
    @State private var maximumText = ""
    @State private var showsBackupImporter = false
    @State private var importError: String?

    init(snapshot: DesktopLedgerSnapshot) {
        _snapshot = State(initialValue: snapshot)
    }

    private var filtered: [DesktopTransaction] { LedgerQuery.apply(filter, to: snapshot.transactions) }
    private var selected: DesktopTransaction? { selection.first.flatMap { id in snapshot.transactions.first { $0.id == id } } }
    private var accounts: [String] { Array(Set(snapshot.transactions.map(\.account))).sorted() }
    private var currencies: [String] { Array(Set(snapshot.transactions.map(\.currencyCode))).sorted() }
    private var categories: [String] { Array(Set(snapshot.transactions.map(\.category))).sorted() }

    var body: some View {
        NavigationSplitView {
            List(DesktopSection.allCases, selection: $section) { item in
                Label(item.title, systemImage: item.icon).tag(item)
            }
            .navigationTitle("Sumi Mac")
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("隔离测试模式", systemImage: "lock.shield")
                        .font(.caption.bold()).foregroundStyle(.orange)
                    Text("不会连接或同步 iPhone").font(.caption2).foregroundStyle(.secondary)
                }.padding()
            }
        } content: {
            VStack(spacing: 0) {
                DataBoundaryBanner(snapshot: snapshot)
                switch section {
                case .transactions:
                    transactionWorkspace
                case .statistics:
                    statisticsWorkspace
                case .reconciliation:
                    ReconciliationWorkspace(snapshot: snapshot, isDemo: isDemo).id(snapshotRevision)
                }
            }
            .navigationTitle(section.title)
            .searchable(text: $filter.search, placement: .toolbar, prompt: "商户、备注、账户或分类")
            .toolbar {
                ToolbarItemGroup {
                    Menu {
                        Picker("排序字段", selection: $filter.sortField) {
                            ForEach(LedgerSortField.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Toggle("升序", isOn: $filter.ascending)
                    } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
                    Button { resetFilters() } label: { Label("重置筛选", systemImage: "line.3.horizontal.decrease.circle") }
                        .disabled(!filter.isActive)
                    Button { showsBackupImporter = true } label: { Label("打开 Sumi 备份", systemImage: "doc.badge.plus") }
                }
            }
        } detail: {
            TransactionInspector(transaction: selected)
        }
        .onChange(of: startEnabled) { _, enabled in filter.startDate = enabled ? startDate : nil }
        .onChange(of: endEnabled) { _, enabled in filter.endDate = enabled ? endDate : nil }
        .onChange(of: startDate) { _, value in if startEnabled { filter.startDate = value } }
        .onChange(of: endDate) { _, value in if endEnabled { filter.endDate = value } }
        .onChange(of: minimumText) { _, value in filter.minimumMinor = minorValue(value) }
        .onChange(of: maximumText) { _, value in filter.maximumMinor = minorValue(value) }
        .fileImporter(isPresented: $showsBackupImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                snapshot = try SumiBackupReader.loadReadOnly(from: url)
                isDemo = false
                snapshotRevision = UUID()
                resetFilters(); selection.removeAll()
            } catch {
                importError = error.localizedDescription
            }
        }
        .alert("无法打开备份", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("好", role: .cancel) { importError = nil }
        } message: { Text(importError ?? "未知错误") }
    }

    private var transactionWorkspace: some View {
        HSplitView {
            FilterPanel(filter: $filter, accounts: accounts, currencies: currencies, categories: categories,
                        startEnabled: $startEnabled, endEnabled: $endEnabled,
                        startDate: $startDate, endDate: $endDate,
                        minimumText: $minimumText, maximumText: $maximumText)
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 290)
            VStack(spacing: 0) {
                ResultHeader(shown: filtered.count, total: snapshot.transactions.count, summaries: LedgerQuery.currencySummaries(filtered))
                if filtered.isEmpty {
                    ContentUnavailableView("没有符合条件的流水", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("调整组合筛选，或点击工具栏中的“重置筛选”。"))
                } else {
                    Table(filtered, selection: $selection) {
                        TableColumn("日期") { row in Text(row.occurredAt, format: .dateTime.year().month().day().hour().minute()).monospacedDigit() }.width(min: 135, ideal: 155)
                        TableColumn("类型") { row in KindBadge(kind: row.kind) }.width(60)
                        TableColumn("对方") { row in Text(row.counterparty) }.width(min: 110, ideal: 180)
                        TableColumn("分类") { row in Text(row.category).foregroundStyle(.secondary) }.width(min: 80, ideal: 110)
                        TableColumn("账户") { row in Text(row.accountDisplay).foregroundStyle(.secondary) }.width(min: 110, ideal: 170)
                        TableColumn("金额") { row in MoneyText(minor: row.amountMinor, currency: row.currencyCode, kind: row.kind) }.width(min: 105, ideal: 125)
                        TableColumn("备注") { row in Text(row.note).foregroundStyle(.secondary).lineLimit(1) }.width(min: 120, ideal: 220)
                    }
                }
            }
        }
    }

    private var statisticsWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("统计严格按币种分别计算，不进行无汇率依据的合计。")
                    .font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260))], spacing: 12) {
                    ForEach(LedgerQuery.currencySummaries(filtered)) { summary in
                        CurrencySummaryCard(summary: summary)
                    }
                }
                Text("支出分类").font(.title2.bold())
                ForEach(currencies, id: \.self) { currency in
                    let rows = LedgerQuery.categorySummaries(filtered).filter { $0.currencyCode == currency }.prefix(8)
                    if !rows.isEmpty {
                        GroupBox(currency) {
                            Chart(Array(rows)) { row in
                                BarMark(x: .value("金额", Double(row.amountMinor) / 100), y: .value("分类", row.category))
                                    .foregroundStyle(.indigo.gradient)
                            }.frame(height: 220).padding(.top, 8)
                        }
                    }
                }
            }.padding(24)
        }
    }

    private func resetFilters() {
        filter = LedgerFilter(); startEnabled = false; endEnabled = false; minimumText = ""; maximumText = ""
    }

    private func minorValue(_ text: String) -> Int64? {
        guard let decimal = Decimal(string: text), decimal >= 0 else { return nil }
        return NSDecimalNumber(decimal: decimal * 100).int64Value
    }
}

private enum DesktopSection: String, CaseIterable, Identifiable {
    case transactions, reconciliation, statistics
    var id: Self { self }
    var title: String {
        switch self { case .transactions: "流水工作台"; case .reconciliation: "逐日核账"; case .statistics: "筛选统计" }
    }
    var icon: String {
        switch self { case .transactions: "tablecells"; case .reconciliation: "calendar.badge.checkmark"; case .statistics: "chart.bar.xaxis" }
    }
}

private struct DataBoundaryBanner: View {
    let snapshot: DesktopLedgerSnapshot
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.label).font(.callout.bold())
                Text("测试快照日期：\(snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened)) · 不代表手机当前状态 · 不自动同步")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("只读查看").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 4).background(.orange.opacity(0.14), in: Capsule())
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.background.secondary)
    }
}

private struct FilterPanel: View {
    @Binding var filter: LedgerFilter
    let accounts: [String]; let currencies: [String]; let categories: [String]
    @Binding var startEnabled: Bool; @Binding var endEnabled: Bool
    @Binding var startDate: Date; @Binding var endDate: Date
    @Binding var minimumText: String; @Binding var maximumText: String

    var body: some View {
        Form {
            Section("交易类型") { ForEach(DesktopTransactionKind.allCases, id: \.self) { kind in Toggle(kind.title, isOn: setBinding(kind, keyPath: \LedgerFilter.kinds)) } }
            Section("币种") { ForEach(currencies, id: \.self) { value in Toggle(value, isOn: setBinding(value, keyPath: \LedgerFilter.currencies)) } }
            Section("日期范围") {
                Toggle("启用开始日期", isOn: $startEnabled); if startEnabled { DatePicker("开始", selection: $startDate, displayedComponents: .date) }
                Toggle("启用结束日期", isOn: $endEnabled); if endEnabled { DatePicker("结束", selection: $endDate, displayedComponents: .date) }
            }
            Section("金额范围") {
                TextField("最低金额", text: $minimumText).textFieldStyle(.roundedBorder)
                TextField("最高金额", text: $maximumText).textFieldStyle(.roundedBorder)
            }
            Section("账户") { ForEach(accounts, id: \.self) { value in Toggle(value, isOn: setBinding(value, keyPath: \LedgerFilter.accounts)) } }
            Section("分类") { ForEach(categories, id: \.self) { value in Toggle(value, isOn: setBinding(value, keyPath: \LedgerFilter.categories)) } }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }

    private func setBinding<Value: Hashable>(_ value: Value, keyPath: WritableKeyPath<LedgerFilter, Set<Value>>) -> Binding<Bool> {
        Binding(get: { filter[keyPath: keyPath].contains(value) }, set: { enabled in
            if enabled { filter[keyPath: keyPath].insert(value) } else { filter[keyPath: keyPath].remove(value) }
        })
    }
}

private struct ResultHeader: View {
    let shown: Int; let total: Int; let summaries: [CurrencySummary]
    var body: some View {
        HStack(spacing: 16) {
            Text("显示 \(shown.formatted()) / \(total.formatted()) 笔").font(.headline)
            Divider().frame(height: 18)
            ForEach(summaries) { summary in Text("\(summary.currencyCode) 净额 \(money(summary.netMinor, summary.currencyCode))").font(.caption).monospacedDigit() }
            Spacer()
        }.padding(.horizontal, 14).padding(.vertical, 9).background(.bar)
    }
}

private struct TransactionInspector: View {
    let transaction: DesktopTransaction?
    var body: some View {
        if let transaction {
            Form {
                Section("交易详情") {
                    LabeledContent("日期", value: transaction.occurredAt.formatted(date: .complete, time: .shortened))
                    LabeledContent("类型", value: transaction.kind.title)
                    LabeledContent("金额", value: money(transaction.amountMinor, transaction.currencyCode))
                    LabeledContent("对方", value: transaction.counterparty)
                    LabeledContent("分类", value: transaction.category)
                    LabeledContent("账户", value: transaction.account)
                    if let destination = transaction.destinationAccount {
                        LabeledContent("转入账户", value: destination)
                        if let amount = transaction.destinationAmountMinor, let currency = transaction.destinationCurrencyCode {
                            LabeledContent("实际转入", value: money(amount, currency))
                        }
                    }
                    if !transaction.note.isEmpty { LabeledContent("备注", value: transaction.note) }
                }
                Section { Text("首版为只读桌面工作台，不提供批量修改或自动同步。") .font(.caption).foregroundStyle(.secondary) }
            }.formStyle(.grouped).navigationTitle("详情")
        } else {
            ContentUnavailableView("选择一笔流水", systemImage: "sidebar.right", description: Text("详情会显示在这里。"))
        }
    }
}

private struct CurrencySummaryCard: View {
    let summary: CurrencySummary
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(summary.currencyCode).font(.headline); Spacer(); Text("\(summary.count) 笔").foregroundStyle(.secondary) }
                LabeledContent("流入", value: money(summary.incomeMinor, summary.currencyCode)).foregroundStyle(.green)
                LabeledContent("支出", value: money(summary.expenseMinor, summary.currencyCode)).foregroundStyle(.red)
                Divider(); LabeledContent("净额", value: money(summary.netMinor, summary.currencyCode)).font(.headline)
            }.padding(4)
        }
    }
}

private struct KindBadge: View {
    let kind: DesktopTransactionKind
    var body: some View { Text(kind.title).font(.caption.bold()).foregroundStyle(kind == .expense ? .red : .green) }
}

private struct MoneyText: View {
    let minor: Int64; let currency: String; let kind: DesktopTransactionKind
    var body: some View { Text(money(minor, currency)).monospacedDigit().foregroundStyle(kind == .expense ? .red : .primary) }
}

private func money(_ minor: Int64, _ currency: String) -> String {
    (Decimal(minor) / 100).formatted(.currency(code: currency))
}
