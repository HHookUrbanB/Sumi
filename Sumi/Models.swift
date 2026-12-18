import Foundation
import SwiftData

enum TransactionKind: String, Codable, CaseIterable, Identifiable {
    case expense, income, transfer, refund, reimbursement, investmentIncome, openingBalance, sharedContribution, sharedYield

    var id: String { rawValue }

    var title: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursement: "报销"
        case .investmentIncome: "投资收益"
        case .openingBalance: "期初余额"
        case .sharedContribution: "对方存入共同钱包"
        case .sharedYield: "共同钱包收益"
        }
    }

    var systemImage: String {
        switch self {
        case .expense: "arrow.up.right"
        case .income: "arrow.down.left"
        case .transfer: "arrow.left.arrow.right"
        case .refund: "arrow.uturn.backward"
        case .reimbursement: "person.crop.circle.badge.checkmark"
        case .investmentIncome: "chart.line.uptrend.xyaxis"
        case .openingBalance: "flag.checkered"
        case .sharedContribution: "person.2.badge.plus"
        case .sharedYield: "person.2.wave.2.fill"
        }
    }
}

enum AccountKind: String, Codable, CaseIterable, Identifiable {
    case cash, bank, credit, investment, digitalWallet, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cash: "现金"
        case .bank: "银行"
        case .credit: "信用"
        case .investment: "理财"
        case .digitalWallet: "数字钱包"
        case .other: "其他"
        }
    }
}

/// Shared-wallet contributions are only allowed on accounts the user has
/// explicitly marked as a shared wallet in the account editor.
enum SharedWalletIdentity {
    static func isSharedWallet(_ account: Account) -> Bool {
        account.isSharedWallet
    }
}

/// A credit account the user operates as prepaid-only: a positive ledger
/// balance is deposited usable money, never debt. Enabled per account.
enum VerifiedCreditAccountTerms {
    static func isPrepaidCredit(_ account: Account) -> Bool {
        account.kind == .credit && account.isPrepaidCredit
    }
    static func displayedMinor(for balanceMinor: Int64, account: Account) -> Int64 {
        isPrepaidCredit(account) ? (balanceMinor >= 0 ? balanceMinor : abs(balanceMinor)) : abs(balanceMinor)
    }
    static func balanceLabel(for balanceMinor: Int64, account: Account) -> String {
        isPrepaidCredit(account) && balanceMinor >= 0 ? "可用存入资金" : "当前待还"
    }
}

extension SumiTransaction {
    var signedAmountMinor: Int64 {
        switch kind {
        case .expense, .transfer: -amountMinor
        case .income, .refund, .reimbursement, .investmentIncome, .openingBalance, .sharedContribution, .sharedYield: amountMinor
        }
    }

    func balanceEffectMinor(for accountID: UUID) -> Int64 {
        var effect: Int64 = 0
        if self.accountID == accountID { effect += signedAmountMinor }
        if kind == .transfer && destinationAccountID == accountID { effect += destinationTransferAmountMinor }
        return effect
    }

    /// Legacy transfers use one amount for both legs. Cross-currency transfers
    /// store the exact posted destination amount instead of deriving a rate.
    var destinationTransferAmountMinor: Int64 { destinationAmountMinor ?? amountMinor }
    var destinationTransferCurrencyCode: String { destinationCurrencyCode ?? currencyCode }
}

enum CategoryKind: String, Codable, CaseIterable {
    case expense, income
}

@Model final class Ledger {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var isArchived: Bool

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, isArchived: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.isArchived = isArchived
    }
}

@Model final class Account {
    @Attribute(.unique) var id: UUID
    var name: String
    var kindRawValue: String
    var currencyCode: String
    var createdAt: Date
    var isArchived: Bool
    var balanceAnchorMinor: Int64?
    var balanceAnchorDate: Date?
    var balanceAnchorSource: String?
    /// Historical balance carried into the covered transaction history. This is
    /// account state, never an income/expense/cash-flow transaction.
    var historicalOpeningMinor: Int64 = 0
    var historicalOpeningCurrencyCode: String = ""
    var historicalOpeningSource: String = ""
    var sortOrder: Int = 0
    var includeInAssets: Bool = true
    var isHiddenFromOverview: Bool = false
    var iconSystemName: String = ""
    /// User-declared: allows "对方存入共同钱包" contributions on this account.
    var isSharedWallet: Bool = false
    /// User-declared: a credit account used as prepaid-only (positive balance is deposit).
    var isPrepaidCredit: Bool = false
    /// User-declared: the imported opening state and every later row of this
    /// account have been reviewed, so running balances are shown from the start.
    var isHistoryVerifiedComplete: Bool = false

    var kind: AccountKind {
        get { AccountKind(rawValue: kindRawValue) ?? .other }
        set { kindRawValue = newValue.rawValue }
    }

