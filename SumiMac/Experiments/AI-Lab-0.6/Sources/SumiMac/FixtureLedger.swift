import Foundation
import SumiMacCore

enum FixtureLedger {
    static func make(count: Int = 12_000) -> DesktopLedgerSnapshot {
        let calendar = Calendar(identifier: .gregorian)
        let start = calendar.date(from: DateComponents(year: 2022, month: 1, day: 1))!
        let accounts = ["日常银行卡", "电子钱包", "现金", "旅行卡"]
        let categories = ["餐饮", "交通", "购物", "居住", "数码家电", "娱乐", "医疗", "工资"]
        let counterparties = ["城市咖啡", "地铁出行", "社区超市", "线上商城", "房屋服务", "书店", "航空公司", "公司薪资"]
        let currencies = ["CNY", "CNY", "CNY", "HKD", "USD"]
        var rows: [DesktopTransaction] = []
        rows.reserveCapacity(count)
        for index in 0..<count {
            let day = index % 1_360
            let minute = (index * 37) % 1_440
            let date = calendar.date(byAdding: .minute, value: minute, to: calendar.date(byAdding: .day, value: day, to: start)!)!
            let isIncome = index % 47 == 0
            let isRefund = index % 61 == 0
            let kind: DesktopTransactionKind = isIncome ? .income : (isRefund ? .refund : .expense)
            let category = isIncome ? "工资" : categories[index % (categories.count - 1)]
            rows.append(DesktopTransaction(
                id: deterministicUUID(index), occurredAt: date, kind: kind,
                amountMinor: Int64(180 + ((index * 7919) % 240_000)), currencyCode: currencies[index % currencies.count],
                account: accounts[index % accounts.count], category: category,
                counterparty: isIncome ? "公司薪资" : counterparties[index % (counterparties.count - 1)],
                note: index % 9 == 0 ? "测试订单 TEST-\(String(format: "%05d", index))" : ""
            ))
        }
        let now = calendar.startOfDay(for: .now)
        let sample: [(DesktopTransactionKind, Int64, String, String, Date)] = [
            (.expense, 3600, "演示咖啡馆", "商户付款", now),
            (.income, 50000, "演示电子钱包", "账户转入", now),
            (.expense, 12900, "演示书店", "订单付款", now.addingTimeInterval(-86_400)),
            (.income, 12900, "演示书店", "订单退款", now),
            (.expense, 8900, "演示文具店", "第一次付款", now.addingTimeInterval(-172_800)),
            (.expense, 8900, "演示文具店", "第二次付款", now.addingTimeInterval(-86_400)),
            (.income, 8900, "演示文具店", "订单退款", now),
            (.expense, 6700, "演示花店", "订单付款", now.addingTimeInterval(-172_800)),
            (.refund, 6700, "演示花店", "已记过的退款", now.addingTimeInterval(-86_400)),
            (.income, 6700, "演示花店", "订单退款", now)
        ]
        for (offset, item) in sample.enumerated() {
            rows.append(.init(id: deterministicUUID(900_000 + offset), occurredAt: item.4, kind: item.0,
                              amountMinor: item.1, currencyCode: "CNY", account: "演示钱包",
                              category: item.0.title, counterparty: item.2, note: item.3))
        }
        return DesktopLedgerSnapshot(label: "合成测试账本 · 非手机当前数据",
                                     capturedAt: Date(timeIntervalSince1970: 1_798_761_600),
                                     isHistoricalCopy: true, transactions: rows)
    }

    static let reviewCases: [(key: String, rowID: UUID)] = [
        ("book-refund", deterministicUUID(900_003)),
        ("stationery-refund", deterministicUUID(900_006)),
        ("flower-refund", deterministicUUID(900_009)),
        ("wallet-transfer", deterministicUUID(900_001))
    ]

    private static func deterministicUUID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", Int64(index)))!
    }
}
