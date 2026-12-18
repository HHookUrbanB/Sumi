import CryptoKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("privacyLockEnabled") private var privacyLockEnabled = false
    @AppStorage("privacyLockGraceSeconds") private var privacyLockGraceSeconds = 0
    @AppStorage("privacyLockAllowsPasscode") private var privacyLockAllowsPasscode = true
    @StateObject private var privacyLock = AppPrivacyLock()
    @State private var seedError: String?
    @State private var dataRevision = 0
    @State private var yieldDrafts: [YieldConfirmationDraft] = []
    @State private var showsYieldConfirmation = false

    var body: some View {
        TabView {
            DashboardView(dataRevision: dataRevision).tabItem { Label("首页", systemImage: "house.fill") }
            TransactionsView().tabItem { Label("明细", systemImage: "list.bullet.rectangle") }
            AssetsView().tabItem { Label("资产", systemImage: "wallet.bifold.fill") }
            StatisticsView().tabItem { Label("统计", systemImage: "chart.pie.fill") }
            MoreView().tabItem { Label("更多", systemImage: "ellipsis.circle.fill") }
        }
        .tint(SumiPalette.accent)
        .onChange(of: privacyLockEnabled) { _, enabled in
            privacyLock.configure(enabled: enabled)
            if enabled { privacyLock.authenticate(allowsPasscode: privacyLockAllowsPasscode) }
        }
        .onChange(of: scenePhase) { _, phase in
            privacyLock.handleScenePhase(phase, enabled: privacyLockEnabled,
                graceSeconds: privacyLockGraceSeconds, allowsPasscode: privacyLockAllowsPasscode)
        }
        .task {
            privacyLock.becameActive(enabled: privacyLockEnabled, graceSeconds: privacyLockGraceSeconds,
                                     allowsPasscode: privacyLockAllowsPasscode)
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--reset-all-categories") {
                do {
                    try CategoryResetOperation.run(into: modelContext, arguments: arguments)
                    dataRevision += 1
                } catch {
                    seedError = error.localizedDescription
                }
                return
            }
            if arguments.contains("--ui-testing") {
                if arguments.contains("--synthetic-fixture") {
                    do { try SumiSyntheticFixture.insertIfNeeded(into: modelContext); dataRevision += 1 }
                    catch { seedError = error.localizedDescription }
                }
                return
            }
            do { try SeedData.insertDefaultsIfNeeded(into: modelContext) }
            catch { seedError = error.localizedDescription }
            guard seedError == nil else { return }
            yieldDrafts = (try? YieldConfirmationEngine.pendingDrafts(context: modelContext)) ?? []
            showsYieldConfirmation = !yieldDrafts.isEmpty
            dataRevision += 1
        }
        .alert("无法完成准备", isPresented: .constant(seedError != nil)) {
            Button("好") { seedError = nil }
        } message: { Text(seedError ?? "未知错误") }
        .sheet(isPresented: $showsYieldConfirmation) {
            YieldConfirmationView(drafts: yieldDrafts) {
                dataRevision += 1
                showsYieldConfirmation = false
            }
        }
        .overlay {
            if privacyLockEnabled && privacyLock.isPrivacyCovered {
                SnapshotPrivacyView().ignoresSafeArea()
            } else if privacyLockEnabled && !privacyLock.isUnlocked {
                AppLockedView { privacyLock.authenticate(allowsPasscode: privacyLockAllowsPasscode) }
                    .ignoresSafeArea()
            }
        }
    }
}

private struct MoreView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink { ImportView() } label: {
                    Label("导入", systemImage: "tray.and.arrow.down.fill")
                }
                NavigationLink { ImportSettingsView() } label: {
                    Label("导入设置", systemImage: "arrow.triangle.branch")
                }
                NavigationLink { SettingsView() } label: {
                    Label("设置", systemImage: "gearshape.fill")
                }
            }
            .navigationTitle("更多")
        }
    }
}

