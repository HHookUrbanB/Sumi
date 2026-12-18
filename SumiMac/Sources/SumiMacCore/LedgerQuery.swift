import Foundation

public enum LedgerSortField: String, CaseIterable, Sendable {
    case date, amount, account, category, counterparty

    public var title: String {
        switch self {
        case .date: "日期"
        case .amount: "金额"
        case .account: "账户"
        case .category: "分类"
        case .counterparty: "对方"
        }
    }
}

public struct LedgerFilter: Equatable, Sendable {
    public var search = ""
    public var kinds: Set<DesktopTransactionKind> = []
    public var currencies: Set<String> = []
    public var accounts: Set<String> = []
    public var categories: Set<String> = []
    public var startDate: Date?
    public var endDate: Date?
    public var minimumMinor: Int64?
    public var maximumMinor: Int64?
    public var sortField: LedgerSortField = .date
    public var ascending = false

    public init() {}

    public var isActive: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !kinds.isEmpty || !currencies.isEmpty || !accounts.isEmpty || !categories.isEmpty ||
        startDate != nil || endDate != nil || minimumMinor != nil || maximumMinor != nil
    }
}

public struct CurrencySummary: Identifiable, Equatable, Sendable {
    public var id: String { currencyCode }
    public let currencyCode: String
    public let incomeMinor: Int64
    public let expenseMinor: Int64
    public let netMinor: Int64
    public let count: Int
}

public struct CategorySummary: Identifiable, Equatable, Sendable {
    public var id: String { "\(currencyCode)|\(category)" }
    public let currencyCode: String
    public let category: String
    public let amountMinor: Int64
    public let count: Int
}

public enum LedgerQuery {
    public static func apply(_ filter: LedgerFilter, to source: [DesktopTransaction],
                             calendar: Calendar = .current) -> [DesktopTransaction] {
        let needle = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let endExclusive = filter.endDate.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        let result = source.filter { item in
            if !needle.isEmpty {
                let haystack = [item.counterparty, item.note, item.account, item.category, item.kind.title].joined(separator: " ")
                guard haystack.localizedStandardContains(needle) else { return false }
            }
            if !filter.kinds.isEmpty, !filter.kinds.contains(item.kind) { return false }
            if !filter.currencies.isEmpty, !filter.currencies.contains(item.currencyCode) { return false }
            if !filter.accounts.isEmpty, !filter.accounts.contains(item.account) { return false }
            if !filter.categories.isEmpty, !filter.categories.contains(item.category) { return false }
            if let start = filter.startDate, item.occurredAt < calendar.startOfDay(for: start) { return false }
            if let endExclusive, item.occurredAt >= endExclusive { return false }
            if let minimumMinor = filter.minimumMinor, item.amountMinor < minimumMinor { return false }
            if let maximumMinor = filter.maximumMinor, item.amountMinor > maximumMinor { return false }
            return true
        }
        return result.sorted { lhs, rhs in
            let ordered: Bool
            switch filter.sortField {
            case .date: ordered = lhs.occurredAt < rhs.occurredAt
            case .amount: ordered = lhs.amountMinor < rhs.amountMinor
            case .account: ordered = lhs.account.localizedStandardCompare(rhs.account) == .orderedAscending
            case .category: ordered = lhs.category.localizedStandardCompare(rhs.category) == .orderedAscending
            case .counterparty: ordered = lhs.counterparty.localizedStandardCompare(rhs.counterparty) == .orderedAscending
            }
            if primaryEqual(lhs, rhs, field: filter.sortField) { return lhs.id.uuidString < rhs.id.uuidString }
            return filter.ascending ? ordered : !ordered
        }
    }

    public static func currencySummaries(_ items: [DesktopTransaction]) -> [CurrencySummary] {
        Dictionary(grouping: items, by: \DesktopTransaction.currencyCode).map { currency, rows in
            let income = rows.filter { $0.kind.isPositiveFlow }.reduce(Int64(0)) { $0 + $1.amountMinor }
            let expense = rows.filter { $0.kind == .expense }.reduce(Int64(0)) { $0 + $1.amountMinor }
            return CurrencySummary(currencyCode: currency, incomeMinor: income, expenseMinor: expense,
                                   netMinor: income - expense, count: rows.count)
        }.sorted { $0.currencyCode < $1.currencyCode }
    }

    public static func categorySummaries(_ items: [DesktopTransaction]) -> [CategorySummary] {
        let expenses = items.filter { $0.kind == .expense }
        return Dictionary(grouping: expenses) { "\($0.currencyCode)|\($0.category)" }.map { _, rows in
            CategorySummary(currencyCode: rows[0].currencyCode, category: rows[0].category,
                            amountMinor: rows.reduce(Int64(0)) { $0 + $1.amountMinor }, count: rows.count)
        }.sorted { lhs, rhs in
            lhs.currencyCode == rhs.currencyCode ? lhs.amountMinor > rhs.amountMinor : lhs.currencyCode < rhs.currencyCode
        }
    }

    private static func primaryEqual(_ lhs: DesktopTransaction, _ rhs: DesktopTransaction, field: LedgerSortField) -> Bool {
        switch field {
        case .date: lhs.occurredAt == rhs.occurredAt
        case .amount: lhs.amountMinor == rhs.amountMinor
        case .account: lhs.account == rhs.account
        case .category: lhs.category == rhs.category
        case .counterparty: lhs.counterparty == rhs.counterparty
        }
    }
}
