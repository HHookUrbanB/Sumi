import Foundation
import SwiftData
import Testing
@testable import Sumi

/// All content below is synthetic.
struct StatementDuplicateMatcherTests {
    static let card = UUID(), wallet = UUID(), savings = UUID()
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    static func date(_ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2030, month: 1, day: day, hour: hour))!
    }

    static func item(_ id: Int, day: Int, hour: Int = 12, amount: Int64 = 1_000, currency: String = "CNY", kind: TransactionKind? = .expense,
                     type: String? = nil, method: String = "card", isKnown: Bool = false, source: String = "bank") -> StatementPreviewRow {
        let row = StatementRow(line: id, occurredAt: date(day, hour), amountMinor: amount, currencyCode: currency,
                               direction: kind == nil ? .neutral : (kind == .expense ? .outflow : .inflow), counterparty: "合成商户",
                               note: "", sourceCategory: "", paymentMethod: method, status: "", sourceTransactionID: "",
                               fingerprint: "\(source)|\(id)", settlement: .settled)
        return StatementPreviewRow(row: row, disposition: isKnown ? .duplicate : .new, kind: kind, methodKey: method, transferTypeKey: type)
    }

    static func preview(_ rows: [StatementPreviewRow], source: String = "bank") -> StatementPreview {
        StatementPreview(sourceID: source, sourceName: source, fileName: "synthetic", rows: rows, errors: [])
    }

    static func entry(_ fingerprint: String?, day: Int, hour: Int = 12, amount: Int64 = 1_000, currency: String = "CNY",
                      from: UUID? = nil, to: UUID? = nil) -> StatementLedgerEntry {
        var legs = Set<StatementLeg>()
        if let from { legs.insert(StatementLeg(accountID: from, isInflow: false, amountMinor: amount, currencyCode: currency)) }
        if let to { legs.insert(StatementLeg(accountID: to, isInflow: true, amountMinor: amount, currencyCode: currency)) }
        return StatementLedgerEntry(fingerprint: fingerprint, occurredAt: date(day, hour), isTransfer: from != nil && to != nil,
                                    legs: legs, title: "已有记录")
    }

    static func match(_ rows: [StatementPreviewRow], _ entries: [StatementLedgerEntry], days: Int = 2,
                      routes: [String: StatementTransferRoute] = [:]) -> [Int: StatementDuplicateMatch] {
        StatementDuplicateMatcher.matches(for: preview(rows), accountByMethod: ["card": card, "wallet": wallet], transferRoutes: routes,
                                          entries: entries, windowDays: days, calendar: calendar)
    }

    @Test func matchesTheSamePaymentFromAnotherSource() {
        let row = Self.item(1, day: 10)
        let found = Self.match([row], [Self.entry("alipay|A", day: 9, from: Self.card)])
        #expect(found[1]?.kind == .sameTransaction && found[1]?.sourceID == "alipay")
        #expect(Self.match([row], [Self.entry(nil, day: 10, from: Self.card)]).count == 1)
        // Same source, other account, amount, currency, direction: no match.
        #expect(Self.match([row], [Self.entry("bank|A", day: 10, from: Self.card)]).isEmpty)
        #expect(Self.match([row], [Self.entry("alipay|A", day: 10, from: Self.wallet)]).isEmpty)
        #expect(Self.match([row], [Self.entry("alipay|A", day: 10, amount: 999, from: Self.card)]).isEmpty)
        #expect(Self.match([row], [Self.entry("alipay|A", day: 10, currency: "HKD", from: Self.card)]).isEmpty)
        #expect(Self.match([row], [Self.entry("alipay|A", day: 10, to: Self.card)]).isEmpty)
        // An unmapped payment method has nothing to compare.
        #expect(Self.match([Self.item(1, day: 10, method: "other")], [Self.entry("alipay|A", day: 10, from: Self.card)]).isEmpty)
    }

    @Test func respectsTheWindowInCalendarDays() {
        let row = Self.item(1, day: 10, hour: 23)
        let entries = [Self.entry("alipay|A", day: 12, hour: 1, from: Self.card)]
        #expect(Self.match([row], entries, days: 2).count == 1)
        #expect(Self.match([row], entries, days: 1).isEmpty)
    }

    @Test func eachRecordExplainsOnlyOneRow() {
        let rows = [Self.item(1, day: 9), Self.item(2, day: 10), Self.item(3, day: 11)]
        let one = Self.match(rows, [Self.entry("alipay|A", day: 10, from: Self.card)])
        #expect(Set(one.keys) == [2])
        let two = Self.match(rows, [Self.entry("alipay|A", day: 10, from: Self.card), Self.entry("wechat|B", day: 11, from: Self.card)])
        #expect(Set(two.keys) == [2, 3])
    }

    @Test func findsTheOtherSideOfATransfer() {
        let route = StatementTransferRoute(fromAccountID: Self.card, toAccountID: Self.savings)
        let out = Self.item(1, day: 10, hour: 9, kind: nil, type: "out")
        let into = Self.item(2, day: 10, hour: 10, kind: nil, type: "in", method: "savings")
        let routes = ["out": route, "in": route]
        let recorded = Self.entry("bank|old", day: 10, from: Self.card, to: Self.savings)
        // The other card's statement, from the same bank, was imported before.
        #expect(Self.match([into], [recorded], routes: routes)[2]?.kind == .otherTransferSide)
        // Both sides in one statement: the first one stays.
        #expect(Set(Self.match([out, into], [], routes: routes).keys) == [2])
        // Repeated transfers of one type are separate movements.
        #expect(Self.match([out, Self.item(3, day: 10, hour: 11, kind: nil, type: "out")], [], routes: routes).isEmpty)
        // Types without a route are not imported, so nothing to flag.
        #expect(Self.match([into], [recorded]).isEmpty)
        // A spending row also matches the outgoing side of a transfer.
        #expect(Self.match([Self.item(4, day: 10)], [Self.entry("wechat|B", day: 10, from: Self.card, to: Self.wallet)]).count == 1)
    }

    @Test func aRecordedTransferExplainsBothSidesInOneStatement() {
        let route = StatementTransferRoute(fromAccountID: Self.card, toAccountID: Self.savings)
        let routes = ["out": route, "in": route]
        let out = Self.item(1, day: 10, hour: 9, kind: nil, type: "out")
        let into = Self.item(2, day: 10, hour: 10, kind: nil, type: "in", method: "savings")
        let laterOut = Self.item(3, day: 11, hour: 9, kind: nil, type: "out")
        let laterInto = Self.item(4, day: 11, hour: 10, kind: nil, type: "in", method: "savings")
        for source in ["alipay|A", "bank|old"] {
            for hour in [8, 9, 10, 11] {
                let recorded = Self.entry(source, day: 10, hour: hour, from: Self.card, to: Self.savings)
                #expect(Set(Self.match([out, into], [recorded], routes: routes).keys) == [1, 2])
                // A second, unrecorded transfer is still imported once.
                #expect(Set(Self.match([out, into, laterOut, laterInto], [recorded], routes: routes).keys) == [1, 2, 4])
            }
        }
        // The record of a row imported before explains only a lone other side.
        let known = Self.item(5, day: 10, hour: 8, kind: nil, type: "out", isKnown: true)
        let own = Self.entry("bank|5", day: 10, hour: 8, from: Self.card, to: Self.savings)
        #expect(Set(Self.match([known, out, into], [own], routes: routes).keys) == [2])
        #expect(Set(Self.match([known, out, into, laterInto], [own], routes: routes).keys) == [2, 4])
    }

    @Test func recordsOfRowsAlreadyImportedAreAccountedFor() {
        let route = StatementTransferRoute(fromAccountID: Self.card, toAccountID: Self.savings)
        let known = Self.item(1, day: 10, kind: nil, type: "out", isKnown: true)
        let recorded = Self.entry("bank|1", day: 10, from: Self.card, to: Self.savings)
        let later = Self.item(2, day: 11, kind: nil, type: "out")
        let otherSide = Self.item(3, day: 10, kind: nil, type: "in", method: "savings")
        #expect(Self.match([known, later], [recorded], routes: ["out": route]).isEmpty)
        #expect(Set(Self.match([known, otherSide], [recorded], routes: ["in": route]).keys) == [3])
    }

    @MainActor
    @Test func commitLeavesOutOnlyUnconfirmedRows() throws {
        let (container, ledger, credit, _, _) = try StatementImportTests.store()
        let context = container.mainContext
        let existing = SumiTransaction(kind: .expense, occurredAt: Self.date(10), amountMinor: 1_000, currencyCode: "CNY",
                                       ledgerID: ledger.id, accountID: credit.id, sourceFingerprint: "alipay|A")
        context.insert(existing)
        try context.save()
        let preview = Self.preview([Self.item(1, day: 10), Self.item(2, day: 10, amount: 500)])
        let mapping = ["card": credit.id]
        let matches = StatementDuplicateMatcher.matches(for: preview, accountByMethod: mapping, transferRoutes: [:],
                                                        entries: try StatementDuplicateMatcher.entries(in: context), calendar: Self.calendar)
        #expect(Set(matches.keys) == [1])
        let result = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: mapping,
                                                       excludedRowIDs: Set(matches.keys), applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 1 && result.likelyDuplicates == 1)
        #expect(try context.fetchCount(FetchDescriptor<SumiTransaction>()) == 2)
        // Confirming the row later imports it; the old record is untouched.
        let confirmed = try StatementImportService.commit(preview, ledgerID: ledger.id, accountByMethod: mapping,
                                                          applyCategorySuggestions: false, context: context)
        #expect(confirmed.inserted == 1 && confirmed.skippedDuplicates == 1)
        #expect(existing.accountID == credit.id && existing.amountMinor == 1_000)
    }
}
