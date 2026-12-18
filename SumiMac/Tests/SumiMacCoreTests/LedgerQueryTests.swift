import Foundation
import Testing
@testable import SumiMacCore

@Test func combinedFiltersAndReset() {
    let rows = fixtures()
    var filter = LedgerFilter()
    filter.search = "咖啡"
    filter.kinds = [.expense]
    filter.currencies = ["CNY"]
    filter.accounts = ["银行卡"]
    filter.categories = ["餐饮"]
    filter.minimumMinor = 1_000
    filter.maximumMinor = 2_000
    #expect(LedgerQuery.apply(filter, to: rows).map(\.counterparty) == ["咖啡店"])
    filter = LedgerFilter()
    #expect(LedgerQuery.apply(filter, to: rows).count == rows.count)
}

@Test func dateEndIsInclusiveAndSortIsStable() {
    let rows = fixtures()
    var filter = LedgerFilter()
    filter.startDate = date(2025, 1, 2)
    filter.endDate = date(2025, 1, 2)
    filter.sortField = .amount
    filter.ascending = true
    #expect(LedgerQuery.apply(filter, to: rows).map(\.amountMinor) == [1_500, 8_000])
}

@Test func currenciesAreNeverSummedTogether() {
    let summaries = LedgerQuery.currencySummaries(fixtures())
    #expect(summaries.count == 2)
    #expect(summaries.first { $0.currencyCode == "CNY" }?.expenseMinor == 9_500)
    #expect(summaries.first { $0.currencyCode == "USD" }?.incomeMinor == 2_000)
}

@Test func emptyAndLargeDatasets() {
    #expect(LedgerQuery.apply(LedgerFilter(), to: []).isEmpty)
    let many = (0..<20_000).map { index in
        DesktopTransaction(occurredAt: Date(timeIntervalSince1970: TimeInterval(index)), kind: .expense,
                           amountMinor: Int64(index), currencyCode: index.isMultiple(of: 2) ? "CNY" : "HKD",
                           account: "A", category: "测试", counterparty: "商户 \(index)")
    }
    var filter = LedgerFilter(); filter.search = "19999"; filter.sortField = .amount
    #expect(LedgerQuery.apply(filter, to: many).count == 1)
}

private func fixtures() -> [DesktopTransaction] {
    [
        .init(occurredAt: date(2025, 1, 2, 10), kind: .expense, amountMinor: 1_500, currencyCode: "CNY", account: "银行卡", category: "餐饮", counterparty: "咖啡店", note: "订单 100"),
        .init(occurredAt: date(2025, 1, 2, 20), kind: .expense, amountMinor: 8_000, currencyCode: "CNY", account: "现金", category: "交通", counterparty: "出租车"),
        .init(occurredAt: date(2025, 1, 3), kind: .income, amountMinor: 2_000, currencyCode: "USD", account: "外币账户", category: "工资", counterparty: "公司"),
    ]
}

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}
