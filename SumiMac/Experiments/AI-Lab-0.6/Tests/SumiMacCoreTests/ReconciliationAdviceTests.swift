import XCTest
@testable import SumiMacCore

final class ReconciliationAdviceTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func row(_ kind: DesktopTransactionKind, note: String = "", account: String = "钱包",
                     currency: String = "CNY", days: Double = 0) -> DesktopTransaction {
        .init(occurredAt: date.addingTimeInterval(days * 86_400), kind: kind, amountMinor: 12_900,
              currencyCode: currency, account: account, category: "其他", counterparty: "演示书店", note: note)
    }
    func testRefundNeedsUniquePriorSameCurrencyPayment() {
        let refund = row(.income, note: "订单退款")
        let payment = row(.expense, days: -1)
        XCTAssertEqual(ReconciliationAdvice.evaluate(refund, hint: .unknown, in: [payment]).proposedKind, .refund)
        for candidates in [[], [row(.expense, currency: "HKD", days: -1)], [payment, row(.expense, days: -2)], [row(.expense, days: 1)]] {
            XCTAssertNil(ReconciliationAdvice.evaluate(refund, hint: .refund, in: candidates).proposedKind)
        }
    }
    func testModelCannotAuthorizeRefundOrTransfer() {
        let source = row(.income)
        XCTAssertNil(ReconciliationAdvice.evaluate(source, hint: .refund, in: [row(.expense, days: -1)]).proposedKind)
        let transfer = ReconciliationAdvice.evaluate(source, hint: .transfer, in: [row(.expense, account: "银行")])
        XCTAssertTrue(transfer.reason.contains("1 笔"))
        XCTAssertNil(transfer.proposedKind)
    }
    func testConflictingTextAndOrdinaryPaymentStayUnchanged() {
        let rejected = row(.income, note: "退款失败")
        XCTAssertNil(ReconciliationAdvice.evaluate(rejected, hint: .refund, in: [row(.expense, days: -1)]).proposedKind)
        let source = row(.income, note: "转账退款")
        XCTAssertNil(ReconciliationAdvice.evaluate(source, hint: .refund, in: [row(.expense, days: -1)]).proposedKind)
        XCTAssertNil(ReconciliationAdvice.evaluate(row(.expense, note: "商户付款"), hint: .consumption, in: []).proposedKind)
    }

    func testEvidenceSeparatesUniqueOriginalFromReusedRefund() {
        let source = row(.income, note: "订单退款")
        let purchase = row(.expense, days: -2)
        let previous = row(.refund, days: -1)
        let candidate = ReconciliationAdvice.evaluate(source, hint: .unknown, in: [source, purchase, previous])
        XCTAssertEqual(candidate.evidence?.candidates.map(\.id), [purchase.id])
        XCTAssertEqual(candidate.evidence?.competingRefunds.map(\.id), [previous.id])
        XCTAssertNil(candidate.comparison(for: source).after)
        let alreadyRefunded = ReconciliationAdvice.evaluate(previous, hint: .refund, in: [source, purchase])
        XCTAssertNil(alreadyRefunded.proposedKind)
    }

    func testEvidenceRejectsTwoDifferentOriginalsButDeduplicatesTheSameSourceRow() {
        let source = row(.income, note: "订单退款")
        let latest = row(.expense, days: -1)
        let older = row(.expense, days: -2)
        let duplicateRows = ReconciliationAdvice.evaluate(source, hint: .unknown, in: [latest, latest, source])
        XCTAssertEqual(duplicateRows.evidence?.candidates.map(\.id), [latest.id])
        let comparison = duplicateRows.comparison(for: source)
        XCTAssertEqual(comparison.before, DraftFieldValues(transaction: source))
        var expected = comparison.before
        expected.transactionType = .refund
        XCTAssertEqual(comparison.after, expected)
        let ambiguous = ReconciliationAdvice.evaluate(source, hint: .unknown, in: [older, latest])
        XCTAssertEqual(ambiguous.evidence?.candidates.map(\.id), [latest.id, older.id])
        XCTAssertNil(ambiguous.comparison(for: source).after)
    }

    func testTransferEvidenceFiltersCurrencyAccountTimingAndDirection() {
        let source = row(.income, note: "账户转入")
        let a = row(.expense, account: "银行", days: -0.1)
        let b = row(.expense, account: "现金", days: -0.25)
        let evidence = ReconciliationAdvice.evaluate(source, hint: .unknown, in: [
            b, a, row(.expense, account: "其他", currency: "HKD"), row(.expense, days: -0.5),
            row(.income, account: "其他"), row(.expense, account: "其他", days: -1.01), source
        ])
        XCTAssertEqual(evidence.evidence?.search, .reverseTransfer)
        XCTAssertEqual(evidence.evidence?.candidates.map(\.id), [a.id, b.id])
        XCTAssertNil(evidence.proposedKind)
    }
}
