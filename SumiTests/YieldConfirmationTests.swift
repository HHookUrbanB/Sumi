import Foundation
import SwiftData
import Testing
@testable import Sumi

@MainActor struct YieldConfirmationTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([Account.self, SumiTransaction.self, YieldConfiguration.self, YieldReviewRecord.self])
        return ModelContext(try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)))
    }

    @Test func dailyBasisFollowsTransfersAndDayBoundaries() throws {
        let context = try makeContext()
        let ledgerID = UUID()
        let fund = Account(name: "测试基金", kind: .digitalWallet, currencyCode: "CNY", historicalOpeningMinor: 100_000)
        let bank = Account(name: "测试银行", kind: .bank, currencyCode: "CNY")
        let configuration = YieldConfiguration(accountID: fund.id, ledgerID: ledgerID, rateMode: .fixedAnnualRate,
                                               annualRatePercentText: "36.5", effectiveDate: date(1, 9),
                                               timeZoneIdentifier: "Asia/Hong_Kong", promptHour: 9, promptMinute: 0)
        context.insert(fund); context.insert(bank); context.insert(configuration)
        let income = SumiTransaction(kind: .investmentIncome, occurredAt: date(3, 8), amountMinor: 123, currencyCode: "CNY", ledgerID: ledgerID, accountID: fund.id)
        [
            // Exactly midnight belongs to the new day, so it counts from the 3rd on.
            SumiTransaction(kind: .transfer, occurredAt: date(2), amountMinor: 50_000, currencyCode: "CNY", ledgerID: ledgerID, accountID: bank.id, destinationAccountID: fund.id),
            income,
            SumiTransaction(kind: .expense, occurredAt: date(3, 12), amountMinor: 10_123, currencyCode: "CNY", ledgerID: ledgerID, accountID: fund.id),
            // Other accounts must not affect the fund.
            SumiTransaction(kind: .income, occurredAt: date(1, 1), amountMinor: 999_999, currencyCode: "CNY", ledgerID: ledgerID, accountID: bank.id)
        ].forEach(context.insert)
        context.insert(YieldReviewRecord(configurationID: configuration.id, accountID: fund.id, localDateKey: "2026-10-02",
                                         expectedMinor: 0, confirmedMinor: nil, status: "skipped", transactionID: nil))
        try context.save()

        let drafts = try YieldConfirmationEngine.pendingDrafts(context: context, now: date(4, 10))

        #expect(drafts.map(\.localDateKey) == ["2026-10-01", "2026-10-03", "2026-10-04"])
        #expect(drafts.map(\.basisMinor) == [100_000, 150_000, 140_000])
        #expect(drafts.map(\.expectedMinor) == [100, 150, 140])
        #expect(drafts.map(\.actualCandidateTransactionID) == [nil, income.id, nil])
        #expect(drafts[1].actualCandidateMinor == 123)
    }
}