    var historicalOpeningEffectMinor: Int64 {
        historicalOpeningCurrencyCode.isEmpty || historicalOpeningCurrencyCode == currencyCode ? historicalOpeningMinor : 0
    }

    init(id: UUID = UUID(), name: String, kind: AccountKind, currencyCode: String, createdAt: Date = .now, isArchived: Bool = false, balanceAnchorMinor: Int64? = nil, balanceAnchorDate: Date? = nil, balanceAnchorSource: String? = nil, historicalOpeningMinor: Int64 = 0, historicalOpeningCurrencyCode: String = "", historicalOpeningSource: String = "", sortOrder: Int = 0, includeInAssets: Bool = true, isHiddenFromOverview: Bool = false, iconSystemName: String = "", isSharedWallet: Bool = false, isPrepaidCredit: Bool = false, isHistoryVerifiedComplete: Bool = false) {
        self.id = id
        self.name = name
        self.kindRawValue = kind.rawValue
        self.currencyCode = currencyCode
        self.createdAt = createdAt
        self.isArchived = isArchived
        self.balanceAnchorMinor = balanceAnchorMinor
        self.balanceAnchorDate = balanceAnchorDate
        self.balanceAnchorSource = balanceAnchorSource
        self.historicalOpeningMinor = historicalOpeningMinor
        self.historicalOpeningCurrencyCode = historicalOpeningCurrencyCode
        self.historicalOpeningSource = historicalOpeningSource
        self.sortOrder = sortOrder
        self.includeInAssets = includeInAssets
        self.isHiddenFromOverview = isHiddenFromOverview
        self.iconSystemName = iconSystemName
        self.isSharedWallet = isSharedWallet
        self.isPrepaidCredit = isPrepaidCredit
        self.isHistoryVerifiedComplete = isHistoryVerifiedComplete
    }
}

@Model final class LedgerCategory {
    @Attribute(.unique) var id: UUID
    var name: String
    var kindRawValue: String
    var parentCategoryID: UUID?
    /// Nil is a legacy/global category. New categories belong to one ledger so
    /// similarly named categories in different books never collide.
    var ledgerID: UUID?
    var createdAt: Date
    var isArchived: Bool

    var kind: CategoryKind {
        get { CategoryKind(rawValue: kindRawValue) ?? .expense }
        set { kindRawValue = newValue.rawValue }
    }

    init(id: UUID = UUID(), name: String, kind: CategoryKind, parentCategoryID: UUID? = nil,
         ledgerID: UUID? = nil, createdAt: Date = .now, isArchived: Bool = false) {
        self.id = id
        self.name = name
        self.kindRawValue = kind.rawValue
        self.parentCategoryID = parentCategoryID
        self.ledgerID = ledgerID
        self.createdAt = createdAt
        self.isArchived = isArchived
    }
}

@Model final class SumiTag {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var isArchived: Bool

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, isArchived: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.isArchived = isArchived
    }
}

@Model final class SumiTransaction {
    @Attribute(.unique) var id: UUID
    var kindRawValue: String
    var occurredAt: Date
    var amountMinor: Int64
    var currencyCode: String
    var ledgerID: UUID
    var accountID: UUID
    var destinationAccountID: UUID?
    var destinationAmountMinor: Int64?
    var destinationCurrencyCode: String?
    var destinationOccurredAt: Date?
    var destinationSourceFingerprint: String?
    var categoryID: UUID?
    var tagIDs: [UUID]
    var relatedTransactionID: UUID?
    var transferGroupID: UUID?
    var counterparty: String
    var note: String
    var sourceFingerprint: String?
    var createdAt: Date
    var updatedAt: Date

    var kind: TransactionKind {
        get { TransactionKind(rawValue: kindRawValue) ?? .expense }
        set { kindRawValue = newValue.rawValue }
    }

