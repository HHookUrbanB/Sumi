import Foundation

struct CurrencyOption: Identifiable, Hashable {
    let code: String
    let name: String
    let symbol: String

    var id: String { code }

    static let supported: [CurrencyOption] = [
        CurrencyOption(code: "CNY", name: "人民币", symbol: "¥"),
        CurrencyOption(code: "HKD", name: "港币", symbol: "HK$"),
        CurrencyOption(code: "USD", name: "美元", symbol: "$"),
        CurrencyOption(code: "GBP", name: "英镑", symbol: "£"),
        CurrencyOption(code: "EUR", name: "欧元", symbol: "€"),
        CurrencyOption(code: "JPY", name: "日元", symbol: "¥"),
        CurrencyOption(code: "SGD", name: "新加坡元", symbol: "S$"),
        CurrencyOption(code: "CAD", name: "加元", symbol: "C$"),
        CurrencyOption(code: "AUD", name: "澳元", symbol: "A$")
    ]
}
