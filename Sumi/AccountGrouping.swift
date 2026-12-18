import Foundation
import SwiftData

/// Groups bank accounts under institution headings inside a display group (e.g. cash & savings).
struct AccountInstitutionGroup: Identifiable {
    let id: String
    let title: String
    let icon: String
    let accounts: [Account]

    static func bankGroups(for accounts: [Account], type: AccountDisplayGroup) -> [Self] {
        guard type == .cashSavings else { return [] }
        let grouped = Dictionary(grouping: accounts.filter { bankInstitution(for: $0) != nil }) {
            bankInstitution(for: $0)!
        }
        return grouped.map { key, rows in
            Self(id: "\(type.rawValue)|\(key)", title: key, icon: icon(for: key),
                 accounts: rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func directAccounts(for accounts: [Account], type: AccountDisplayGroup) -> [Account] {
        accounts.filter { type != .cashSavings || bankInstitution(for: $0) == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func bankInstitution(for account: Account) -> String? {
        guard account.kind == .bank else { return nil }
        let name = account.name.lowercased()
        if name.contains("hsbc") { return "汇丰银行" }
        if name.contains("icbc") || name.contains("工商银行") { return "工商银行" }
        return nil
    }

    private static func icon(for _: String) -> String {
        "building.columns.fill"
    }
}
