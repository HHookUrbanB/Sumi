import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    @Query(sort: \Account.name) private var accounts: [Account]
    @Query(sort: \LedgerCategory.name) private var categories: [LedgerCategory]
    @State private var editor: SettingsEditor?
    @AppStorage("appAppearance") private var appAppearance = AppAppearance.system.rawValue
    @AppStorage("privacyLockEnabled") private var privacyLockEnabled = false
    @AppStorage("privacyLockGraceSeconds") private var privacyLockGraceSeconds = 0
    @AppStorage("privacyLockAllowsPasscode") private var privacyLockAllowsPasscode = true
    @AppStorage("showsDetailedTransactionTime") private var showsDetailedTransactionTime = true
    @AppStorage("weekStartsOnMonday") private var weekStartsOnMonday = true
    @AppStorage("compactWeekStrip") private var compactWeekStrip = false
    @AppStorage("sumiBackgroundStyle") private var backgroundStyle = "system"
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("hideBillAmounts") private var hideBillAmounts = false
    @State private var showsAccounts = false
    @State private var showsArchivedAccounts = false
    @State private var backupDocument: SumiBackupDocument?
    @State private var showsBackupExporter = false
    @State private var showsBackupImporter = false
    @State private var backupMessage: String?
    @State private var reviewAuditDocument: HistoryReviewAuditDocument?
    @State private var showsReviewAuditExporter = false

    var body: some View {
        List {
                Section("外观") { Picker("主题", selection: $appAppearance) { ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) } } }
                Section("显示与操作") {
                    Toggle("显示交易详细时间", isOn: $showsDetailedTransactionTime)
                    Toggle("每周从星期一开始", isOn: $weekStartsOnMonday)
                    Toggle("紧凑周视图", isOn: $compactWeekStrip)
                    Picker("首页背景", selection: $backgroundStyle) {
                        Text("系统").tag("system"); Text("柔和紫").tag("lavender"); Text("纯净").tag("plain")
                    }
                    Toggle("操作触感反馈", isOn: $hapticsEnabled)
                    Toggle("隐藏账单金额", isOn: $hideBillAmounts)
                    Text("隐藏仅作用于交易列表和信用账期详情的金额文字；余额、统计、导出和真实流水完全不变。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("周条仍可前后切换并一键回到今天；没有强制加入占空间的大月历。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("隐私锁") {
                    Toggle("使用 Face ID / Touch ID", isOn: $privacyLockEnabled)
                    if privacyLockEnabled {
                        Picker("离开多久重新验证", selection: $privacyLockGraceSeconds) {
                            Text("立即").tag(0); Text("1 分钟").tag(60); Text("5 分钟").tag(300); Text("15 分钟").tag(900)
                        }
                        Toggle("允许系统密码回退", isOn: $privacyLockAllowsPasscode)
                    }
                    Text("后台预览始终立即模糊；重新验证的时间单独按上方设置计算。Sumi 不读取或保存密码，验证由系统完成。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(ledgers) { ledger in
                        SettingsRow(title: ledger.name, subtitle: ledger.isArchived ? "已归档" : "使用中", icon: "books.vertical.fill") {
                            editor = .ledger(ledger)
                        }
                        NavigationLink {
                            LedgerCategoriesView(ledger: ledger) { editor = $0 }
                        } label: {
                            Label("收支分类 · \(ledgerCategoryCount(for: ledger.id))", systemImage: "tag.fill")
                        }
                        .padding(.leading, 4)
                    }
                    if legacyCategoryCount > 0 {
                        NavigationLink {
                            LedgerCategoriesView(ledger: nil, legacyTitle: "旧版全局") { editor = $0 }
                        } label: {
                            Label("旧版全局分类 · \(legacyCategoryCount)", systemImage: "tag")
                        }
                    }
                    addButton("添加账本", icon: "plus") { editor = .newLedger }
                    NavigationLink { CategoryMergeReviewView() } label: {
                        Label("预览并合并同名重复分类", systemImage: "arrow.triangle.merge")
                    }
                    NavigationLink { CategoryRenameReviewView() } label: {
                        Label("预览英文分类中文化", systemImage: "character.book.closed")
                    }
                } header: {
                    Text("账本管理")
                } footer: {
                    Text("分类按账本分别管理；旧的全局分类继续保留原 ID 和历史关联，不会自动清空或猜测合并。")
                }

                Section {
                    NavigationLink {
                        AccountOrderView()
                    } label: {
                        Label("账户显示顺序", systemImage: "arrow.up.arrow.down")
                    }
                    DisclosureGroup("账户 · \(accounts.filter { !$0.isArchived }.count)", isExpanded: $showsAccounts) {
                        ForEach(accounts.filter { !$0.isArchived }) { account in
                            SettingsRow(title: account.name, subtitle: "\(account.kind.title) · \(account.currencyCode)", icon: "wallet.bifold.fill") { editor = .account(account) }
                        }
                        addButton("添加账户", icon: "plus") { editor = .newAccount }
                    }
                    DisclosureGroup("已归档账户 · \(accounts.filter(\.isArchived).count)", isExpanded: $showsArchivedAccounts) {
                        ForEach(accounts.filter(\.isArchived)) { account in
                            HStack {
                                NavigationLink {
                                    AccountTransactionsView(account: account, balanceMinor: verifiedBalance(for: account))
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(account.name)
                                        Text("查看完整历史").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Button("管理") { editor = .account(account) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section("核实") {
                    NavigationLink { HistoryReviewView() } label: {
                        Label("历史交易核实 · 每批 10 笔", systemImage: "checklist.checked")
                    }
                    Button {
                        do { reviewAuditDocument = try HistoryReviewAuditExporter.document(context: context); showsReviewAuditExporter = true }
                        catch { backupMessage = "审核轨迹导出失败：\(error.localizedDescription)" }
                    } label: { Label("导出审核轨迹", systemImage: "square.and.arrow.up") }
                }
                Section("关系与模板") {
                    NavigationLink { FinanceRelationshipCenterView() } label: {
                        Label("借还、退款报销与通勤", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                    }
                }
                Section("数据安全") {
                    Button {
                        do {
                            backupDocument = try SumiBackupService.makeDocument(context: context)
                            showsBackupExporter = true
                        } catch { backupMessage = "备份创建失败：\(error.localizedDescription)" }
                    } label: { Label("备份到文件或 iCloud Drive", systemImage: "icloud.and.arrow.up") }
                    Button { showsBackupImporter = true } label: { Label("从备份恢复", systemImage: "arrow.clockwise.icloud") }
                    Text("备份包含账户、分类和全部流水。覆盖安装不会清除本地数据；备份用于防止卸载、换机或设备损坏。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("实验功能") {
                    NavigationLink {
                        YieldSettingsView()
                    } label: {
                        Label("每日收益确认", systemImage: "percent")
                    }
                    NavigationLink {
                        AIInsightsView()
                    } label: {
                        Label("AI 账单分析 Beta", systemImage: "sparkles")
                    }
                    Text("本地先精确汇总，再将最少必要的统计数据交给 AI 解释。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
        }
        .navigationTitle("设置")
            .sheet(item: $editor) { editor in
                switch editor {
                case .ledger(let ledger): LedgerEditorView(ledger: ledger)
                case .newLedger: LedgerEditorView()
                case .account(let account): AccountEditorView(account: account)
                case .newAccount: AccountEditorView()
                case .category(let category): CategoryEditorView(category: category, initialKind: category.kind)
                case .newCategory(let kind, let ledgerID): CategoryEditorView(initialKind: kind, initialLedgerID: ledgerID)
                }
            }
            .fileExporter(isPresented: $showsBackupExporter, document: backupDocument, contentType: .json, defaultFilename: "Sumi-Backup") { result in
                if case .failure(let error) = result { backupMessage = "备份保存失败：\(error.localizedDescription)" }
                else { backupMessage = "备份已保存。" }
            }
            .fileImporter(isPresented: $showsBackupImporter, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    let inserted = try SumiBackupService.restore(Data(contentsOf: url), context: context)
                    backupMessage = inserted == 0 ? "备份内容已存在，没有重复写入。" : "已从备份恢复 \(inserted) 项数据。"
                } catch { backupMessage = "恢复失败：\(error.localizedDescription)" }
            }
            .fileExporter(isPresented: $showsReviewAuditExporter, document: reviewAuditDocument,
                          contentType: .json, defaultFilename: "Sumi-Review-Audit") { result in
                if case .failure(let error) = result { backupMessage = "审核轨迹导出失败：\(error.localizedDescription)" }
            }
            .alert("数据备份", isPresented: .constant(backupMessage != nil)) { Button("好") { backupMessage = nil } } message: { Text(backupMessage ?? "") }
    }

    private var legacyCategoryCount: Int {
        categories.filter { $0.ledgerID == nil }.count
    }

    private func ledgerCategoryCount(for ledgerID: UUID) -> Int {
        categories.filter { $0.ledgerID == ledgerID }.count
    }

    private func addButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }
    }

    private func verifiedBalance(for account: Account) -> Int64 {
        let id = account.id
        let descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate {
            $0.accountID == id || $0.destinationAccountID == id
        })
        return VerifiedBalanceAnchors.snapshot(for: account, transactions: (try? context.fetch(descriptor)) ?? []).currentMinor
    }
}

private struct AccountOrderView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]

    private func accounts(in group: SettingsAccountGroup) -> [Account] {
        accounts.filter { !$0.isArchived && group.matches($0) }.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        List {
            ForEach(SettingsAccountGroup.allCases) { group in
                let groupedAccounts = accounts(in: group)
                if !groupedAccounts.isEmpty {
                    Section(group.title) {
                        ForEach(groupedAccounts) { account in
                            Label(account.name, systemImage: "line.3.horizontal")
                        }
                        .onMove { source, destination in
                            var reordered = accounts(in: group)
                            reordered.move(fromOffsets: source, toOffset: destination)
                            for (index, account) in reordered.enumerated() { account.sortOrder = index }
                            try? context.save()
                        }
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("账户排序")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum SettingsAccountGroup: String, CaseIterable, Identifiable {
    case cashSavings, credit, investment, storedValue

    var id: String { rawValue }
    var title: String {
        switch self {
        case .cashSavings: "现金储蓄"
        case .credit: "信用账户"
        case .investment: "理财账户"
        case .storedValue: "储值账户"
        }
    }

    func matches(_ account: Account) -> Bool {
        switch account.kind {
        case .credit: self == .credit
        case .investment: self == .investment
        case .digitalWallet where isStoredValueName(account.name): self == .storedValue
        default: self == .cashSavings
        }
    }

    private func isStoredValueName(_ name: String) -> Bool {
        ["八达通", "Octopus", "交通卡", "储值", "Gift Card"].contains {
            name.localizedCaseInsensitiveContains($0)
        }
    }
}

private enum SettingsEditor: Identifiable {
    case ledger(Ledger), newLedger
    case account(Account), newAccount
    case category(LedgerCategory), newCategory(CategoryKind, ledgerID: UUID?)
    var id: String {
        switch self {
        case .ledger(let item): "ledger-\(item.id)"
        case .newLedger: "new-ledger"
        case .account(let item): "account-\(item.id)"
        case .newAccount: "new-account"
        case .category(let item): "category-\(item.id)"
        case let .newCategory(kind, ledgerID): "new-category-\(kind.rawValue)-\(ledgerID?.uuidString ?? "none")"
        }
    }
}

private struct LedgerCategoriesView: View {
    @Query(sort: \LedgerCategory.name) private var categories: [LedgerCategory]
    let ledger: Ledger?
    let legacyTitle: String
    let selectEditor: (SettingsEditor) -> Void
    @State private var showsExpenseCategories = false
    @State private var showsIncomeCategories = false

    init(ledger: Ledger, selectEditor: @escaping (SettingsEditor) -> Void) {
        self.ledger = ledger
        self.legacyTitle = ledger.name
        self.selectEditor = selectEditor
    }

    init(ledger: Ledger?, legacyTitle: String, selectEditor: @escaping (SettingsEditor) -> Void) {
        self.ledger = ledger
        self.legacyTitle = legacyTitle
        self.selectEditor = selectEditor
    }

    private var scopedCategories: [LedgerCategory] {
        if let ledger {
            return categories.filter { $0.ledgerID == ledger.id }
        }
        return categories.filter { $0.ledgerID == nil }
    }

    private var navigationTitle: String {
        ledger == nil ? legacyTitle : "\(legacyTitle) · 分类"
    }

    var body: some View {
        List {
            DisclosureGroup("支出分类 · \(scopedCategories.filter { $0.kind == .expense }.count)",
                            isExpanded: $showsExpenseCategories) {
                categoryRows(for: .expense)
                Button { selectEditor(.newCategory(.expense, ledgerID: ledger?.id)) } label: {
                    Label("添加支出分类", systemImage: "plus")
                }
            }
            DisclosureGroup("收入分类 · \(scopedCategories.filter { $0.kind == .income }.count)",
                            isExpanded: $showsIncomeCategories) {
                categoryRows(for: .income)
                Button { selectEditor(.newCategory(.income, ledgerID: ledger?.id)) } label: {
                    Label("添加收入分类", systemImage: "plus")
                }
            }
            if ledger != nil {
                Text("新建分类会默认归属此账本，仍可在编辑页调整。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("这些分类没有绑定账本，仅供保留历史关联。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func categoryRows(for kind: CategoryKind) -> some View {
        ForEach(scopedCategories.filter { $0.kind == kind }) { category in
            SettingsRow(
                title: category.name,
                subtitle: category.isArchived ? "已归档" : "使用中",
                icon: kind == .expense ? "arrow.up.right.circle.fill" : "arrow.down.left.circle.fill"
            ) {
                selectEditor(.category(category))
            }
        }
    }
}

private struct SettingsRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.indigo).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

private struct LedgerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let ledger: Ledger?
    @State private var name: String
    @State private var isArchived: Bool

    init(ledger: Ledger? = nil) {
        self.ledger = ledger
        _name = State(initialValue: ledger?.name ?? "")
        _isArchived = State(initialValue: ledger?.isArchived ?? false)
    }

    var body: some View {
        editorForm(title: ledger == nil ? "新建账本" : "编辑账本") {
            Section("账本") { TextField("名称", text: $name) }
            if ledger != nil { Section { Toggle("已归档", isOn: $isArchived) } footer: { Text("归档后不会用于新交易，历史交易不会改变。") } }
        } save: {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { return }
            if let ledger { ledger.name = cleanName; ledger.isArchived = isArchived }
            else { context.insert(Ledger(name: cleanName)) }
            try? context.save(); dismiss()
        }
    }
}

private struct AccountEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let account: Account?
    @State private var name: String
    @State private var kind: AccountKind
    @State private var displayType: AccountDisplayType
    @State private var currencyCode: String
    @State private var isArchived: Bool
    @State private var historicalOpeningText: String
    @State private var historicalOpeningCurrencyCode: String
    @State private var historicalOpeningSource: String
    @State private var includeInAssets: Bool
    @State private var isHiddenFromOverview: Bool
    @State private var iconSystemName: String
    @State private var isSharedWallet: Bool
    @State private var isPrepaidCredit: Bool
    @State private var isHistoryVerifiedComplete: Bool
    @State private var balanceAnchorText: String
    @State private var balanceAnchorDate: Date

    init(account: Account? = nil) {
        self.account = account
        _name = State(initialValue: account?.name ?? "")
        _kind = State(initialValue: account?.kind ?? .bank)
        _displayType = State(initialValue: AccountDisplayType(accountKind: account?.kind ?? .bank, name: account?.name ?? ""))
        _currencyCode = State(initialValue: account?.currencyCode ?? "CNY")
        _isArchived = State(initialValue: account?.isArchived ?? false)
        _historicalOpeningText = State(initialValue: account.map { String(format: "%.2f", Double($0.historicalOpeningMinor) / 100) } ?? "0.00")
        _historicalOpeningCurrencyCode = State(initialValue: account?.historicalOpeningCurrencyCode.isEmpty == false ? account!.historicalOpeningCurrencyCode : (account?.currencyCode ?? "CNY"))
        _historicalOpeningSource = State(initialValue: account?.historicalOpeningSource ?? "")
        _includeInAssets = State(initialValue: account?.includeInAssets ?? true)
        _isHiddenFromOverview = State(initialValue: account?.isHiddenFromOverview ?? false)
        _iconSystemName = State(initialValue: account?.iconSystemName ?? "")
        _isSharedWallet = State(initialValue: account?.isSharedWallet ?? false)
        _isPrepaidCredit = State(initialValue: account?.isPrepaidCredit ?? false)
        _isHistoryVerifiedComplete = State(initialValue: account?.isHistoryVerifiedComplete ?? false)
        _balanceAnchorText = State(initialValue: account?.balanceAnchorMinor.map { String(format: "%.2f", Double($0) / 100) } ?? "")
        _balanceAnchorDate = State(initialValue: account.flatMap { VerifiedBalanceAnchors.effectiveDate(for: $0) } ?? .now)
    }

    var body: some View {
        editorForm(title: account == nil ? "添加账户" : "编辑账户", canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && historicalOpeningMinor != nil && balanceAnchorIsValid) {
            Section("选择账户类型") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(AccountDisplayType.allCases) { type in
                        Button {
                            displayType = type
                            kind = type.defaultKind
                        } label: {
                            VStack(spacing: 7) {
                                Image(systemName: type.icon).font(.title2)
                                Text(type.title).font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .foregroundStyle(displayType == type ? .white : type.color)
                            .background(displayType == type ? type.color : type.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(type.title)
                        .accessibilityAddTraits(displayType == type ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            Section("账户信息") {
                TextField("账户名称", text: $name)
                if displayType == .cashSavings {
                    Picker("具体类型", selection: $kind) {
                        Text("现金").tag(AccountKind.cash)
                        Text("银行卡").tag(AccountKind.bank)
                        Text("支付余额").tag(AccountKind.digitalWallet)
                    }
                }
                Picker("默认币种", selection: $currencyCode) { ForEach(CurrencyOption.supported) { Text("\($0.code) · \($0.name)").tag($0.code) } }
            }
            Section("系统图标") {
                let icons = ["", "wallet.bifold.fill", "banknote.fill", "building.columns.fill", "creditcard.fill", "chart.line.uptrend.xyaxis", "wave.3.right.circle.fill", "yensign.circle.fill", "dollarsign.circle.fill", "bus.fill", "cart.fill"]
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                    ForEach(icons, id: \.self) { icon in
                        Button { iconSystemName = icon } label: {
                            Image(systemName: icon.isEmpty ? displayType.icon : icon).frame(width: 42, height: 42)
                                .background(iconSystemName == icon ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
                Text("使用 Apple 系统图标；留空时继续使用账户类型或已识别平台的默认徽标。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section { Label("余额会按账户原币展示，不会与其他币种直接相加。", systemImage: "info.circle") .font(.footnote).foregroundStyle(.secondary) }
            Section("资产页") {
                Toggle("计入资产与负债汇总", isOn: $includeInAssets)
                Toggle("在资产页隐藏此账户", isOn: $isHiddenFromOverview)
            }
            Section {
                TextField("期初金额", text: $historicalOpeningText)
                    .keyboardType(.decimalPad)
                Picker("币种", selection: $historicalOpeningCurrencyCode) {
                    ForEach(CurrencyOption.supported) { Text("\($0.code) · \($0.name)").tag($0.code) }
                }
                TextField("来源说明", text: $historicalOpeningSource, axis: .vertical)
                    .lineLimit(2...4)
            } header: {
                Text("历史期初")
            } footer: {
                Text("历史期初只加入账户原始余额，不属于收入、支出或现金流，也不会替代当前余额锚点。期初币种必须与账户币种一致。")
            }
            Section {
                TextField("已核对余额（留空表示不设置）", text: $balanceAnchorText)
                    .keyboardType(.numbersAndPunctuation)
                if !balanceAnchorText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DatePicker("核对时间", selection: $balanceAnchorDate)
                }
            } header: {
                Text("余额基准")
            } footer: {
                Text("填写你在银行或平台核对过的余额。之后的流水从这个基准起算，不会生成调整交易。信用账户填写负数表示欠款。")
            }
            Section {
                Toggle("完整历史已核对", isOn: $isHistoryVerifiedComplete)
                Toggle("共同钱包（允许记录对方存入）", isOn: $isSharedWallet)
                if kind == .credit { Toggle("预存型信用卡（正余额为存入资金）", isOn: $isPrepaidCredit) }
            } header: {
                Text("账户属性")
            } footer: {
                Text("完整历史已核对：从历史期初起逐笔显示余额。共同钱包：存入只增加钱包全额余额，不计为本人收入。")
            }
            if account != nil { Section { Toggle("已归档", isOn: $isArchived) } footer: { Text("归档会隐藏账户，但不会删除历史流水。") } }
        } save: {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { return }
            guard let openingMinor = historicalOpeningMinor, historicalOpeningCurrencyCode == currencyCode else { return }
            if let account {
                account.name = cleanName; account.kind = kind; account.currencyCode = currencyCode; account.isArchived = isArchived
                account.historicalOpeningMinor = openingMinor
                account.historicalOpeningCurrencyCode = historicalOpeningCurrencyCode
                account.historicalOpeningSource = historicalOpeningSource.trimmingCharacters(in: .whitespacesAndNewlines)
                account.includeInAssets = includeInAssets; account.isHiddenFromOverview = isHiddenFromOverview
                account.iconSystemName = iconSystemName
                applyAttributes(to: account)
            } else {
                let newAccount = Account(name: cleanName, kind: kind, currencyCode: currencyCode,
                                       historicalOpeningMinor: openingMinor,
                                       historicalOpeningCurrencyCode: historicalOpeningCurrencyCode,
                                       historicalOpeningSource: historicalOpeningSource.trimmingCharacters(in: .whitespacesAndNewlines),
                                       includeInAssets: includeInAssets, isHiddenFromOverview: isHiddenFromOverview,
                                       iconSystemName: iconSystemName)
                context.insert(newAccount)
                applyAttributes(to: newAccount)
            }
            try? context.save(); dismiss()
        }
    }

    private var parsedBalanceAnchorMinor: Int64?? {
        let trimmed = balanceAnchorText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .some(nil) }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return .some(NSDecimalNumber(decimal: value * 100).rounding(accordingToBehavior: nil).int64Value)
    }

    private var balanceAnchorIsValid: Bool { parsedBalanceAnchorMinor != nil }

    private func applyAttributes(to account: Account) {
        account.isSharedWallet = isSharedWallet
        account.isPrepaidCredit = kind == .credit && isPrepaidCredit
        account.isHistoryVerifiedComplete = isHistoryVerifiedComplete
        guard case let .some(anchor) = parsedBalanceAnchorMinor else { return }
        if let anchor {
            let originalDate = VerifiedBalanceAnchors.effectiveDate(for: account)
            if account.balanceAnchorMinor != anchor || originalDate != balanceAnchorDate {
                account.balanceAnchorMinor = anchor
                account.balanceAnchorDate = balanceAnchorDate
                account.balanceAnchorSource = VerifiedBalanceAnchors.userEnteredSource
            }
        } else {
            account.balanceAnchorMinor = nil
            account.balanceAnchorDate = nil
            account.balanceAnchorSource = nil
        }
    }

    private var historicalOpeningMinor: Int64? {
        let normalized = historicalOpeningText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return NSDecimalNumber(decimal: value * 100).rounding(accordingToBehavior: nil).int64Value
    }
}

private enum AccountDisplayType: String, CaseIterable, Identifiable {
    case cashSavings, credit, investment, storedValue
    var id: String { rawValue }
    var title: String { switch self { case .cashSavings: "现金储蓄"; case .credit: "信用"; case .investment: "理财"; case .storedValue: "储值" } }
    var icon: String { switch self { case .cashSavings: "banknote.fill"; case .credit: "creditcard.fill"; case .investment: "chart.line.uptrend.xyaxis"; case .storedValue: "wave.3.right.circle.fill" } }
    var color: Color { switch self { case .cashSavings: .purple; case .credit: .pink; case .investment: .green; case .storedValue: .orange } }
    var defaultKind: AccountKind { switch self { case .cashSavings: .bank; case .credit: .credit; case .investment: .investment; case .storedValue: .digitalWallet } }

    init(accountKind: AccountKind, name: String) {
        switch accountKind {
        case .credit: self = .credit
        case .investment: self = .investment
        case .digitalWallet where ["八达通", "Octopus", "交通卡", "储值"].contains(where: { name.localizedCaseInsensitiveContains($0) }): self = .storedValue
        default: self = .cashSavings
        }
    }
}

private struct CategoryEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    let category: LedgerCategory?
    @State private var name: String
    @State private var kind: CategoryKind
    @State private var isArchived: Bool
    @State private var ledgerID: UUID?

    init(category: LedgerCategory? = nil, initialKind: CategoryKind, initialLedgerID: UUID? = nil) {
        self.category = category
        _name = State(initialValue: category?.name ?? "")
        _kind = State(initialValue: category?.kind ?? initialKind)
        _isArchived = State(initialValue: category?.isArchived ?? false)
        _ledgerID = State(initialValue: category?.ledgerID ?? initialLedgerID)
    }

    var body: some View {
        editorForm(title: category == nil ? "新建分类" : "编辑分类") {
            Section("分类") {
                TextField("名称", text: $name)
                Picker("类型", selection: $kind) {
                    Text("支出").tag(CategoryKind.expense)
                    Text("收入").tag(CategoryKind.income)
                }
                Picker("所属账本", selection: $ledgerID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if category != nil { Section { Toggle("已归档", isOn: $isArchived) } footer: { Text("重命名会同步显示在历史交易中；归档只会对新交易隐藏此分类。") } }
        } save: {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { return }
            guard let ledgerID else { return }
            if let category { category.name = cleanName; category.kind = kind; category.isArchived = isArchived; category.ledgerID = ledgerID }
            else { context.insert(LedgerCategory(name: cleanName, kind: kind, ledgerID: ledgerID)) }
            try? context.save(); dismiss()
        }
    }
}

private func editorForm<Content: View>(title: String, canSave: Bool = true, @ViewBuilder content: () -> Content, save: @escaping () -> Void) -> some View {
    NavigationStack {
        Form { content() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { DismissButton() }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!canSave) }
            }
    }
}

private struct DismissButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("取消") { dismiss() } }
}
