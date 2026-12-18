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
        return DesktopLedgerSnapshot(label: "合成测试账本 · 非手机当前数据",
                                     capturedAt: Date(timeIntervalSince1970: 1_798_761_600),
                                     isHistoricalCopy: true, transactions: rows)
    }

    private static func deterministicUUID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", Int64(index)))!
    }
}
