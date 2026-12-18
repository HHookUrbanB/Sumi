import Foundation
import SwiftData
import SwiftUI

struct TransactionHistoryCriteria: Equatable {
    var kindRawValue = ""
    var minimumAmountText = ""
    var maximumAmountText = ""
    var startDate: Date?
    var endDate: Date?

    var minimumMinor: Int64 { Self.minor(minimumAmountText) ?? 0 }
    var maximumMinor: Int64 { Self.minor(maximumAmountText) ?? Int64.max }
    var isActive: Bool {
        !kindRawValue.isEmpty || !minimumAmountText.isEmpty || !maximumAmountText.isEmpty ||
        startDate != nil || endDate != nil
    }

    mutating func clear(keepingDates: Bool = false) {
        kindRawValue = ""; minimumAmountText = ""; maximumAmountText = ""
        if !keepingDates { startDate = nil; endDate = nil }
    }

    static func minor(_ text: String) -> Int64? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !normalized.isEmpty, let value = Decimal(string: normalized), value >= 0 else { return nil }
        return NSDecimalNumber(decimal: value * 100).int64Value
    }
}

@MainActor enum TransactionHistorySearch {
    static func global(context: ModelContext, text: String, criteria: TransactionHistoryCriteria,
                       limit: Int) -> [SumiTransaction] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = criteria.kindRawValue
        let start = criteria.startDate.map { Calendar.autoupdatingCurrent.startOfDay(for: $0) } ?? .distantPast
        let end = criteria.endDate.flatMap { Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1,
            to: Calendar.autoupdatingCurrent.startOfDay(for: $0)) } ?? .distantFuture
        let minimum = criteria.minimumMinor, maximum = criteria.maximumMinor
        if query.isEmpty {
            var descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate {
                $0.occurredAt >= start && $0.occurredAt < end &&
                $0.amountMinor >= minimum && $0.amountMinor <= maximum &&
                (kind.isEmpty || $0.kindRawValue == kind)
            }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)])
            descriptor.fetchLimit = limit + 1
            return (try? context.fetch(descriptor)) ?? []
        }
        let descriptor: FetchDescriptor<SumiTransaction>
        if kind.isEmpty {
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.counterparty.localizedStandardContains(query) || $0.note.localizedStandardContains(query) ||
                ($0.sourceFingerprint?.localizedStandardContains(query) == true) ||
                ($0.destinationSourceFingerprint?.localizedStandardContains(query) == true)
            }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)])
        } else {
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.kindRawValue == kind &&
                ($0.counterparty.localizedStandardContains(query) || $0.note.localizedStandardContains(query) ||
                 ($0.sourceFingerprint?.localizedStandardContains(query) == true) ||
                 ($0.destinationSourceFingerprint?.localizedStandardContains(query) == true))
            }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)])
        }
        return ((try? context.fetch(descriptor)) ?? []).lazy.filter {
            $0.occurredAt >= start && $0.occurredAt < end &&
            $0.amountMinor >= minimum && $0.amountMinor <= maximum
        }.prefix(limit + 1).map { $0 }
    }

    static func account(context: ModelContext, accountID: UUID, text: String,
                        criteria: TransactionHistoryCriteria, start: Date, end: Date,
                        limit: Int) -> [SumiTransaction] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = criteria.kindRawValue
        let minimum = criteria.minimumMinor, maximum = criteria.maximumMinor
        let descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate {
            $0.accountID == accountID || $0.destinationAccountID == accountID
        }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)])
        return ((try? context.fetch(descriptor)) ?? []).lazy.filter {
            $0.occurredAt >= start && $0.occurredAt < end &&
            $0.amountMinor >= minimum && $0.amountMinor <= maximum &&
            (kind.isEmpty || $0.kindRawValue == kind) &&
            matches($0, query: query)
        }.prefix(limit + 1).map { $0 }
    }

    private static func matches(_ transaction: SumiTransaction, query: String) -> Bool {
        query.isEmpty || transaction.counterparty.localizedStandardContains(query) ||
        transaction.note.localizedStandardContains(query) ||
        transaction.sourceFingerprint?.localizedStandardContains(query) == true ||
        transaction.destinationSourceFingerprint?.localizedStandardContains(query) == true
    }
}

struct TransactionHistoryFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var criteria: TransactionHistoryCriteria
    let includesDates: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("交易类型") {
                    Picker("类型", selection: $criteria.kindRawValue) {
                        Text("全部类型").tag("")
                        ForEach(TransactionKind.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                Section("金额范围") {
                    TextField("最低金额", text: $criteria.minimumAmountText)
                    TextField("最高金额", text: $criteria.maximumAmountText)
                }
                if includesDates {
                    Section("日期范围") {
                        OptionalDateRow(title: "开始日期", date: $criteria.startDate)
                        OptionalDateRow(title: "结束日期", date: $criteria.endDate)
                    }
                }
                Section {
                    Label(includesDates
                          ? "关键词与日期、金额、类型会同时生效。输入会稍作停顿后查询，避免每次按键都扫描历史。"
                          : "账户页日期范围沿用页面上的时间选择；关键词、金额和类型会同时生效。",
                          systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("筛选历史账单")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清除") { criteria.clear(keepingDates: !includesDates) }
                        .disabled(!criteria.isActive)
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

private struct OptionalDateRow: View {
    let title: String
    @Binding var date: Date?
    var body: some View {
        if let value = date {
            DatePicker(title, selection: Binding(get: { value }, set: { date = $0 }), displayedComponents: .date)
            Button("取消\(title)") { date = nil }.font(.caption)
        } else {
            Button("设置\(title)") { date = .now }
        }
    }
}