    init(id: UUID = UUID(), kind: TransactionKind, occurredAt: Date, amountMinor: Int64, currencyCode: String, ledgerID: UUID, accountID: UUID, destinationAccountID: UUID? = nil, destinationAmountMinor: Int64? = nil, destinationCurrencyCode: String? = nil, destinationOccurredAt: Date? = nil, destinationSourceFingerprint: String? = nil, categoryID: UUID? = nil, tagIDs: [UUID] = [], relatedTransactionID: UUID? = nil, transferGroupID: UUID? = nil, counterparty: String = "", note: String = "", sourceFingerprint: String? = nil, createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id
        self.kindRawValue = kind.rawValue
        self.occurredAt = occurredAt
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.ledgerID = ledgerID
        self.accountID = accountID
        self.destinationAccountID = destinationAccountID
        self.destinationAmountMinor = destinationAmountMinor
        self.destinationCurrencyCode = destinationCurrencyCode
        self.destinationOccurredAt = destinationOccurredAt
        self.destinationSourceFingerprint = destinationSourceFingerprint
        self.categoryID = categoryID
        self.tagIDs = tagIDs
        self.relatedTransactionID = relatedTransactionID
        self.transferGroupID = transferGroupID
        self.counterparty = counterparty
        self.note = note
        self.sourceFingerprint = sourceFingerprint
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model final class ImportBatch {
    @Attribute(.unique) var id: UUID
    var sourceName: String
    var importedAt: Date
    var totalRows: Int
    var acceptedRows: Int
    var duplicateRows: Int
    var reviewRows: Int

    init(id: UUID = UUID(), sourceName: String, importedAt: Date = .now, totalRows: Int = 0, acceptedRows: Int = 0, duplicateRows: Int = 0, reviewRows: Int = 0) {
        self.id = id
        self.sourceName = sourceName
        self.importedAt = importedAt
        self.totalRows = totalRows
        self.acceptedRows = acceptedRows
        self.duplicateRows = duplicateRows
        self.reviewRows = reviewRows
    }
}

enum CryptoAccountType: String, Codable, CaseIterable, Identifiable {
    case exchangeFunding, exchangeSpot, externalWallet, tradingAccount, virtualCard
    var id: String { rawValue }
    var title: String {
        switch self {
        case .exchangeFunding: "平台资金账户"
        case .exchangeSpot: "平台现货账户"
        case .externalWallet: "链上钱包"
        case .tradingAccount: "交易账户"
        case .virtualCard: "虚拟卡"
        }
    }
}

enum CryptoTransactionKind: String, Codable, CaseIterable, Identifiable {
    case fiatPurchase, fiatSale, transfer, trade, fee, cardSpend, reward, adjustment
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fiatPurchase: "法币买币"
        case .fiatSale: "卖币收款"
        case .transfer: "平台/钱包划转"
        case .trade: "币币交易"
        case .fee: "手续费"
        case .cardSpend: "虚拟卡消费"
        case .reward: "奖励/空投"
        case .adjustment: "对账调整"
        }
    }
}

@Model final class CryptoAccount {
    @Attribute(.unique) var id: UUID
    var name: String
    var platform: String
    var typeRawValue: String
    var createdAt: Date
    var isArchived: Bool
    var sortOrder: Int

    var type: CryptoAccountType {
        get { CryptoAccountType(rawValue: typeRawValue) ?? .exchangeFunding }
        set { typeRawValue = newValue.rawValue }
    }

    init(id: UUID = UUID(), name: String, platform: String, type: CryptoAccountType, createdAt: Date = .now, isArchived: Bool = false, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.platform = platform
        self.typeRawValue = type.rawValue
        self.createdAt = createdAt
        self.isArchived = isArchived
        self.sortOrder = sortOrder
    }
}

@Model final class CryptoTransaction {
    @Attribute(.unique) var id: UUID
    var kindRawValue: String
    var occurredAt: Date
    var sourceAccountID: UUID?
    var destinationAccountID: UUID?
    var assetSymbol: String
    var quantityText: String
    var receivedAssetSymbol: String?
    var receivedQuantityText: String?
    var fiatAmountMinor: Int64?
    var fiatCurrencyCode: String?
    var linkedFiatTransactionID: UUID?
    var feeAssetSymbol: String?
    var feeQuantityText: String?
    var counterparty: String
    var note: String
    var sourceFingerprint: String?
    var createdAt: Date
    var updatedAt: Date

    var kind: CryptoTransactionKind {
        get { CryptoTransactionKind(rawValue: kindRawValue) ?? .transfer }
        set { kindRawValue = newValue.rawValue }
    }

    init(
        id: UUID = UUID(), kind: CryptoTransactionKind, occurredAt: Date,
        sourceAccountID: UUID? = nil, destinationAccountID: UUID? = nil,
        assetSymbol: String, quantityText: String,
        receivedAssetSymbol: String? = nil, receivedQuantityText: String? = nil,
        fiatAmountMinor: Int64? = nil, fiatCurrencyCode: String? = nil,
        linkedFiatTransactionID: UUID? = nil,
        feeAssetSymbol: String? = nil, feeQuantityText: String? = nil,
        counterparty: String = "", note: String = "", sourceFingerprint: String? = nil,
        createdAt: Date = .now, updatedAt: Date = .now
    ) {
        self.id = id; self.kindRawValue = kind.rawValue; self.occurredAt = occurredAt
        self.sourceAccountID = sourceAccountID; self.destinationAccountID = destinationAccountID
        self.assetSymbol = assetSymbol.uppercased(); self.quantityText = quantityText
        self.receivedAssetSymbol = receivedAssetSymbol?.uppercased(); self.receivedQuantityText = receivedQuantityText
        self.fiatAmountMinor = fiatAmountMinor; self.fiatCurrencyCode = fiatCurrencyCode
        self.linkedFiatTransactionID = linkedFiatTransactionID
        self.feeAssetSymbol = feeAssetSymbol?.uppercased(); self.feeQuantityText = feeQuantityText
        self.counterparty = counterparty; self.note = note; self.sourceFingerprint = sourceFingerprint
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}
