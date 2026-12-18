import Foundation

public enum DesktopTransactionKind: String, CaseIterable, Codable, Sendable {
    case expense, income, refund, reimbursement, transfer
    case investmentIncome, openingBalance, sharedContribution, sharedYield

    public var title: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .refund: "退款"
        case .reimbursement: "报销"
        case .transfer: "转账"
        case .investmentIncome: "投资收益"
        case .openingBalance: "期初余额"
        case .sharedContribution: "共同钱包存入"
        case .sharedYield: "共同钱包收益"
        }
    }

    public var isPositiveFlow: Bool {
        switch self {
        case .income, .refund, .reimbursement, .investmentIncome, .openingBalance, .sharedContribution, .sharedYield: true
        case .expense, .transfer: false
        }
    }
}

public struct DesktopTransaction: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let occurredAt: Date
    public let kind: DesktopTransactionKind
    public let amountMinor: Int64
    public let currencyCode: String
    public let account: String
    public let category: String
    public let counterparty: String
    public let note: String
    public let destinationAccount: String?
    public let destinationAmountMinor: Int64?
    public let destinationCurrencyCode: String?

    public init(id: UUID = UUID(), occurredAt: Date, kind: DesktopTransactionKind,
                amountMinor: Int64, currencyCode: String, account: String,
                category: String, counterparty: String, note: String = "",
                destinationAccount: String? = nil, destinationAmountMinor: Int64? = nil,
                destinationCurrencyCode: String? = nil) {
        self.id = id
        self.occurredAt = occurredAt
        self.kind = kind
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.account = account
        self.category = category
        self.counterparty = counterparty
        self.note = note
        self.destinationAccount = destinationAccount
        self.destinationAmountMinor = destinationAmountMinor
        self.destinationCurrencyCode = destinationCurrencyCode
    }

    public var accountDisplay: String {
        destinationAccount.map { "\(account) → \($0)" } ?? account
    }
}

public struct DesktopLedgerSnapshot: Codable, Sendable {
    public let label: String
    public let capturedAt: Date
    public let isHistoricalCopy: Bool
    public let transactions: [DesktopTransaction]

    public init(label: String, capturedAt: Date, isHistoricalCopy: Bool,
                transactions: [DesktopTransaction]) {
        self.label = label
        self.capturedAt = capturedAt
        self.isHistoricalCopy = isHistoricalCopy
        self.transactions = transactions
    }
}
