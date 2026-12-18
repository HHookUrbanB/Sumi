import Foundation
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of a QQ Wallet
/// bill export (preamble, separator, header row, data rows).
struct QQWalletStatementImportTests {
    static let header = "交易时间,交易类型,交易对方,商品,收/支,金额（元）,支付方式,当前状态,交易单号,商户单号,备注"

    static func csv(_ rows: [String], marker: String = "QQ钱包") -> Data {
        let lines = [
            "\(marker)账单明细",
            "QQ号：[0000000000]",
            "起始时间：[2030-01-01 00:00:00] 终止时间：[2030-01-31 23:59:59]",
            "导出类型：[全部]",
            "导出时间：[2030-02-01 10:00:00]",
            "",
            "共\(rows.count)笔记录",
            "收入：0笔0.00元",
            "支出：0笔0.00元",
            "注：",
            "本明细为合成测试数据",
            "",
            "----------------------\(marker)账单明细列表----------------------,,,,,,,,,,",
            header,
        ] + rows
        return Data(("\u{FEFF}" + lines.joined(separator: "\n") + "\n").utf8)
    }

    static let sampleRows = [
        "2030-01-02 10:00:00,收红包,QQ红包,,收入,¥6.66,/,来自合成好友的红包,Q0001\t,M0001\t,/",
        "2030-01-03 10:00:00,发红包,QQ红包,,支出,¥8.88,余额支付,交易成功,Q0002\t,M0002\t,/",
        "2030-01-04 10:00:00,普通支付,合成游戏,,支出,¥30.00,测试银行,交易成功,Q0003\t,M0003\t,/",
        "2030-01-05 10:00:00,提现,,,支出,¥50.00,测试银行,提现成功,Q0004\t,M0004\t,/",
        "2030-01-06 10:00:00,充值,充值服务,,支出,¥20.00,测试银行,充值成功,Q0005\t,M0005\t,/",
        "2030-01-07 10:00:00,转出,QQ余额转账到微信零钱,,支出,¥10.00,余额支付,交易成功,Q0006\t,M0006\t,/",
        "2030-01-08 10:00:00,转入,QQ转账,,收入,¥12.00,/,交易成功,Q0007\t,M0007\t,/",
        "2030-01-09 10:00:00,普通支付,合成商家,,支出,¥5.00,测试银行,支付中,Q0008\t,M0008\t,/",
    ]

    @Test func detectsQQWalletAndLeavesWeChatAlone() throws {
        let statement = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows))
        #expect(statement.sourceID == "qqwallet")
        #expect(statement.rows.count == 8 && statement.errors.isEmpty)
        // The same columns without the QQ marker are still WeChat's.
        let weChat = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows, marker: "微信支付"))
        #expect(weChat.sourceID == "wechat")
        #expect(Set(statement.rows.map(\.fingerprint)).isDisjoint(with: weChat.rows.map(\.fingerprint)))
    }

    @Test func qqWalletInWeChatFreeTextStaysWeChat() throws {
        let rows = Self.sampleRows.prefix(2).map { $0 }
        var lines = WeChatStatementImportTests.preamble(count: rows.count)
        lines[1] = "微信昵称：[QQ钱包账单明细],,,,,,,,,,"
        lines.insert("备注：QQ钱包账单明细列表,,,,,,,,,,", at: 12)
        let data = Data(("\u{FEFF}" + (lines + [Self.header] + rows).joined(separator: "\n") + "\n").utf8)
        #expect(try StatementParserRegistry.parse(data: data).sourceID == "wechat")
    }

    @Test func rowsAreNormalized() throws {
        let rows = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows)).rows
        #expect(rows.map(\.direction) == [.inflow, .outflow, .outflow, .neutral, .neutral, .neutral, .inflow, .outflow])
        #expect(rows.map(\.paymentMethod) == ["QQ钱包余额", "QQ钱包余额", "测试银行", "测试银行", "测试银行", "QQ钱包余额",
                                              "QQ钱包余额", "测试银行"])
        #expect(rows[0].amountMinor == 666 && rows[0].settlement == .settled)
        #expect(QQWalletStatementParser.settlement(for: "来自合成好友中的红包") == .settled)
        #expect(QQWalletStatementParser.settlement(for: "支付中") == .pending)
    }

    @Test func previewSendsMovementsToTransferTypes() throws {
        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.map(\.row.sourceTransactionID) == ["Q0001", "Q0002", "Q0003", "Q0007"])
        #expect(preview.transferTypes.map(\.key) == ["提现|测试银行|", "充值|测试银行|", "转出|QQ钱包余额|"])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["Q0008"])
        #expect(preview.requiredMethodKeys == ["QQ钱包余额", "测试银行"])
    }
}
