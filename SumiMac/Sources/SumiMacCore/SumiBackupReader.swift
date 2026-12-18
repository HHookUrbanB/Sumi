import Foundation

public enum SumiBackupReaderError: Error, Equatable, LocalizedError {
    case unsupportedVersion(Int)
    case duplicateTransaction(UUID)
    case duplicateAccount(UUID)
    case duplicateCategory(UUID)
    case missingAccount(UUID)
    case missingLedger(UUID)
    case missingCategory(UUID)
    case invalidCurrency(UUID)
    case invalidAmount(UUID)
    case unsupportedKind(String, UUID)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): "不支持的 Sumi 备份版本：\(version)。当前只读查看器支持 v7。"
        case .duplicateTransaction: "备份包含重复流水 ID，已拒绝打开。"
        case .duplicateAccount: "备份包含重复账户 ID，已拒绝打开。"
        case .duplicateCategory: "备份包含重复分类 ID，已拒绝打开。"
        case .missingAccount: "备份流水引用了不存在的账户，已拒绝打开。"
        case .missingLedger: "备份流水引用了不存在的账本，已拒绝打开。"
        case .missingCategory: "备份流水引用了不存在的分类，已拒绝打开。"
        case .invalidCurrency: "备份包含无效币种，已拒绝打开。"
        case .invalidAmount: "备份包含负数原始金额，已拒绝打开。"
        case .unsupportedKind(let kind, _): "备份包含不支持的交易类型：\(kind)。"
        }
    }
}

public enum SumiBackupReader {
    public static func decode(_ data: Data, sourceLabel: String) throws -> DesktopLedgerSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(Backup.self, from: data)
        guard backup.version == 7 else { throw SumiBackupReaderError.unsupportedVersion(backup.version) }

        let ledgerIDs = Set(backup.ledgers.map(\.id))
        var accountNames: [UUID: String] = [:]
        for account in backup.accounts {
            guard accountNames.updateValue(account.name, forKey: account.id) == nil else {
                throw SumiBackupReaderError.duplicateAccount(account.id)
            }
        }
        var categoryNames: [UUID: String] = [:]
        for category in backup.categories {
            guard categoryNames.updateValue(category.name, forKey: category.id) == nil else {
                throw SumiBackupReaderError.duplicateCategory(category.id)
            }
        }
        var transactionIDs: Set<UUID> = []
        var transactions: [DesktopTransaction] = []
        transactions.reserveCapacity(backup.transactions.count)

        for item in backup.transactions {
            guard transactionIDs.insert(item.id).inserted else { throw SumiBackupReaderError.duplicateTransaction(item.id) }
            guard ledgerIDs.contains(item.ledgerID) else { throw SumiBackupReaderError.missingLedger(item.ledgerID) }
            guard let account = accountNames[item.accountID] else { throw SumiBackupReaderError.missingAccount(item.accountID) }
            let destinationAccount: String?
            if let destinationAccountID = item.destinationAccountID {
                guard let resolved = accountNames[destinationAccountID] else { throw SumiBackupReaderError.missingAccount(destinationAccountID) }
                destinationAccount = resolved
            } else {
                destinationAccount = nil
            }
            guard item.amountMinor >= 0 else { throw SumiBackupReaderError.invalidAmount(item.id) }
            if let destinationAmountMinor = item.destinationAmountMinor, destinationAmountMinor < 0 {
                throw SumiBackupReaderError.invalidAmount(item.id)
            }
            let currency = item.currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard currency.range(of: "^[A-Z]{3,8}$", options: .regularExpression) != nil else {
                throw SumiBackupReaderError.invalidCurrency(item.id)
            }
            let destinationCurrency = item.destinationCurrencyCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if let destinationCurrency,
               destinationCurrency.range(of: "^[A-Z]{3,8}$", options: .regularExpression) == nil {
                throw SumiBackupReaderError.invalidCurrency(item.id)
            }
            guard let kind = DesktopTransactionKind(rawValue: item.kind) else {
                throw SumiBackupReaderError.unsupportedKind(item.kind, item.id)
            }
            if let categoryID = item.categoryID, categoryNames[categoryID] == nil {
                throw SumiBackupReaderError.missingCategory(categoryID)
            }
            transactions.append(DesktopTransaction(
                id: item.id, occurredAt: item.occurredAt, kind: kind,
                amountMinor: item.amountMinor, currencyCode: currency, account: account,
                category: item.categoryID.flatMap { categoryNames[$0] } ?? "未分类",
                counterparty: item.counterparty, note: item.note,
                destinationAccount: destinationAccount,
                destinationAmountMinor: item.destinationAmountMinor,
                destinationCurrencyCode: destinationCurrency
            ))
        }

        return DesktopLedgerSnapshot(
            label: "Sumi v7 历史备份 · \(sourceLabel)", capturedAt: backup.createdAt,
            isHistoricalCopy: true, transactions: transactions
        )
    }

    public static func loadReadOnly(from url: URL) throws -> DesktopLedgerSnapshot {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe, .uncached])
        return try decode(data, sourceLabel: url.lastPathComponent)
    }
}

private struct Backup: Decodable {
    let version: Int
    let createdAt: Date
    let ledgers: [LedgerRecord]
    let accounts: [AccountRecord]
    let categories: [CategoryRecord]
    let transactions: [TransactionRecord]
}

private struct LedgerRecord: Decodable { let id: UUID; let name: String }
private struct AccountRecord: Decodable { let id: UUID; let name: String }
private struct CategoryRecord: Decodable { let id: UUID; let name: String }
private struct TransactionRecord: Decodable {
    let id: UUID
    let kind: String
    let occurredAt: Date
    let amountMinor: Int64
    let currencyCode: String
    let ledgerID: UUID
    let accountID: UUID
    let destinationAccountID: UUID?
    let destinationAmountMinor: Int64?
    let destinationCurrencyCode: String?
    let categoryID: UUID?
    let counterparty: String
    let note: String
}
