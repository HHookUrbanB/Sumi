import Foundation
import SwiftData

enum SeedData {
    @MainActor
    static func insertDefaultsIfNeeded(into context: ModelContext) throws {
        if try context.fetchCount(FetchDescriptor<Ledger>()) == 0 {
            context.insert(Ledger(name: "日常账本"))
        }

        if try context.fetchCount(FetchDescriptor<Account>()) == 0 {
            [
                Account(name: "现金", kind: .cash, currencyCode: "CNY", sortOrder: 0),
                Account(name: "银行卡", kind: .bank, currencyCode: "CNY", sortOrder: 1),
                Account(name: "信用卡", kind: .credit, currencyCode: "CNY", sortOrder: 2),
                Account(name: "支付宝", kind: .digitalWallet, currencyCode: "CNY", sortOrder: 3),
                Account(name: "微信", kind: .digitalWallet, currencyCode: "CNY", sortOrder: 4)
            ].forEach(context.insert)
        }

        if try context.fetchCount(FetchDescriptor<LedgerCategory>()) == 0 {
            [
                LedgerCategory(name: "Food & Drinks", kind: .expense),
                LedgerCategory(name: "Shopping", kind: .expense),
                LedgerCategory(name: "Transport", kind: .expense),
                LedgerCategory(name: "Mobile Service", kind: .expense),
                LedgerCategory(name: "Parking", kind: .expense),
                LedgerCategory(name: "Gifts", kind: .expense),
                LedgerCategory(name: "Living Expense", kind: .income),
                LedgerCategory(name: "Gift Money", kind: .income),
                LedgerCategory(name: "Investment Income", kind: .income),
                LedgerCategory(name: "Other Income", kind: .income)
            ].forEach(context.insert)
        }

        // New ledgers receive a compact Chinese template. Legacy/global
        // categories and every existing transaction-category UUID are retained.
        let ledgers = try context.fetch(FetchDescriptor<Ledger>()).filter { !$0.isArchived }
        let categories = try context.fetch(FetchDescriptor<LedgerCategory>())
        for ledger in ledgers where !categories.contains(where: { $0.ledgerID == ledger.id }) {
            insertChineseCategoryTemplate(ledgerID: ledger.id, into: context)
        }

        try context.save()
    }

    @MainActor private static func insertChineseCategoryTemplate(ledgerID: UUID, into context: ModelContext) {
        func parent(_ name: String, _ kind: CategoryKind) -> LedgerCategory {
            let item = LedgerCategory(name: name, kind: kind, ledgerID: ledgerID); context.insert(item); return item
        }
        func children(_ names: [String], of parent: LedgerCategory, _ kind: CategoryKind) {
            names.forEach { context.insert(LedgerCategory(name: $0, kind: kind, parentCategoryID: parent.id, ledgerID: ledgerID)) }
        }
        let food = parent("餐饮", .expense); children(["正餐", "饮品零食", "外卖"], of: food, .expense)
        let transport = parent("交通", .expense); children(["公共交通", "打车", "长途出行"], of: transport, .expense)
        let shopping = parent("购物", .expense); children(["日用品", "数码家电", "服饰"], of: shopping, .expense)
        let housing = parent("居住", .expense); children(["房租", "水电燃气", "家居维修"], of: housing, .expense)
        let service = parent("账单与服务", .expense); children(["通信", "订阅", "手续费"], of: service, .expense)
        let life = parent("健康与生活", .expense); children(["医疗健康", "学习", "娱乐人情"], of: life, .expense)
        _ = parent("其他支出", .expense)
        let work = parent("工作收入", .income); children(["工资", "奖金", "经营收入"], of: work, .income)
        let other = parent("其他流入", .income); children(["投资收益", "礼金", "其他收入"], of: other, .income)
    }
}
