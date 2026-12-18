import Foundation

/// Parses the QQ Wallet bill export (QQ钱包账单明细), requested in QQ under
/// 钱包 → 账单 → 导出账单. It is a CSV with WeChat's columns (交易时间,
/// 交易类型, 交易对方, 商品, 收/支, 金额（元）, 支付方式, 当前状态, 交易单号,
/// 商户单号, 备注), so `WeChatStatementParser` reads it; this type holds what
/// differs:
///
/// - Every row is 收入 or 支出, also 提现 (balance → bank card), 充值
///   (bank card → balance) and a transfer of the balance to WeChat 零钱.
///   Those move the user's own money and become neutral, so they can be
///   routed as transfers.
/// - A received red packet's status is "来自<sender>的红包", which is final.
/// - Incoming money has no payment method ("/"): it lands in the QQ balance,
///   as does 余额支付 spending, so both map to one 余额 method.
enum QQWalletStatementParser: StatementParser {
    static let sourceID = "qqwallet"
    static let displayName = "QQ钱包"
    static let balanceMethod = "QQ钱包余额"

    static func canParse(_ text: String) -> Bool {
        WeChatStatementParser.flavor(of: text)?.sourceID == sourceID
    }

    static func parse(_ text: String) throws -> ParsedStatement {
        try WeChatStatementParser.parse(text, flavor: .qqWallet)
    }

    static let movementTypes: Set<String> = ["提现", "充值"]
    static let movementCounterpartyMarkers = ["转账到微信零钱", "转入微信零钱"]

    static func isMovement(type: String, counterparty: String) -> Bool {
        movementTypes.contains(type) || movementCounterpartyMarkers.contains { counterparty.contains($0) }
    }

    static func paymentMethod(_ method: String, direction: StatementDirection) -> String {
        if method == "余额支付" || method == "余额" { return balanceMethod }
        if method.isEmpty && direction == .inflow { return balanceMethod }
        return method
    }

    static func settlement(for status: String) -> StatementSettlement {
        if status.hasPrefix("来自") && status.hasSuffix("红包") { return .settled }
        return WeChatStatementParser.settlement(for: status)
    }
}