private enum CategoryResetOperation {
    enum ResetError: LocalizedError {
        case missingPrecondition(String)
        case changedData(expectedTransactions: Int, actualTransactions: Int, expectedCategorized: Int, actualCategorized: Int)
        case changedMapping
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .missingPrecondition(let name):
                "分类重置已停止：缺少参数 \(name)。"
            case let .changedData(expectedTransactions, actualTransactions, expectedCategorized, actualCategorized):
                "分类重置已停止：账本已变化（交易 \(expectedTransactions)→\(actualTransactions)，已分类 \(expectedCategorized)→\(actualCategorized)）。"
            case .changedMapping:
                "分类重置已停止：备份后交易与分类的对应关系已变化。"
            case .verificationFailed:
                "分类重置已回滚：校验未通过。"
            }
        }
    }

    private static let receiptKey = "sumi.categoryReset.v1"

    @MainActor
    static func run(into context: ModelContext, arguments: [String]) throws {
        let expectedTransactions = try requiredInteger(after: "--expected-transaction-count", in: arguments)
        let expectedCategorized = try requiredInteger(after: "--expected-categorized-count", in: arguments)
        let expectedMappingHash = try requiredValue(after: "--expected-category-map-sha256", in: arguments).lowercased()
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>())
        let actualCategorized = transactions.lazy.filter { $0.categoryID != nil }.count
        if transactions.count == expectedTransactions, actualCategorized == 0 {
            UserDefaults.standard.set(expectedMappingHash, forKey: receiptKey)
            return
        }
        guard transactions.count == expectedTransactions, actualCategorized == expectedCategorized else {
            throw ResetError.changedData(
                expectedTransactions: expectedTransactions,
                actualTransactions: transactions.count,
                expectedCategorized: expectedCategorized,
                actualCategorized: actualCategorized
            )
        }
        guard mappingHash(for: transactions) == expectedMappingHash else {
            throw ResetError.changedMapping
        }

        for transaction in transactions where transaction.categoryID != nil {
            transaction.categoryID = nil
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        guard transactions.allSatisfy({ $0.categoryID == nil }) else {
            context.rollback()
            throw ResetError.verificationFailed
        }
        UserDefaults.standard.set(expectedMappingHash, forKey: receiptKey)
    }

    private static func requiredInteger(after flag: String, in arguments: [String]) throws -> Int {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1),
              let value = Int(arguments[index + 1]) else {
            throw ResetError.missingPrecondition(flag)
        }
        return value
    }

    private static func requiredValue(after flag: String, in arguments: [String]) throws -> String {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            throw ResetError.missingPrecondition(flag)
        }
        return arguments[index + 1]
    }

    private static func mappingHash(for transactions: [SumiTransaction]) -> String {
        let lines = transactions.map {
            "\($0.id.uuidString.lowercased())|\($0.categoryID?.uuidString.lowercased() ?? "-")"
        }.sorted()
        let digest = SHA256.hash(data: Data((lines.joined(separator: "\n") + "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private struct DashboardView: View {
    let dataRevision: Int
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(sort: \Account.name) private var accounts: [Account]
    @Query private var importBatches: [ImportBatch]
    @State private var showsEditor = false
    @State private var expandedGroups: Set<AccountDisplayGroup> = []
    @State private var expandedInstitutions: Set<String> = []
    @State private var incomeByCurrency: [String: Int64] = [:]
    @State private var expenseByCurrency: [String: Int64] = [:]
    @State private var balancesByAccount: [UUID: Int64] = [:]
    @State private var rawBalancesByAccount: [UUID: Int64] = [:]
    @State private var transactionCount = 0
    @State private var selectedDate = Date()
    @State private var weekOffset = 0
    @AppStorage("sumiBackgroundStyle") private var backgroundStyle = "system"

    private var visibleAccounts: [Account] {
        accounts.filter { !$0.isArchived }.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    private var dashboardAccounts: [Account] {
        visibleAccounts
    }
    private var accountGroups: [AccountDisplayGroup] {
        AccountDisplayGroup.allCases.filter { group in dashboardAccounts.contains { group.matches($0) } }
    }
    private var nonCNYFlowCurrencies: [String] {
        Set(incomeByCurrency.keys).union(expenseByCurrency.keys).filter { $0 != "CNY" }.sorted()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    WeekCalendarStrip(selectedDate: $selectedDate, weekOffset: $weekOffset)
                        .onChange(of: selectedDate) { _, _ in loadDashboardSnapshot() }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("当天收支 · \(selectedDate.formatted(.dateTime.month().day()))")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(spacing: 12) {
                                MoneySummaryCard(title: "资金流入", amountMinor: incomeByCurrency["CNY", default: 0], currencyCode: "CNY", color: SumiPalette.mint)
                                MoneySummaryCard(title: "资金流出", amountMinor: expenseByCurrency["CNY", default: 0], currencyCode: "CNY", color: SumiPalette.coral)
                            }
                        } else {
                            HStack(spacing: 12) {
                                MoneySummaryCard(title: "资金流入", amountMinor: incomeByCurrency["CNY", default: 0], currencyCode: "CNY", color: SumiPalette.mint)
                                MoneySummaryCard(title: "资金流出", amountMinor: expenseByCurrency["CNY", default: 0], currencyCode: "CNY", color: SumiPalette.coral)
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)

                    Label(nonCNYFlowCurrencies.isEmpty
                          ? "只汇总所选日期；退款和报销单独保留语义。"
                          : "所选日期还有 \(nonCNYFlowCurrencies.joined(separator: "、")) 流水，请按原币查看；没有可靠汇率时不会跨币种合计。",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    NavigationLink {
                        SettlementRootView()
                    } label: {
                        HStack {
                            Label("AA 与报销", systemImage: "person.2.fill")
                                .font(.headline)
                            Spacer()
                            Text("查看待收").font(.subheadline).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(16)
                        .background(SumiPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settlements-entry")

                    HStack {
                        Text("我的账户").font(.headline)
                        Spacer()
                        Text("\(visibleAccounts.count) 个使用中").font(.subheadline).foregroundStyle(.secondary)
                    }

                    if visibleAccounts.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        VStack(spacing: 14) {
                            ForEach(accountGroups) { group in
                                DisclosureGroup(isExpanded: Binding(
                                    get: { expandedGroups.contains(group) },
                                    set: { isExpanded in if isExpanded { expandedGroups.insert(group) } else { expandedGroups.remove(group) } }
                                )) {
                                    Text(group.subtitle).font(.caption).foregroundStyle(.secondary)
                                    let groupedAccounts = dashboardAccounts.filter { group.matches($0) }
                                    ForEach(AccountInstitutionGroup.bankGroups(for: groupedAccounts, type: group)) { institution in
                                        DisclosureGroup(isExpanded: Binding(
                                            get: { expandedInstitutions.contains(institution.id) },
                                            set: { value in
                                                if value { expandedInstitutions.insert(institution.id) }
                                                else { expandedInstitutions.remove(institution.id) }
                                            }
                                        )) {
                                            ForEach(institution.accounts) { account in
                                                NavigationLink {
                                                    if account.kind == .credit {
                                                        CreditBillingView(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                                    } else {
                                                        AccountTransactionsView(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                                    }
                                                } label: {
                                                    AccountRow(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        } label: {
                                            Label("\(institution.title) · \(institution.accounts.count)", systemImage: institution.icon)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                        }
                                        .padding(.leading, 8)
                                    }
                                    ForEach(AccountInstitutionGroup.directAccounts(for: groupedAccounts, type: group)) { account in
                                        NavigationLink {
                                            if account.kind == .credit {
                                                CreditBillingView(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                            } else {
                                                AccountTransactionsView(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                            }
                                        } label: {
                                            AccountRow(account: account, balanceMinor: balancesByAccount[account.id, default: 0])
                                        }
                                        .buttonStyle(.plain)
                                    }
                                } label: {
                                    Label("\(group.title) · \(dashboardAccounts.filter { group.matches($0) }.count)", systemImage: group.icon)
                                        .font(.headline).foregroundStyle(group.color)
                                }
                                .padding(14)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            }
                        }
                        Label("按账户原币展示，不跨币种直接相加", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                    }

                    Button { showsEditor = true } label: {
                        Label("记一笔", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(SumiPalette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    Text("已安心收好 \(transactionCount) 笔记录 · \(importBatches.count) 次导入")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                .padding()
            }
            .background(dashboardBackground.ignoresSafeArea())
            .navigationTitle("简单记")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsEditor = true } label: { Label("记一笔", systemImage: "plus") }
                        .accessibilityIdentifier("dashboard-add-transaction")
                }
            }
            .sheet(isPresented: $showsEditor) { TransactionEditorView() }
            .task { loadDashboardSnapshot() }
            .onChange(of: dataRevision) { _, _ in loadDashboardSnapshot() }
            .onChange(of: importBatches.count) { _, _ in loadDashboardSnapshot() }
            .onChange(of: showsEditor) { wasPresented, isPresented in
                if wasPresented && !isPresented { loadDashboardSnapshot() }
            }
        }
    }
    private var dashboardBackground: Color {
        switch backgroundStyle { case "lavender": Color(red: 0.96, green: 0.94, blue: 1.0); case "plain": Color(.systemBackground); default: Color(.systemGroupedBackground) }
    }

    private func loadDashboardSnapshot() {
        let transactions = (try? modelContext.fetch(FetchDescriptor<SumiTransaction>())) ?? []
        let calendar = Calendar.current
        var nextIncome: [String: Int64] = [:]
        var nextExpense: [String: Int64] = [:]
        for transaction in transactions {
            guard calendar.isDate(transaction.occurredAt, inSameDayAs: selectedDate) else { continue }
            switch transaction.kind {
            case .income, .refund, .reimbursement, .investmentIncome:
                nextIncome[transaction.currencyCode, default: 0] += transaction.amountMinor
            case .expense:
                nextExpense[transaction.currencyCode, default: 0] += transaction.amountMinor
            case .transfer, .openingBalance, .sharedContribution, .sharedYield:
                break
            }
        }
        var rawBalances = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.historicalOpeningEffectMinor) })
        var postAnchorBalances = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Int64(0)) })
        let cutoffByAccount = Dictionary(uniqueKeysWithValues: accounts.compactMap { account in
            VerifiedBalanceAnchors.effectiveDate(for: account).map { (account.id, $0) }
        })
        for transaction in transactions {
            let sourceEffect = transaction.signedAmountMinor
            rawBalances[transaction.accountID, default: 0] += sourceEffect
            if let cutoff = cutoffByAccount[transaction.accountID], transaction.occurredAt > cutoff {
                postAnchorBalances[transaction.accountID, default: 0] += sourceEffect
            }
            if transaction.kind == .transfer, let destination = transaction.destinationAccountID {
                rawBalances[destination, default: 0] += transaction.destinationTransferAmountMinor
                if let cutoff = cutoffByAccount[destination], transaction.occurredAt > cutoff {
                    postAnchorBalances[destination, default: 0] += transaction.destinationTransferAmountMinor
                }
            }
        }
        var displayedBalances: [UUID: Int64] = [:]
        for account in accounts {
            if let anchor = account.balanceAnchorMinor, cutoffByAccount[account.id] != nil {
                displayedBalances[account.id] = anchor + postAnchorBalances[account.id, default: 0]
            } else {
                displayedBalances[account.id] = rawBalances[account.id, default: 0]
            }
        }
        incomeByCurrency = nextIncome
        expenseByCurrency = nextExpense
        rawBalancesByAccount = rawBalances
        balancesByAccount = displayedBalances
        transactionCount = transactions.count
    }
}

private struct WeekCalendarStrip: View {
    @Binding var selectedDate: Date
    @Binding var weekOffset: Int
    @AppStorage("weekStartsOnMonday") private var weekStartsOnMonday = true
    @AppStorage("compactWeekStrip") private var compactWeekStrip = false
    private var days: [Date] {
        var calendar = Calendar.current
        calendar.firstWeekday = weekStartsOnMonday ? 2 : 1
        let today = calendar.startOfDay(for: .now)
        let base = calendar.date(byAdding: .weekOfYear, value: weekOffset, to: today) ?? today
        let interval = calendar.dateInterval(of: .weekOfYear, for: base)
        let start = interval?.start ?? base
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    var body: some View {
        VStack(spacing: compactWeekStrip ? 5 : 10) {
            HStack {
                Button { weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                Spacer()
                Button("回到今天") { weekOffset = 0; selectedDate = .now }
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button { weekOffset += 1 } label: { Image(systemName: "chevron.right") }
            }
            HStack(spacing: 6) {
                ForEach(days, id: \.self) { day in
                    let selected = Calendar.current.isDate(day, inSameDayAs: selectedDate)
                    Button { selectedDate = day } label: {
                        VStack(spacing: 4) {
                            Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption2)
                            Text(day.formatted(.dateTime.day())).font(.subheadline.monospacedDigit().weight(.semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, compactWeekStrip ? 4 : 8)
                        .background(selected ? SumiPalette.accent : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

private enum SumiPalette {
    static let accent = Color(red: 0.48, green: 0.36, blue: 0.76)
    static let lavender = Color(red: 0.83, green: 0.77, blue: 0.96)
    static let lavenderLight = Color(red: 0.95, green: 0.92, blue: 1.00)
    static let page = Color(red: 0.98, green: 0.97, blue: 1.00)
    static let ink = Color(red: 0.20, green: 0.16, blue: 0.27)
    static let mint = Color(red: 0.25, green: 0.68, blue: 0.56)
    static let coral = Color(red: 0.91, green: 0.43, blue: 0.45)
}

private struct TransactionsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var accounts: [Account]
    @Query private var categories: [LedgerCategory]
    @State private var showsEditor = false
    @State private var searchText = ""
    @State private var searchCriteria = TransactionHistoryCriteria()
    @State private var showsSearchFilters = false
    @State private var visibleTransactions: [SumiTransaction] = []
    @State private var fetchLimit = 100
    @State private var canLoadMore = false
    @State private var pendingDeletion: [SumiTransaction] = []

    var body: some View {
        NavigationStack {
            Group {
                if visibleTransactions.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty && !searchCriteria.isActive ? "还没有交易" : "没有找到符合条件的交易",
                        systemImage: searchText.isEmpty && !searchCriteria.isActive ? "receipt" : "magnifyingglass",
                        description: Text(searchText.isEmpty && !searchCriteria.isActive ? "可以手动记一笔，或等待导入功能完成后导入账单。" : "可以清除关键词或筛选条件后重试。")
                    )
                } else {
                    List {
                        ForEach(visibleTransactions) { transaction in
                            NavigationLink { TransactionDetailView(transaction: transaction, accounts: accounts, categories: categories) } label: {
                                TransactionRow(transaction: transaction, accounts: accounts, categories: categories)
                            }
                        }
                        .onDelete(perform: requestDelete)
                        if canLoadMore {
                            Button("加载更多") { fetchLimit += 100; loadTransactions() }
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle("交易")
            .searchable(text: $searchText, prompt: "商户、商品、备注、订单号或流水号")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showsSearchFilters = true } label: {
                        Label("筛选", systemImage: searchCriteria.isActive
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityHint("按交易类型、日期和金额缩小历史账单范围")
                }
                if !searchText.isEmpty || searchCriteria.isActive {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { searchText = ""; searchCriteria.clear() } label: {
                            Label("清除", systemImage: "xmark.circle")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsEditor = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showsEditor) { TransactionEditorView() }
            .sheet(isPresented: $showsSearchFilters) {
                TransactionHistoryFilterSheet(criteria: $searchCriteria, includesDates: true)
            }
            .onChange(of: showsEditor) { wasPresented, isPresented in
                if wasPresented && !isPresented { loadTransactions() }
            }
            .task { loadTransactions() }
            .task(id: searchText) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                fetchLimit = 100
                loadTransactions()
            }
            .onChange(of: searchCriteria) { _, _ in fetchLimit = 100; loadTransactions() }
            .confirmationDialog(
                pendingDeletion.count == 1 ? "删除这笔交易？" : "删除这 \(pendingDeletion.count) 笔交易？",
                isPresented: Binding(
                    get: { !pendingDeletion.isEmpty },
                    set: { if !$0 { pendingDeletion = [] } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) { confirmDelete() }
                Button("取消", role: .cancel) { pendingDeletion = [] }
            } message: {
                Text("删除后会影响账户余额和统计结果，此操作无法在应用内撤销。")
            }
        }
    }

    private func loadTransactions() {
        let fetched = TransactionHistorySearch.global(context: modelContext, text: searchText,
                                                       criteria: searchCriteria, limit: fetchLimit)
        canLoadMore = fetched.count > fetchLimit
        visibleTransactions = Array(fetched.prefix(fetchLimit))
    }

    private func requestDelete(at offsets: IndexSet) {
        pendingDeletion = offsets.map { visibleTransactions[$0] }
    }

    private func confirmDelete() {
        pendingDeletion.forEach(modelContext.delete)
        try? modelContext.save()
        pendingDeletion = []
        loadTransactions()
    }
}

struct AccountTransactionsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var accounts: [Account]
    @Query private var categories: [LedgerCategory]
    @Query private var importBatches: [ImportBatch]
    @Query private var octopusCardProfiles: [OctopusCardProfile]
    let account: Account
    @State private var balanceMinor: Int64
    @State private var transactions: [SumiTransaction] = []
    @State private var allAccountTransactions: [SumiTransaction] = []
    @State private var limit = 100
    @State private var canLoadMore = false
    @State private var showsEditor = false
    @State private var showsSharedContributionEditor = false
    @State private var showsOctopusReturnEditor = false
    @State private var runningBalanceByTransactionID: [UUID: Int64] = [:]
    @State private var balanceCoverageStart: Date?
    @State private var usesCompleteZeroOpeningHistory = false
    @State private var balanceCoverageExplanation = ""
    @State private var showsBalanceCoverageInfo = false
    @State private var selectedTimeRange: AccountTransactionTimeRange = .all
    @State private var selectedMonth = Date.now
    @State private var customStart = Calendar.autoupdatingCurrent.startOfDay(for: .now)
    @State private var customEnd = Date.now
    @State private var searchText = ""
    @State private var searchCriteria = TransactionHistoryCriteria()
    @State private var showsSearchFilters = false

    private var dayGroups: [AccountTransactionDayGroup] {
        let calendar = Calendar.current
        return Dictionary(grouping: transactions) { calendar.startOfDay(for: $0.occurredAt) }
            .map { day, rows in
                let sorted = rows.sorted(by: Self.reverseStableOrder)
                return AccountTransactionDayGroup(day: day, transactions: sorted,
                    endingBalanceMinor: sorted.compactMap { runningBalanceByTransactionID[$0.id] }.first)
            }
            .sorted { $0.day > $1.day }
    }

    init(account: Account, balanceMinor: Int64) {
        self.account = account
        _balanceMinor = State(initialValue: balanceMinor)
    }

    var body: some View {
        List {
            Section {
                LabeledContent(account.kind == .credit ? VerifiedCreditAccountTerms.balanceLabel(for: balanceMinor, account: account) : "当前余额") {
                    Text(Decimal(account.kind == .credit ? VerifiedCreditAccountTerms.displayedMinor(for: balanceMinor, account: account) : balanceMinor) / 100,
                         format: .currency(code: account.currencyCode))
                        .monospacedDigit().fontWeight(.semibold)
                }
                if SharedWalletIdentity.isSharedWallet(account),
                   transactions.contains(where: { $0.kind == .sharedContribution }) {
                    Label("共同钱包全额余额 · 个人份额未分配", systemImage: "person.2.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if SharedWalletIdentity.isSharedWallet(account) {
                Section("共同钱包") {
                    Button { showsSharedContributionEditor = true } label: {
                        Label("记录对方存入", systemImage: "person.2.badge.plus")
                    }
                    Text("只增加共同钱包的全额余额，不计为本人收入，也不会默认其中 50% 属于你。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let profile = octopusCardProfiles.first(where: { $0.cardAccountID == account.id }) {
                Section("八达通卡片信息") {
                    LabeledContent("可退押金", value: money(profile.refundableDepositMinor))
                    LabeledContent("状态", value: profile.isRefundable ? "使用中 · 可退" : "已退卡")
                    if profile.isRefundable {
                        Button { showsOctopusReturnEditor = true } label: {
                            Label("记录退卡", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                    Text("押金是卡片属性，不计入日常可用资金。记录退卡只写入账本并归档卡片，不会联系八达通、银行或实际转移资金。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("范围", selection: $selectedTimeRange) {
                    ForEach(AccountTransactionTimeRange.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.menu)
                DatePicker("跳至年月", selection: $selectedMonth, displayedComponents: .date)
                if selectedTimeRange == .custom {
                    DatePicker("开始", selection: $customStart, displayedComponents: .date)
                    DatePicker("结束", selection: $customEnd, in: customStart..., displayedComponents: .date)
                }
            } header: {
                HStack {
                    Text("时间")
                    Spacer()
                    Button { showsBalanceCoverageInfo = true } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("余额与时间范围说明")
                    .accessibilityHint("查看逐笔余额的覆盖范围")
                }
            }
            Section("交易明细") {
                if dayGroups.isEmpty {
                    ContentUnavailableView("没有找到符合条件的交易", systemImage: "magnifyingglass",
                                           description: Text("可以清除关键词、金额或类型筛选，或调整上方日期范围。"))
                }
                ForEach(dayGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.day, format: .dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            if let ending = group.endingBalanceMinor {
                                let displayedEnding = account.kind == .credit
                                    ? VerifiedCreditAccountTerms.displayedMinor(for: ending, account: account) : ending
                                Text(money(displayedEnding))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(account.kind == .credit
                                        ? "\(VerifiedCreditAccountTerms.balanceLabel(for: ending, account: account)) \(money(displayedEnding))"
                                        : "日终余额 \(money(ending))")
                            }
                        }
                        Divider()
                        ForEach(group.transactions) { transaction in
                            NavigationLink { TransactionDetailView(transaction: transaction, accounts: accounts, categories: categories) } label: {
                                TransactionRow(transaction: transaction, accounts: accounts, categories: categories,
                                               contextAccountID: account.id,
                                               runningBalanceMinor: runningBalanceByTransactionID[transaction.id],
                                               runningBalanceAccount: account.kind == .credit ? account : nil)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                if canLoadMore { Button("加载更多") { limit += 100; load() }.frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "商户、商品、备注、订单号或流水号")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showsSearchFilters = true } label: {
                    Label("筛选", systemImage: searchCriteria.isActive
                          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityHint("按交易类型和金额筛选此账户；日期沿用页面范围")
            }
            if !searchText.isEmpty || searchCriteria.isActive {
                ToolbarItem(placement: .topBarLeading) {
                    Button { searchText = ""; searchCriteria.clear(keepingDates: true) } label: {
                        Label("清除", systemImage: "xmark.circle")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsEditor = true } label: { Label("记一笔", systemImage: "plus") }
                    .accessibilityIdentifier("account-add-transaction")
            }
        }
        .sheet(isPresented: $showsEditor) { TransactionEditorView(defaultAccountID: account.id) }
        .sheet(isPresented: $showsSearchFilters) {
            TransactionHistoryFilterSheet(criteria: $searchCriteria, includesDates: false)
        }
        .sheet(isPresented: $showsSharedContributionEditor) {
            TransactionEditorView(defaultAccountID: account.id, defaultKind: .sharedContribution)
        }
        .sheet(isPresented: $showsOctopusReturnEditor) {
            if let profile = octopusCardProfiles.first(where: { $0.cardAccountID == account.id }) {
                OctopusCardReturnEditor(card: account, profile: profile, currentBalanceMinor: balanceMinor)
            }
        }
        .alert("余额与时间范围", isPresented: $showsBalanceCoverageInfo) {
            Button("好") { }
        } message: {
            Text("时间筛选只改变可见流水；逐笔余额和日终金额按账户已确认的历史覆盖范围计算。\n\n\(balanceCoverageExplanation)")
        }
        .onChange(of: showsEditor) { wasPresented, isPresented in if wasPresented && !isPresented { load(recalculateBalance: true, refreshAccountHistory: true) } }
        .onChange(of: showsSharedContributionEditor) { wasPresented, isPresented in if wasPresented && !isPresented { load(recalculateBalance: true, refreshAccountHistory: true) } }
        .onChange(of: showsOctopusReturnEditor) { wasPresented, isPresented in if wasPresented && !isPresented { load(recalculateBalance: true, refreshAccountHistory: true) } }
        .onChange(of: selectedTimeRange) { _, _ in limit = 100; load() }
        .onChange(of: customStart) { _, _ in if selectedTimeRange == .custom { limit = 100; load() } }
        .onChange(of: customEnd) { _, _ in if selectedTimeRange == .custom { limit = 100; load() } }
        .onChange(of: selectedMonth) { _, _ in selectedTimeRange = .selectedMonth; limit = 100; load() }
        .onChange(of: searchCriteria) { _, _ in limit = 100; load() }
        .task(id: searchText) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            limit = 100; load()
        }
        .task { load() }
    }

    private func load(recalculateBalance: Bool = false, refreshAccountHistory: Bool = false) {
        let id = account.id
        if refreshAccountHistory || allAccountTransactions.isEmpty {
            let descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.accountID == id || $0.destinationAccountID == id })
            allAccountTransactions = ((try? modelContext.fetch(descriptor)) ?? []).sorted(by: Self.stableOrder)
        }
        let interval = AccountTransactionTimeFilter.interval(range: selectedTimeRange.rawValue,
            selectedMonth: selectedMonth, customStart: customStart, customEnd: customEnd)
        let page = TransactionHistorySearch.account(context: modelContext, accountID: id, text: searchText,
            criteria: searchCriteria, start: interval?.start ?? .distantPast,
            end: interval?.end ?? .distantFuture, limit: limit)
        canLoadMore = page.count > limit
        transactions = Array(page.prefix(limit))
        var nextRunning: [UUID: Int64] = [:]
        let coverage = VerifiedHistoryCoverage.resolve(account: account, importBatches: importBatches,
                                                       transactions: allAccountTransactions)
        usesCompleteZeroOpeningHistory = coverage.isComplete && coverage.openingMinor == 0
        balanceCoverageStart = coverage.start
        balanceCoverageExplanation = coverage.explanation
        let cutoff = coverage.cutoff
        var running = coverage.openingMinor
        for transaction in allAccountTransactions {
            if let cutoff, transaction.occurredAt <= cutoff { continue }
            running += transaction.balanceEffectMinor(for: account.id)
            nextRunning[transaction.id] = running
        }
        runningBalanceByTransactionID = nextRunning
        if recalculateBalance {
            let allTransactions = (try? modelContext.fetch(FetchDescriptor<SumiTransaction>())) ?? []
            let snapshot = VerifiedBalanceAnchors.snapshot(for: account, transactions: allTransactions)
            balanceMinor = snapshot.currentMinor
        }
    }

    private func money(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: account.currencyCode))
    }

    nonisolated private static func stableOrder(_ lhs: SumiTransaction, _ rhs: SumiTransaction) -> Bool {
        if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt < rhs.occurredAt }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    nonisolated private static func reverseStableOrder(_ lhs: SumiTransaction, _ rhs: SumiTransaction) -> Bool {
        stableOrder(rhs, lhs)
    }
}

private struct OctopusCardReturnEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.name) private var accounts: [Account]
    let card: Account
    let profile: OctopusCardProfile
    let currentBalanceMinor: Int64
    @State private var destinationID: UUID?
    @State private var storedValueText: String
    @State private var depositText: String
    @State private var feeText = "0.00"
    @State private var occurredAt = Date.now
    @State private var error: String?
    @State private var confirmsReturn = false

    init(card: Account, profile: OctopusCardProfile, currentBalanceMinor: Int64) {
        self.card = card; self.profile = profile; self.currentBalanceMinor = currentBalanceMinor
        _storedValueText = State(initialValue: Self.decimalText(currentBalanceMinor))
        _depositText = State(initialValue: Self.decimalText(profile.refundableDepositMinor))
    }

    private var destinations: [Account] {
        accounts.filter { !$0.isArchived && $0.currencyCode == "HKD" && $0.kind != .credit &&
            $0.id != card.id && $0.id != profile.legacyDepositAccountID }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("实际退卡结果") {
                    Picker("退款到账账户", selection: $destinationID) {
                        Text("请选择").tag(Optional<UUID>.none)
                        ForEach(destinations) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("储值余额退款", text: $storedValueText).keyboardType(.decimalPad)
                    TextField("押金退款", text: $depositText).keyboardType(.decimalPad)
                    TextField("扣费", text: $feeText).keyboardType(.decimalPad)
                    DatePicker("实际退卡时间", selection: $occurredAt)
                }
                Section("核对") {
                    LabeledContent("账本储值余额", value: money(currentBalanceMinor))
                    LabeledContent("卡片可退押金", value: money(profile.refundableDepositMinor))
                    Text("退款与扣费合计必须完整结清以上两项。保存后卡片归档，押金标记为已退；同一张卡不能重复退卡。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("记录八达通退卡")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("核对并保存") { confirmsReturn = true } }
            }
            .confirmationDialog("确认记录退卡？", isPresented: $confirmsReturn, titleVisibility: .visible) {
                Button("只在账本记录并归档卡片") { save() }
                Button("取消", role: .cancel) { }
            } message: { Text("不会发起真实退款、关闭实体卡或操作银行账户。") }
            .onAppear { if destinationID == nil { destinationID = destinations.first?.id } }
        }
    }

    private func save() {
        guard let destinationID,
              let stored = Self.minor(storedValueText),
              let deposit = Self.minor(depositText),
              let fee = Self.minor(feeText) else {
            error = "请填写有效金额并选择退款账户。"; return
        }
        do {
            _ = try OctopusCardReturnService.recordReturn(cardID: card.id,
                destinationAccountID: destinationID, storedValueRefundMinor: stored,
                depositRefundMinor: deposit, feeMinor: fee, occurredAt: occurredAt, into: context)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
    private func money(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: "HKD"))
    }
    private static func decimalText(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.number.precision(.fractionLength(2)))
    }
    private static func minor(_ text: String) -> Int64? {
        guard let value = Decimal(string: text.replacingOccurrences(of: ",", with: "")), value >= 0 else { return nil }
        return NSDecimalNumber(decimal: value * 100).int64Value
    }
}

private struct AccountTransactionDayGroup: Identifiable {
    let day: Date
    let transactions: [SumiTransaction]
    let endingBalanceMinor: Int64?
    var id: Date { day }
}

private enum AccountTransactionTimeRange: String, CaseIterable, Identifiable {
    case thisMonth, lastMonth, thisYear, all, selectedMonth, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thisMonth: "本月"; case .lastMonth: "上月"; case .thisYear: "今年"
        case .all: "全部"; case .selectedMonth: "所选年月"; case .custom: "自定日期"
        }
    }
    func contains(_ date: Date, selectedMonth: Date, customStart: Date, customEnd: Date) -> Bool {
        AccountTransactionTimeFilter.contains(date, range: rawValue, selectedMonth: selectedMonth,
                                              customStart: customStart, customEnd: customEnd)
    }
}

struct TransactionDetailView: View {
    @Environment(\.modelContext) private var context
    @Query private var ledgers: [Ledger]
    @Query private var adjustments: [LinkedCashAdjustment]
    let transaction: SumiTransaction; let accounts: [Account]; let categories: [LedgerCategory]
    @State private var showsEditor = false
    @State private var showsDuplicateEditor = false
    @State private var showsAdjustmentEditor = false
    @State private var adjustmentError: String?
    var body: some View {
        List {
            Section("金额") {
                LabeledContent(transaction.kind == .transfer ? "转出" : transaction.kind.title, value: (Decimal(transaction.amountMinor) / 100).formatted(.currency(code: transaction.currencyCode)))
                if transaction.kind == .transfer, transaction.destinationCurrencyCode != nil {
                    LabeledContent("转入", value: (Decimal(transaction.destinationTransferAmountMinor) / 100).formatted(.currency(code: transaction.destinationTransferCurrencyCode)))
                    if let destinationOccurredAt = transaction.destinationOccurredAt {
                        LabeledContent("转入记账日", value: destinationOccurredAt.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day()))
                    }
                    Text(exchangeRelationship(for: transaction))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("记录") {
                LabeledContent("时间", value: transaction.occurredAt.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute()))
                LabeledContent("账本", value: ledgers.first { $0.id == transaction.ledgerID }?.name ?? "未知账本")
                    .accessibilityIdentifier("transaction-ledger-\(transaction.ledgerID.uuidString)")
                LabeledContent("账户", value: accounts.first { $0.id == transaction.accountID }?.name ?? "未知账户")
                if let category = categories.first(where: { $0.id == transaction.categoryID }) {
                    LabeledContent("分类", value: category.name)
                        .accessibilityIdentifier("transaction-category-\(category.id.uuidString)")
                }
                if !transaction.counterparty.isEmpty { LabeledContent("对方", value: transaction.counterparty) }
                if !transaction.note.isEmpty { LabeledContent("备注", value: transaction.note) }
            }
            if transaction.kind == .transfer {
                Section("关联手续费与优惠") {
                    ForEach(adjustments.filter { $0.parentTransactionID == transaction.id && !$0.isReversed }) { link in
                        HStack { Text(link.kind.title); Spacer(); Text((Decimal(link.amountMinor) / 100).formatted(.currency(code: link.currencyCode))); Button("撤销", role: .destructive) { do { try LinkedAdjustmentService.reverse(link, context: context) } catch { adjustmentError = error.localizedDescription } } }
                    }
                    Button("记录真实手续费或优惠") { showsAdjustmentEditor = true }
                    Text("每项会建立同币种的独立真实收支腿；不会改写转账本金，也不会把还款本身变成支出。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("交易详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if transaction.kind == .income || transaction.kind == .expense || transaction.kind == .sharedContribution {
                    Button("复制") { showsDuplicateEditor = true }
                }
                Button("编辑") { showsEditor = true }
            }
        }
        .sheet(isPresented: $showsEditor) { TransactionEditorView(transaction: transaction) }
        .sheet(isPresented: $showsDuplicateEditor) { TransactionEditorView(duplicateOf: transaction) }
        .sheet(isPresented: $showsAdjustmentEditor) { LinkedAdjustmentEditorView(parent: transaction) }
        .alert("无法执行", isPresented: .constant(adjustmentError != nil)) { Button("好") { adjustmentError = nil } } message: { Text(adjustmentError ?? "") }
    }

    private func exchangeRelationship(for transaction: SumiTransaction) -> String {
        let rate = Decimal(transaction.destinationTransferAmountMinor) / Decimal(transaction.amountMinor)
        let formatted = rate.formatted(.number.precision(.fractionLength(4...8)))
        return "实际执行价：1 \(transaction.currencyCode) = \(formatted) \(transaction.destinationTransferCurrencyCode)；由两端入账金额固定，不随实时汇率重算。"
    }
}

private struct LinkedAdjustmentEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.name) private var accounts: [Account]
    let parent: SumiTransaction
    @State private var kind = LinkedAdjustmentKind.fee
    @State private var amount = ""
    @State private var accountID: UUID?
    @State private var error: String?
    var body: some View {
        NavigationStack { Form {
            Picker("类型", selection: $kind) { ForEach(LinkedAdjustmentKind.allCases) { Text($0.title).tag($0) } }
            TextField("实际金额", text: $amount).keyboardType(.decimalPad)
            Picker("实际发生账户", selection: $accountID) { Text("请选择").tag(UUID?.none); ForEach(candidates) { Text($0.name).tag(Optional($0.id)) } }
            LabeledContent("币种", value: parent.currencyCode)
            Text("仅允许与原交易同币种；跨币费用请按原币另记，Sumi不会凭汇率造平。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("关联手续费或优惠").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(parsed == nil || selected == nil) } }
        .onAppear { accountID = accountID ?? candidates.first?.id }
        .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") } }
    }
    private var candidates: [Account] { accounts.filter { !$0.isArchived && $0.currencyCode == parent.currencyCode && $0.kind != .credit } }
    private var selected: Account? { candidates.first { $0.id == accountID } }
    private var parsed: Int64? { Decimal(string: amount).map { NSDecimalNumber(decimal: $0 * 100).int64Value }.flatMap { $0 > 0 ? $0 : nil } }
    private func save() { guard let parsed, let selected else { return }; do { _ = try LinkedAdjustmentService.create(parent: parent, kind: kind, amount: parsed, cashAccount: selected, context: context); dismiss() } catch { self.error = error.localizedDescription } }
}

private struct TransactionRow: View {
    @AppStorage("showsDetailedTransactionTime") private var showsDetailedTransactionTime = true
    @AppStorage("hideBillAmounts") private var hideBillAmounts = false
    let transaction: SumiTransaction
    let accounts: [Account]
    let categories: [LedgerCategory]
    let contextAccountID: UUID?
    let runningBalanceMinor: Int64?
    let runningBalanceAccount: Account?

    init(transaction: SumiTransaction, accounts: [Account], categories: [LedgerCategory], contextAccountID: UUID? = nil,
         runningBalanceMinor: Int64? = nil, runningBalanceAccount: Account? = nil) {
        self.transaction = transaction
        self.accounts = accounts
        self.categories = categories
        self.contextAccountID = contextAccountID
        self.runningBalanceMinor = runningBalanceMinor
        self.runningBalanceAccount = runningBalanceAccount
    }

    private var title: String {
        if !transaction.counterparty.isEmpty { return transaction.counterparty }
        if let category = categories.first(where: { $0.id == transaction.categoryID }) { return category.name }
        return transaction.kind.title
    }
    private var accountText: String {
        let source = accounts.first { $0.id == transaction.accountID }?.name ?? "未知账户"
        guard transaction.kind == .transfer,
              let destinationID = transaction.destinationAccountID,
              let destination = accounts.first(where: { $0.id == destinationID })?.name else { return source }
        return "\(source) → \(destination)"
    }
    private var displayedAmountMinor: Int64 {
        guard let contextAccountID else { return transaction.signedAmountMinor }
        return transaction.balanceEffectMinor(for: contextAccountID)
    }
    private var displayedCurrencyCode: String {
        if let contextAccountID,
           transaction.kind == .transfer,
           transaction.destinationAccountID == contextAccountID {
            return transaction.destinationTransferCurrencyCode
        }
        return transaction.currencyCode
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: transaction.kind.systemImage)
                .frame(width: 36, height: 36)
                .background(SumiPalette.lavenderLight, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(SumiPalette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(accountText).font(.caption).foregroundStyle(.secondary)
                if showsDetailedTransactionTime {
                    Text(transaction.occurredAt, format: .dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
                        .font(.caption2).foregroundStyle(.tertiary)
                } else {
                    Text(transaction.occurredAt, format: .dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(hideBillAmounts ? "••••" : (Decimal(displayedAmountMinor) / 100).formatted(.currency(code: displayedCurrencyCode)))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(displayedAmountMinor < 0 ? .red : .green)
                if let runningBalanceMinor {
                    let displayedRunning = runningBalanceAccount.map {
                        VerifiedCreditAccountTerms.displayedMinor(for: runningBalanceMinor, account: $0)
                    } ?? runningBalanceMinor
                    Text((Decimal(displayedRunning) / 100)
                        .formatted(.currency(code: displayedCurrencyCode)))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel(runningBalanceAccount.map {
                            "交易后\(VerifiedCreditAccountTerms.balanceLabel(for: runningBalanceMinor, account: $0)) \((Decimal(displayedRunning) / 100).formatted(.currency(code: displayedCurrencyCode)))"
                        } ?? "交易后余额 \((Decimal(runningBalanceMinor) / 100).formatted(.currency(code: displayedCurrencyCode)))")
                }
            }
        }
        .padding(.vertical, 3)
    }
}

private struct AccountRow: View {
    let account: Account
    let balanceMinor: Int64
    private var isLiability: Bool { account.kind == .credit }
    private var displayedAmountMinor: Int64 { isLiability ? VerifiedCreditAccountTerms.displayedMinor(for: balanceMinor, account: account) : balanceMinor }

    var body: some View {
        HStack(spacing: 12) {
            AccountBrandBadge(account: account)
            VStack(alignment: .leading, spacing: 2) {
                Text(AccountPresentation.displayName(for: account)).font(.subheadline.weight(.medium))
                Text(account.isArchived ? "已归档 · 查看完整历史" :
                    (isLiability ? "\(VerifiedCreditAccountTerms.balanceLabel(for: balanceMinor, account: account)) · \(account.currencyCode)" : "余额 · \(account.currencyCode)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Decimal(displayedAmountMinor) / 100, format: .currency(code: account.currencyCode))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(isLiability ? SumiPalette.coral : .primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

}

struct AccountBrandBadge: View {
    let account: Account

    private var presentation: AccountBrandPresentation {
        AccountBrandPresentation(account: account)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(presentation.color.gradient)
            if let monogram = presentation.monogram {
                Text(monogram)
                    .font(.caption.bold())
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.white)
            } else {
                Image(systemName: presentation.systemImage)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}

private struct AccountBrandPresentation {
    let color: Color
    let monogram: String?
    let systemImage: String

    init(account: Account) {
        let name = account.name.lowercased()
        if name.contains("wechat") || name.contains("mini fund") {
            color = Color(red: 0.03, green: 0.76, blue: 0.38)
            monogram = "微"
            systemImage = "message.fill"
        } else if name.contains("alipay") || name.contains("yu'e bao") || name.contains("yulibao") || name.contains("huabei") {
            color = Color(red: 0.09, green: 0.47, blue: 0.98)
            monogram = "支"
            systemImage = "a.circle.fill"
        } else if name.contains("icbc") {
            color = Color(red: 0.78, green: 0.05, blue: 0.10)
            monogram = "工"
            systemImage = "building.columns.fill"
        } else if name.contains("binance") {
            color = Color(red: 0.95, green: 0.72, blue: 0.10)
            monogram = "BN"
            systemImage = "bitcoinsign.circle.fill"
        } else if name.contains("bitget") {
            color = Color(red: 0.13, green: 0.82, blue: 0.86)
            monogram = "BG"
            systemImage = "bitcoinsign.circle.fill"
        } else if name.contains("digital rmb") {
            color = Color(red: 0.88, green: 0.14, blue: 0.20)
            monogram = "e¥"
            systemImage = "yensign.circle.fill"
        } else {
            color = AccountDisplayGroup.group(for: account).color
            monogram = nil
            if !account.iconSystemName.isEmpty { systemImage = account.iconSystemName; return }
            switch AccountDisplayGroup.group(for: account) {
            case .cashSavings: systemImage = "wallet.bifold.fill"
            case .credit: systemImage = "creditcard.fill"
            case .investment: systemImage = "chart.line.uptrend.xyaxis"
            case .storedValue: systemImage = "wave.3.right.circle.fill"
            }
        }
    }
}

enum AccountDisplayGroup: String, CaseIterable, Identifiable {
    case cashSavings, credit, investment, storedValue
    var id: String { rawValue }
    var title: String {
        switch self { case .cashSavings: "现金储蓄"; case .credit: "信用账户"; case .investment: "理财账户"; case .storedValue: "储值账户" }
    }
    var subtitle: String {
        switch self { case .cashSavings: "现金、银行卡与支付余额"; case .credit: "花呗、白条、月付与信用卡"; case .investment: "基金、理财与投资资产"; case .storedValue: "八达通等充值储值" }
    }
    var icon: String {
        switch self { case .cashSavings: "banknote.fill"; case .credit: "creditcard.fill"; case .investment: "chart.line.uptrend.xyaxis"; case .storedValue: "wave.3.right.circle.fill" }
    }
    var color: Color {
        switch self { case .cashSavings: SumiPalette.accent; case .credit: SumiPalette.coral; case .investment: SumiPalette.mint; case .storedValue: .orange }
    }
    func matches(_ account: Account) -> Bool { Self.group(for: account) == self }
    static func group(for account: Account) -> Self {
        switch account.kind {
        case .credit: .credit
        case .investment: .investment
        case .digitalWallet where isStoredValueName(account.name): .storedValue
        case .other where isStoredValueName(account.name): .storedValue
        default: .cashSavings
        }
    }
    private static func isStoredValueName(_ name: String) -> Bool {
        ["八达通", "Octopus", "交通卡", "储值", "Gift Card"].contains { name.localizedCaseInsensitiveContains($0) }
    }
}

enum AccountPresentation {
    /// Accounts are shown by their user-editable names; card details such as
    /// refundable deposits come from OctopusCardProfile data, not hard-coded IDs.
    static func displayName(for account: Account) -> String { account.name }
}

private struct MoneySummaryCard: View {
    let title: String
    let amountMinor: Int64
    let currencyCode: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Decimal(amountMinor) / 100, format: .currency(code: currencyCode))
                .font(.title3.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct ImportView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ImportBatch.importedAt, order: .reverse) private var batches: [ImportBatch]
    @State private var confirmsCategoryReset = false
    @State private var isResettingCategories = false
    @State private var categoryResetMessage: String?
    @State private var showsFilePicker = false
    @State private var statementPreview: StatementPreview?
    @State private var statementMessage: String?
    @State private var screenshotItems: [PhotosPickerItem] = []
    @State private var isReadingScreenshots = false

    private var categoryResetBatch: ImportBatch? {
        batches.first { $0.sourceName == CategoryAssignmentReset.batchName }
    }

    var body: some View {
        List {
            Section("账单导入") {
                Button { showsFilePicker = true } label: {
                    Label("选择账单文件", systemImage: "doc.badge.plus")
                }
                Text("支持：\(StatementParserRegistry.supportedNames)官方导出的交易明细（CSV、Excel .xlsx 或电子版 PDF）。选择文件后先显示只读预览，确认后才写入账本；重复导入同一文件不会产生重复交易。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let templateURL = try? SumiCSVStatementParser.templateFileURL() {
                    ShareLink(item: templateURL) {
                        Label("获取通用导入模板（CSV）", systemImage: "tablecells")
                    }
                }
                Text("平台导不出账单时（现金、截图、小银行），可以把交易填进通用模板，再像官方账单一样导入。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("截图导入") {
                PhotosPicker(selection: $screenshotItems, maxSelectionCount: ScreenshotImport.maximumImages,
                             matching: .screenshots) {
                    Label(isReadingScreenshots ? "正在识别截图…" : "从交易记录截图导入", systemImage: "photo.on.rectangle")
                }
                .disabled(isReadingScreenshots)
                Text("支持：\(ScreenshotImport.supportedNames)。在手机上识别文字，不联网。可以一次选多张连续滚动的截图，重叠部分只算一次；认不清的记录会放进待人工处理，不会自动猜。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("交易分类") {
                if categoryResetBatch == nil {
                    Button { confirmsCategoryReset = true } label: {
                        Label("取消全部现有交易分类", systemImage: "tag.slash.fill")
                    }.disabled(isResettingCategories)
                    Text("先按交易 UUID 保存原分类快照，再把当前全部账本的交易分类清空。不会删除分类定义，也不会修改金额、账户、日期、来源或标签。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button { restoreCategoryAssignments() } label: {
                        Label("从快照恢复原分类", systemImage: "arrow.uturn.backward.circle.fill")
                    }.disabled(isResettingCategories)
                    Text("不会自动清空后续导入的分类，也不会覆盖当前已有分类。逐笔快照仍保留作审计证据。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !batches.isEmpty {
                Section("导入历史") {
                    ForEach(batches) { batch in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(historyTitle(for: batch), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.primary)
                            Text(batch.importedAt, format: .dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(historySummary(for: batch))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("导入")
        .fileImporter(isPresented: $showsFilePicker, allowedContentTypes: UTType.statementImportTypes) { result in
            switch result {
            case .success(let url):
                do { statementPreview = try StatementFileReader.preview(from: url, context: modelContext) }
                catch { statementMessage = error.localizedDescription }
            case .failure(let error):
                statementMessage = error.localizedDescription
            }
        }
        .onChange(of: screenshotItems) { _, items in
            guard !items.isEmpty else { return }
            readScreenshots(items)
        }
        .sheet(isPresented: Binding(get: { statementPreview != nil }, set: { if !$0 { statementPreview = nil } })) {
            if let statementPreview {
                StatementImportPreviewView(preview: statementPreview) { statementMessage = $0 }
            }
        }
        .alert("账单导入", isPresented: Binding(get: { statementMessage != nil }, set: { if !$0 { statementMessage = nil } })) {
            Button("好") { statementMessage = nil }
        } message: { Text(statementMessage ?? "") }
        .confirmationDialog("取消全部现有交易分类？", isPresented: $confirmsCategoryReset, titleVisibility: .visible) {
            Button("保存快照并取消分类", role: .destructive) { resetCategoryAssignments() }
            Button("取消", role: .cancel) { }
        } message: { Text("范围是当前全部账本中的现有交易。原分类会逐笔备份，可在重新分类前恢复；分类定义和原始凭证不会删除。") }
        .alert("交易分类", isPresented: Binding(
            get: { categoryResetMessage != nil }, set: { if !$0 { categoryResetMessage = nil } }
        )) { Button("好") { categoryResetMessage = nil } } message: { Text(categoryResetMessage ?? "") }
    }

    private func resetCategoryAssignments() {
        guard !isResettingCategories else { return }
        isResettingCategories = true; defer { isResettingCategories = false }
        do {
            if let result = try CategoryAssignmentReset.runIfNeeded(into: modelContext) {
                categoryResetMessage = "完成：已逐笔备份并取消 \(result.cleared.formatted()) 笔交易的分类。金额、账户、日期和来源均未改变。"
            } else { categoryResetMessage = "现有交易分类已经取消，无需重复操作。" }
        } catch { categoryResetMessage = "操作已停止，账本没有保存本次更改。\n\(error.localizedDescription)" }
    }

    private func restoreCategoryAssignments() {
        guard !isResettingCategories else { return }
        isResettingCategories = true; defer { isResettingCategories = false }
        do {
            let count = try CategoryAssignmentReset.restore(into: modelContext)
            categoryResetMessage = count == 0 ? "没有可恢复的分类快照。" : "已从快照恢复 \(count.formatted()) 笔交易的原分类。"
        } catch { categoryResetMessage = "恢复已停止，账本没有保存本次更改。\n\(error.localizedDescription)" }
    }

    /// Loads the picked screenshots, recognises their text off the main
    /// thread and opens the same preview as a statement file.
    private func readScreenshots(_ items: [PhotosPickerItem]) {
        isReadingScreenshots = true
        Task {
            defer {
                isReadingScreenshots = false
                screenshotItems = []
            }
            do {
                var images: [Data] = []
                for item in items {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw ScreenshotImport.ImportError.unreadableImage(images.count + 1)
                    }
                    images.append(data)
                }
                let statement = try await Task.detached(priority: .userInitiated) {
                    try ScreenshotImport.parse(images: images)
                }.value
                statementPreview = StatementPreviewBuilder.build(
                    statement, fileName: "截图 \(images.count) 张",
                    existingFingerprints: try StatementImportService.existingFingerprints(in: modelContext))
            } catch {
                statementMessage = error.localizedDescription
            }
        }
    }

    private func historyTitle(for batch: ImportBatch) -> String {
        switch batch.sourceName {
        case CategoryAssignmentReset.batchName: "全账本交易分类快照与清空"
        default: batch.sourceName
        }
    }

    private func historySummary(for batch: ImportBatch) -> String {
        var parts = ["完成 \(batch.acceptedRows.formatted())"]
        if batch.duplicateRows > 0 { parts.append("跳过 \(batch.duplicateRows.formatted())") }
        if batch.reviewRows > 0 { parts.append("待复核 \(batch.reviewRows.formatted())") }
        return parts.joined(separator: " · ")
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self, ImportBatch.self], inMemory: true)
}
