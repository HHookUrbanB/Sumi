import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The import choices Sumi remembers per source (which account a payment
/// method maps to, the target ledger, and how each 不计收支 type is
/// recorded), as a portable JSON file. It holds settings only, never
/// transactions. Accounts, ledgers and categories are written with both
/// their ID and name, so a file restores on the same device by ID and on
/// another device by name.
struct ImportSettingsFile: Codable, Equatable {
    static let formatName = "sumi-import-settings"
    static let currentVersion = 1

    var format = formatName
    var version = currentVersion
    var exportedAt: Date
    var accountMappings: [AccountMapping]
    var typeChoices: [TypeChoice]

    struct Reference: Codable, Equatable {
        var id: UUID
        var name: String
    }

    struct AccountMapping: Codable, Equatable {
        var sourceID: String
        /// A payment method as it appears in that source's statements.
        var paymentMethod: String
        /// Set for payment methods.
        var account: Reference?
        /// Set for the source's target ledger.
        var ledger: Reference?
    }

    struct TypeChoice: Codable, Equatable {
        var sourceID: String
        var typeKey: String
        /// "transfer" or "income".
        var treatment: String
        var fromAccount: Reference
        var toAccount: Reference
        var incomeCategory: Reference?
    }
}

/// What an import of a settings file did.
struct ImportSettingsRestoreResult: Equatable {
    var restored = 0
    /// Entries whose account, ledger or category exists neither by ID nor
    /// by a unique name on this device.
    var skipped: [String] = []
}

@MainActor enum ImportSettingsService {
    enum SettingsError: LocalizedError {
        case notASettingsFile
        case newerVersion(Int)

        var errorDescription: String? {
            switch self {
            case .notASettingsFile: "这不是 Sumi 的导入设置文件。"
            case .newerVersion(let version): "这个导入设置文件来自更新版本的 Sumi（格式 \(version)），请先更新 App。"
            }
        }
    }

    static let sourceNames: [String: String] = [
        AlipayStatementParser.sourceID: "支付宝",
        WeChatStatementParser.sourceID: "微信支付",
        QQWalletStatementParser.sourceID: "QQ 钱包",
        JDStatementParser.sourceID: "京东",
        HSBCStatementParser.sourceID: "汇丰",
        DouyinPDFStatementParser.sourceID: "抖音支付",
        ICBCStatementParser.sourceID: "工商银行",
        OctopusScreenshotParser.sourceID: "八达通截图",
        SumiCSVStatementParser.sourceID: "通用模板",
    ]

    static func sourceName(_ sourceID: String) -> String { sourceNames[sourceID] ?? sourceID }

    /// "转账红包|余额|转出" → "转账红包 · 转出（余额）".
    static func typeTitle(_ typeKey: String) -> String {
        let parts = typeKey.split(separator: StatementTransferTypeKey.separator, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return typeKey }
        let head = [parts[0], parts[2]].filter { !$0.isEmpty }.joined(separator: " · ")
        return parts[1].isEmpty ? head : "\(head)（\(parts[1])）"
    }

    /// Income categories a type of this source may use: the source's
    /// target ledger's own and the shared ones (no ledger).
    static func incomeCategories(_ categories: [LedgerCategory], ledgerID: UUID?) -> [LedgerCategory] {
        categories.filter { !$0.isArchived && $0.kind == .income && ($0.ledgerID == nil || $0.ledgerID == ledgerID) }
    }

    // MARK: Export

    static func export(context: ModelContext, now: Date = .now) throws -> ImportSettingsFile {
        let accounts = Dictionary(try context.fetch(FetchDescriptor<Account>()).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let ledgers = Dictionary(try context.fetch(FetchDescriptor<Ledger>()).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let categories = Dictionary(try context.fetch(FetchDescriptor<LedgerCategory>()).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func reference(_ id: UUID?, in names: [UUID: String]) -> ImportSettingsFile.Reference? {
            guard let id, let name = names[id] else { return nil }
            return .init(id: id, name: name)
        }
        let mappings = try context.fetch(FetchDescriptor<ImportAccountMapping>(sortBy: [SortDescriptor(\.sourceMethodKey)]))
            .compactMap { row -> ImportSettingsFile.AccountMapping? in
                let account = reference(row.accountID, in: accounts)
                let ledger = reference(row.ledgerID, in: ledgers)
                guard account != nil || ledger != nil else { return nil }
                return .init(sourceID: row.sourceID, paymentMethod: row.methodKey, account: account, ledger: ledger)
            }
        let choices = try context.fetch(FetchDescriptor<ImportTransferMapping>(sortBy: [SortDescriptor(\.sourceTypeKey)]))
            .compactMap { row -> ImportSettingsFile.TypeChoice? in
                guard let from = reference(row.fromAccountID, in: accounts),
                      let to = reference(row.toAccountID, in: accounts) else { return nil }
                return .init(sourceID: row.sourceID, typeKey: row.typeKey, treatment: row.treatmentRawValue,
                             fromAccount: from, toAccount: to, incomeCategory: reference(row.incomeCategoryID, in: categories))
            }
        return ImportSettingsFile(exportedAt: now, accountMappings: mappings, typeChoices: choices)
    }

    static func encode(_ file: ImportSettingsFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(file)
    }

    static func decode(_ data: Data) throws -> ImportSettingsFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(ImportSettingsFile.self, from: data),
              file.format == ImportSettingsFile.formatName else { throw SettingsError.notASettingsFile }
        guard file.version <= ImportSettingsFile.currentVersion else { throw SettingsError.newerVersion(file.version) }
        return file
    }

    // MARK: Restore

    /// Adds or overwrites the file's choices; choices not in the file are
    /// kept. Saves once, or not at all if anything fails.
    static func restore(_ file: ImportSettingsFile, context: ModelContext) throws -> ImportSettingsRestoreResult {
        let accounts = try context.fetch(FetchDescriptor<Account>()).filter { !$0.isArchived }
        let ledgers = try context.fetch(FetchDescriptor<Ledger>()).filter { !$0.isArchived }
        let allCategories = try context.fetch(FetchDescriptor<LedgerCategory>())
        func resolve(_ reference: ImportSettingsFile.Reference, ids: [UUID], names: [String]) -> UUID? {
            if ids.contains(reference.id) { return reference.id }
            let matches = zip(ids, names).filter { $0.1 == reference.name }
            return matches.count == 1 ? matches[0].0 : nil
        }
        func account(_ r: ImportSettingsFile.Reference) -> UUID? { resolve(r, ids: accounts.map(\.id), names: accounts.map(\.name)) }
        func ledger(_ r: ImportSettingsFile.Reference) -> UUID? { resolve(r, ids: ledgers.map(\.id), names: ledgers.map(\.name)) }
        /// Only within the source's target ledger and the shared categories.
        func category(_ r: ImportSettingsFile.Reference, ledgerID: UUID?) -> UUID? {
            let allowed = incomeCategories(allCategories, ledgerID: ledgerID)
            return resolve(r, ids: allowed.map(\.id), names: allowed.map(\.name))
        }

        var result = ImportSettingsRestoreResult()
        let existingMappings = try context.fetch(FetchDescriptor<ImportAccountMapping>())
        let existingChoices = try context.fetch(FetchDescriptor<ImportTransferMapping>())
        var targetLedger: [String: UUID] = [:]
        for row in existingMappings where row.methodKey == ImportAccountMapping.ledgerKey {
            if let id = row.ledgerID { targetLedger[row.sourceID] = id }
        }
        do {
            for entry in file.accountMappings {
                let label = "\(sourceName(entry.sourceID)) · \(entry.paymentMethod == ImportAccountMapping.ledgerKey ? "账本" : entry.paymentMethod)"
                let accountID = entry.account.flatMap(account)
                let ledgerID = entry.ledger.flatMap(ledger)
                if (entry.account != nil && accountID == nil) || (entry.ledger != nil && ledgerID == nil) {
                    result.skipped.append(label)
                    continue
                }
                let key = "\(entry.sourceID)|\(entry.paymentMethod)"
                if entry.paymentMethod == ImportAccountMapping.ledgerKey { targetLedger[entry.sourceID] = ledgerID }
                if let row = existingMappings.first(where: { $0.sourceMethodKey == key }) {
                    row.accountID = accountID
                    row.ledgerID = ledgerID
                    row.updatedAt = .now
                } else {
                    context.insert(ImportAccountMapping(sourceID: entry.sourceID, methodKey: entry.paymentMethod,
                                                        accountID: accountID, ledgerID: ledgerID))
                }
                result.restored += 1
            }
            for entry in file.typeChoices {
                let label = "\(sourceName(entry.sourceID)) · \(typeTitle(entry.typeKey))"
                guard let treatment = StatementTransferRoute.Treatment(rawValue: entry.treatment),
                      let from = account(entry.fromAccount), let to = account(entry.toAccount),
                      treatment == .income || from != to else {
                    result.skipped.append(label)
                    continue
                }
                var categoryID: UUID?
                if let reference = entry.incomeCategory {
                    guard let id = category(reference, ledgerID: targetLedger[entry.sourceID]) else {
                        result.skipped.append(label)
                        continue
                    }
                    categoryID = id
                }
                let route: StatementTransferRoute = treatment == .income
                    ? .income(accountID: to, categoryID: categoryID)
                    : StatementTransferRoute(fromAccountID: from, toAccountID: to)
                let key = "\(entry.sourceID)|\(entry.typeKey)"
                if let row = existingChoices.first(where: { $0.sourceTypeKey == key }) {
                    row.route = route
                    row.updatedAt = .now
                } else {
                    context.insert(ImportTransferMapping(sourceID: entry.sourceID, typeKey: entry.typeKey, route: route))
                }
                result.restored += 1
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return result
    }
}

struct ImportSettingsDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
