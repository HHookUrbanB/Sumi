import Charts
import SwiftData
import SwiftUI

struct StatisticsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var categories: [LedgerCategory]
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    @Query(sort: \Account.name) private var accounts: [Account]
    @State private var selectedRange: StatisticsRange = .thirtyDays
    @State private var currencyCode = "CNY"
    @State private var selectedLedgerID: UUID?
    @State private var selectedAccountID: UUID?
    @State private var selectedCategoryID: String?
    @State private var selectedMonth: Date?
    @State private var filteredExpenses: [SumiTransaction] = []
    @State private var isLoading = true

    private var totalMinor: Int64 { filteredExpenses.reduce(0) { $0 + $1.amountMinor } }
    private var largestMinor: Int64 { filteredExpenses.map(\.amountMinor).max() ?? 0 }
    private var activeDayCount: Int {
        Set(filteredExpenses.map { Calendar.current.startOfDay(for: $0.occurredAt) }).count
    }
    private var averageMinor: Int64 { activeDayCount == 0 ? 0 : totalMinor / Int64(activeDayCount) }
    private var categorySlices: [CategorySlice] {
        let grouped = Dictionary(grouping: filteredExpenses, by: { $0.categoryID })
        return grouped.map { categoryID, items in
            CategorySlice(
                categoryID: categoryID,
                name: categories.first { $0.id == categoryID }?.name ?? "未分类",
                amountMinor: items.reduce(0) { $0 + $1.amountMinor }
            )
        }.sorted { $0.amountMinor > $1.amountMinor }
    }
    private var monthlySpending: [MonthlySpending] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredExpenses) {
            calendar.date(from: calendar.dateComponents([.year, .month], from: $0.occurredAt)) ?? $0.occurredAt
        }
        return grouped.map { month, items in
            MonthlySpending(month: month, amountMinor: items.reduce(0) { $0 + $1.amountMinor })
        }.sorted { $0.month < $1.month }
    }
    private var availableCurrencies: [String] {
        CurrencyOption.supported.map(\.code)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    controls
                    Label("当前按 \(currencyCode) 原币统计，不折算或合并其他币种。", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    summaryCards
                    if isLoading {
                        ProgressView("正在读取统计…").frame(minHeight: 300)
                    } else if filteredExpenses.isEmpty {
                        ContentUnavailableView("这段时间没有支出", systemImage: "chart.pie", description: Text("记一笔支出后，这里会显示分类与趋势。"))
                            .frame(minHeight: 300)
                    } else {
                        categoryChart
                        trendChart
                        spendingCalendar
                    }
                }
                .padding()
            }
            .navigationTitle("统计")
            .onAppear { loadExpenses() }
            .onChange(of: selectedRange) {
                selectedCategoryID = nil; selectedMonth = nil; loadExpenses()
            }
            .onChange(of: currencyCode) {
                selectedCategoryID = nil; selectedMonth = nil; loadExpenses()
            }
            .onChange(of: selectedLedgerID) {
                selectedCategoryID = nil; selectedMonth = nil; loadExpenses()
            }
            .onChange(of: selectedAccountID) {
                selectedCategoryID = nil; selectedMonth = nil; loadExpenses()
            }
        }
    }

    private func loadExpenses() {
        isLoading = true
        let expenseKind = TransactionKind.expense.rawValue
        let selectedCurrency = currencyCode
        let descriptor: FetchDescriptor<SumiTransaction>
        if let start = selectedRange.startDate {
            descriptor = FetchDescriptor(
                predicate: #Predicate {
                    $0.kindRawValue == expenseKind && $0.currencyCode == selectedCurrency && $0.occurredAt >= start
                },
                sortBy: [SortDescriptor(\.occurredAt)]
            )
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate {
                    $0.kindRawValue == expenseKind && $0.currencyCode == selectedCurrency
                },
                sortBy: [SortDescriptor(\.occurredAt)]
            )
        }
        filteredExpenses = ((try? modelContext.fetch(descriptor)) ?? []).filter { transaction in
            (selectedLedgerID == nil || transaction.ledgerID == selectedLedgerID) &&
            (selectedAccountID == nil || transaction.accountID == selectedAccountID)
        }
        isLoading = false
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                Picker("时间范围", selection: $selectedRange) {
                    ForEach(StatisticsRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("币种", selection: $currencyCode) {
                    ForEach(availableCurrencies, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("账本", selection: $selectedLedgerID) {
                    Text("全部账本").tag(UUID?.none)
                    ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.menu)
                Picker("账户", selection: $selectedAccountID) {
                    Text("全部账户").tag(UUID?.none)
                    ForEach(accounts.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.menu)
            } else {
                HStack {
                    Picker("时间范围", selection: $selectedRange) {
                        ForEach(StatisticsRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                    Picker("币种", selection: $currencyCode) {
                        ForEach(availableCurrencies, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                HStack {
                    Picker("账本", selection: $selectedLedgerID) {
                        Text("全部账本").tag(UUID?.none)
                        ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                    Picker("账户", selection: $selectedAccountID) {
                        Text("全部账户").tag(UUID?.none)
                        ForEach(accounts.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var summaryCards: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                StatisticCard(title: "总支出", amountMinor: totalMinor, currencyCode: currencyCode)
                StatisticCard(title: "日均", amountMinor: averageMinor, currencyCode: currencyCode)
                StatisticCard(title: "最大单笔", amountMinor: largestMinor, currencyCode: currencyCode)
            }
        } else {
            HStack(spacing: 10) {
                StatisticCard(title: "总支出", amountMinor: totalMinor, currencyCode: currencyCode)
                StatisticCard(title: "日均", amountMinor: averageMinor, currencyCode: currencyCode)
                StatisticCard(title: "最大单笔", amountMinor: largestMinor, currencyCode: currencyCode)
            }
        }
    }

    private var categoryChart: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("分类支出").font(.headline)
            Chart(categorySlices) { slice in
                SectorMark(
                    angle: .value("Amount", slice.amountMinor),
                    innerRadius: .ratio(0.62),
                    angularInset: 2
                )
                .foregroundStyle(by: .value("Category", slice.name))
                .cornerRadius(4)
            }
            .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
            .frame(height: 260)
            if let selected = categorySlices.first(where: { $0.id == selectedCategoryID }) {
                selectionSummary(
                    title: selected.name,
                    amountMinor: selected.amountMinor,
                    detail: totalMinor == 0 ? "0%" : (Double(selected.amountMinor) / Double(totalMinor)).formatted(.percent.precision(.fractionLength(1)))
                )
                NavigationLink {
                        StatisticsTransactionsView(
                            categoryID: selected.categoryID,
                            categoryName: selected.name,
                            currencyCode: currencyCode,
                            startDate: selectedRange.startDate,
                            ledgerID: selectedLedgerID,
                            accountID: selectedAccountID
                        )
                    } label: {
                        Label("查看此分类的交易", systemImage: "list.bullet.rectangle")
                            .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            ForEach(categorySlices.prefix(5)) { slice in
                Button {
                    selectedCategoryID = selectedCategoryID == slice.id ? nil : slice.id
                } label: {
                    HStack {
                        Text(slice.name)
                        Spacer()
                        Text(Decimal(slice.amountMinor) / 100, format: .currency(code: currencyCode)).monospacedDigit()
                        Text(totalMinor == 0 ? "0%" : (Double(slice.amountMinor) / Double(totalMinor)).formatted(.percent.precision(.fractionLength(0))))
                            .foregroundStyle(.secondary).frame(width: 45, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("statistics-category-\(slice.id)")
                .padding(.vertical, 4)
                .background(selectedCategoryID == slice.id ? Color.indigo.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .font(.subheadline)
            }
        }
        .chartCard()
    }

    private var trendChart: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("月度趋势").font(.headline)
            Chart(monthlySpending) { point in
                BarMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", Double(point.amountMinor) / 100)
                )
                .foregroundStyle(.indigo.gradient)
                .cornerRadius(5)
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 220)
            if let selectedMonth, let selected = monthlySpending.first(where: { Calendar.current.isDate($0.month, equalTo: selectedMonth, toGranularity: .month) }) {
                selectionSummary(title: selected.month.formatted(.dateTime.year().month(.wide)), amountMinor: selected.amountMinor, detail: "当月支出")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(monthlySpending) { point in
                        Button(point.month.formatted(.dateTime.year().month(.twoDigits))) {
                            selectedMonth = selectedMonth == point.month ? nil : point.month
                        }
                        .buttonStyle(.bordered)
                        .tint(selectedMonth == point.month ? .indigo : .secondary)
                    }
                }
            }
        }
        .chartCard()
    }

    private func selectionSummary(title: String, amountMinor: Int64, detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.subheadline.bold()); Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Text(Decimal(amountMinor) / 100, format: .currency(code: currencyCode)).font(.headline.monospacedDigit())
            Button { selectedCategoryID = nil; selectedMonth = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(12).background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var spendingCalendar: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("最近 35 天").font(.headline)
            CalendarHeatmap(expenses: filteredExpenses, currencyCode: currencyCode)
        }
        .chartCard()
    }
}

private struct StatisticsTransactionsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var accounts: [Account]
    @Query private var categories: [LedgerCategory]
    let categoryID: UUID?
    let categoryName: String
    let currencyCode: String
    let startDate: Date?
    let ledgerID: UUID?
    let accountID: UUID?
    @State private var transactions: [SumiTransaction] = []

    var body: some View {
        List(transactions) { transaction in
            NavigationLink {
                TransactionDetailView(transaction: transaction, accounts: accounts, categories: categories)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(transaction.counterparty.isEmpty ? categoryName : transaction.counterparty)
                            .font(.headline)
                        Spacer()
                        Text(Decimal(transaction.amountMinor) / 100, format: .currency(code: currencyCode))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    HStack {
                        Text(accounts.first { $0.id == transaction.accountID }?.name ?? "未知账户")
                        Spacer()
                        Text(transaction.occurredAt, format: .dateTime.year().month().day())
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if !transaction.note.isEmpty {
                        Text(transaction.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .overlay {
            if transactions.isEmpty {
                ContentUnavailableView("没有符合条件的交易", systemImage: "list.bullet.rectangle")
            }
        }
        .navigationTitle(categoryName)
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .onAppear { load() }
    }

    private func load() {
        let expenseKind = TransactionKind.expense.rawValue
        let currency = currencyCode
        let descriptor: FetchDescriptor<SumiTransaction>
        if let startDate {
            descriptor = FetchDescriptor(
                predicate: #Predicate {
                    $0.kindRawValue == expenseKind && $0.currencyCode == currency && $0.occurredAt >= startDate
                },
                sortBy: [SortDescriptor(\.occurredAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate { $0.kindRawValue == expenseKind && $0.currencyCode == currency },
                sortBy: [SortDescriptor(\.occurredAt, order: .reverse)]
            )
        }
        transactions = ((try? modelContext.fetch(descriptor)) ?? []).filter { transaction in
            transaction.categoryID == categoryID &&
            (ledgerID == nil || transaction.ledgerID == ledgerID) &&
            (accountID == nil || transaction.accountID == accountID)
        }
    }
}

private enum StatisticsRange: String, CaseIterable, Identifiable {
    case thirtyDays, ninetyDays, oneYear, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thirtyDays: "近 30 天"
        case .ninetyDays: "近 90 天"
        case .oneYear: "近一年"
        case .all: "全部时间"
        }
    }
    var startDate: Date? {
        let days: Int?
        switch self {
        case .thirtyDays: days = -30
        case .ninetyDays: days = -90
        case .oneYear: days = -365
        case .all: days = nil
        }
        return days.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: .now) }
    }
}

private struct CategorySlice: Identifiable {
    let categoryID: UUID?
    let name: String
    let amountMinor: Int64
    var id: String { categoryID?.uuidString ?? "uncategorized" }
}

private struct MonthlySpending: Identifiable {
    let month: Date
    let amountMinor: Int64
    var id: Date { month }
}

private struct StatisticCard: View {
    let title: String
    let amountMinor: Int64
    let currencyCode: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Decimal(amountMinor) / 100, format: .currency(code: currencyCode))
                .font(.subheadline.bold().monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 15))
    }
}

private struct CalendarHeatmap: View {
    let expenses: [SumiTransaction]
    let currencyCode: String
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 7)
    private var days: [Date] {
        let today = Calendar.current.startOfDay(for: .now)
        return (0..<35).compactMap { Calendar.current.date(byAdding: .day, value: $0 - 34, to: today) }
    }
    private var totals: [Date: Int64] {
        Dictionary(grouping: expenses, by: { Calendar.current.startOfDay(for: $0.occurredAt) })
            .mapValues { $0.reduce(0) { $0 + $1.amountMinor } }
    }
    private var maximum: Int64 { max(totals.values.max() ?? 0, 1) }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 5) {
            ForEach(days, id: \.self) { day in
                let amount = totals[day] ?? 0
                RoundedRectangle(cornerRadius: 5)
                    .fill(.indigo.opacity(amount == 0 ? 0.08 : 0.2 + 0.8 * Double(amount) / Double(maximum)))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Text(day.formatted(.dateTime.day()))
                            .font(.caption2).foregroundStyle(amount > maximum / 2 ? .white : .secondary)
                    }
                    .accessibilityLabel("\(day.formatted(date: .abbreviated, time: .omitted)), \((Decimal(amount) / 100).formatted(.currency(code: currencyCode)))")
            }
        }
    }
}

private extension View {
    func chartCard() -> some View {
        self.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}
