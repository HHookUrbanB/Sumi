import Foundation
import SwiftData

enum TransactionComponentKind: String, CaseIterable, Codable, Identifiable {
    case base, fee, discount, interest, shipping, tax, service
    var id: String { rawValue }
    var title: String {
        switch self { case .base: "商品或服务"; case .fee: "手续费"; case .discount: "优惠"; case .interest: "利息"; case .shipping: "运费"; case .tax: "税费"; case .service: "服务费" }
    }
    var sign: Int64 { self == .discount ? -1 : 1 }
}

@Model final class TransactionComponent {
    @Attribute(.unique) var id: UUID
    var transactionID: UUID
    var kindRawValue: String
    var amountMinor: Int64
    var note: String
    var createdAt: Date
    init(id: UUID = UUID(), transactionID: UUID, kind: TransactionComponentKind,
         amountMinor: Int64, note: String = "", createdAt: Date = .now) {
        self.id = id; self.transactionID = transactionID; kindRawValue = kind.rawValue
        self.amountMinor = amountMinor; self.note = note; self.createdAt = createdAt
    }
    var kind: TransactionComponentKind { TransactionComponentKind(rawValue: kindRawValue) ?? .base }
}

enum LinkedAdjustmentKind: String, CaseIterable, Identifiable { case fee, discount; var id: String { rawValue }; var title: String { self == .fee ? "手续费" : "优惠" } }

@Model final class LinkedCashAdjustment {
    @Attribute(.unique) var id: UUID
    var parentTransactionID: UUID
    var transactionID: UUID
    var kindRawValue: String
    var amountMinor: Int64
    var accountID: UUID
    var currencyCode: String
    var createdAt: Date
    var isReversed: Bool
    init(id: UUID = UUID(), parentTransactionID: UUID, transactionID: UUID, kind: LinkedAdjustmentKind,
         amountMinor: Int64, accountID: UUID, currencyCode: String, createdAt: Date = .now, isReversed: Bool = false) {
        self.id = id; self.parentTransactionID = parentTransactionID; self.transactionID = transactionID
        kindRawValue = kind.rawValue; self.amountMinor = amountMinor; self.accountID = accountID
        self.currencyCode = currencyCode; self.createdAt = createdAt; self.isReversed = isReversed
    }
    var kind: LinkedAdjustmentKind { LinkedAdjustmentKind(rawValue: kindRawValue) ?? .fee }
}

enum TransactionComponentError: LocalizedError {
    case unsupportedKind, invalidAmount, conservationFailed
    var errorDescription: String? {
        switch self {
        case .unsupportedKind: "转账、还款和内部借还使用真实双边流水，不能再添加费用拆分以免重复计算。"
        case .invalidAmount: "附加金额不能为负数，商品或服务金额必须大于零。"
        case .conservationFailed: "商品或服务 + 加项 − 优惠必须精确等于交易总额。"
        }
    }
}

@MainActor enum TransactionComponentService {
    static func total(_ values: [TransactionComponentKind: Int64]) -> Int64 {
        values.reduce(0) { $0 + $1.key.sign * $1.value }
    }
    static func replace(for transaction: SumiTransaction, values: [TransactionComponentKind: Int64], context: ModelContext) throws {
        let supported: Set<TransactionKind> = [.expense, .income, .refund, .reimbursement, .investmentIncome]
        guard supported.contains(transaction.kind) else { throw TransactionComponentError.unsupportedKind }
        guard let base = values[.base], base > 0, values.values.allSatisfy({ $0 >= 0 }) else { throw TransactionComponentError.invalidAmount }
        guard total(values) == transaction.amountMinor else { throw TransactionComponentError.conservationFailed }
        let id = transaction.id
        try context.fetch(FetchDescriptor<TransactionComponent>(predicate: #Predicate { $0.transactionID == id })).forEach(context.delete)
        for (kind, amount) in values where amount > 0 { context.insert(TransactionComponent(transactionID: id, kind: kind, amountMinor: amount)) }
    }
}

@MainActor enum LinkedAdjustmentService {
    static func create(parent: SumiTransaction, kind: LinkedAdjustmentKind, amount: Int64,
                       cashAccount: Account, context: ModelContext) throws -> LinkedCashAdjustment {
        guard parent.kind == .transfer else { throw TransactionComponentError.unsupportedKind }
        guard amount > 0 else { throw TransactionComponentError.invalidAmount }
        guard cashAccount.currencyCode == parent.currencyCode else { throw TransactionComponentError.conservationFailed }
        let transaction = SumiTransaction(kind: kind == .fee ? .expense : .income, occurredAt: parent.occurredAt,
            amountMinor: amount, currencyCode: parent.currencyCode, ledgerID: parent.ledgerID,
            accountID: cashAccount.id, relatedTransactionID: parent.id, counterparty: parent.counterparty,
            note: "关联\(kind.title) · 原交易 \(parent.id.uuidString)")
        let link = LinkedCashAdjustment(parentTransactionID: parent.id, transactionID: transaction.id,
            kind: kind, amountMinor: amount, accountID: cashAccount.id, currencyCode: parent.currencyCode)
        context.insert(transaction); context.insert(link)
        do { try context.save(); return link } catch { context.rollback(); throw error }
    }
    static func reverse(_ link: LinkedCashAdjustment, context: ModelContext) throws {
        guard !link.isReversed else { return }
        let id = link.transactionID
        guard let row = try context.fetch(FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.id == id })).first else { throw TransactionComponentError.invalidAmount }
        context.delete(row); link.isReversed = true
        do { try context.save() } catch { context.rollback(); throw error }
    }
}
