import Compression
import Foundation
import SwiftData
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of a WeChat Pay
/// bill export (preamble, separator, header row, data rows).
struct WeChatStatementImportTests {
    static let header = "交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注"

    static func preamble(count: Int) -> [String] {
        [
            "微信支付账单明细,,,,,,,,,,",
            "微信昵称：[合成用户],,,,,,,,,,",
            "起始时间：[2030-01-01 00:00:00] 终止时间：[2030-01-31 23:59:59],,,,,,,,,,",
            "导出类型：[全部],,,,,,,,,,",
            "导出时间：[2030-02-01 10:00:00],,,,,,,,,,",
            ",,,,,,,,,,",
            "共\(count)笔记录,,,,,,,,,,",
            "收入：1笔 100.00元,,,,,,,,,,",
            "支出：3笔 50.00元,,,,,,,,,,",
            "中性交易：2笔 30.00元,,,,,,,,,,",
            "注：,,,,,,,,,,",
            "1. 本明细为合成测试数据。,,,,,,,,,,",
            ",,,,,,,,,,",
            "----------------------微信支付账单明细列表--------------------,,,,,,,,,,",
        ]
    }

    static let sampleRows = [
        "2030-01-03 12:30:05,商户消费,合成咖啡馆,\"拿铁,大杯\",支出,¥32.50,零钱,支付成功,W0001\t,M0001\t,/",
        "2030-01-04 09:00:00,转账,合成朋友,转账备注:合成,收入,¥100.00,/,已存入零钱,W0002\t,/,/",
        "2030-01-05 18:20:00,扫二维码付款,合成小店,收款方备注:二维码收款,支出,¥18.00,测试银行(0000),已全额退款,W0003\t,/,/",
        "2030-01-06 08:00:00,零钱提现,测试银行(0000),/,/,¥20.00,零钱,提现已到账,W0004\t,/,服务费¥0.02",
        "2030-01-07 10:10:10,退款,合成小店,/,收入,¥18.00,测试银行(0000),已全额退款,W0005\t,/,/",
        "2030-01-08 10:10:10,转账,合成朋友,/,支出,¥5.00,零钱,对方已退还,W0006\t,/,/",
        "2030-01-09 10:10:10,商户消费,合成超市,/,支出,¥9.90,零钱,支付中,W0007\t,/,/",
        "2030-01-10 10:10:10,转入零钱通-来自零钱,/,/,/,¥10.00,零钱,支付成功,W0008\t,/,/",
        "2030-01-11 10:10:10,商户消费,合成超市,/,支出,abc,零钱,支付成功,W0009\t,/,/",
    ]

    static func csv(_ rows: [String], bom: Bool = true) -> Data {
        Data(((bom ? "\u{FEFF}" : "") + (preamble(count: rows.count) + [header] + rows).joined(separator: "\n") + "\n").utf8)
    }

    @Test func parsesCSVExport() throws {
        let statement = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows))
        #expect(statement.sourceID == "wechat")
        #expect(statement.rows.count == 8)
        #expect(statement.errors.map(\.line) == [24])

        let coffee = try #require(statement.rows.first)
        #expect(coffee.amountMinor == 3_250)
        #expect(coffee.direction == .outflow)
        #expect(coffee.note == "拿铁,大杯")
        #expect(coffee.paymentMethod == "零钱")
        #expect(coffee.fingerprint == "wechat|W0001")
        #expect(coffee.sourceCategory == "商户消费")
        #expect(coffee.line == 16)

        let income = statement.rows[1]
        #expect(income.direction == .inflow && income.paymentMethod == "" && income.status == "已存入零钱")
        let withdrawal = statement.rows[3]
        #expect(withdrawal.direction == .neutral && withdrawal.note == "服务费¥0.02" && withdrawal.counterparty == "测试银行(0000)")
        #expect(statement.rows[7].counterparty == "")
    }

    @Test func statusesAreClassifiedForWeChatWording() {
        for status in ["支付成功", "已转账", "对方已收钱", "朋友已收钱", "已存入零钱", "提现已到账", "已全额退款", "已退款(￥5.00)", "充值完成"] {
            #expect(WeChatStatementParser.settlement(for: status) == .settled, "\(status)")
        }
        for status in ["对方已退还", "已退回", "支付失败", "已关闭"] {
            #expect(WeChatStatementParser.settlement(for: status) == .failed, "\(status)")
        }
        for status in ["支付中", "提现中", "等待对方收款", "待领取", "", "未知"] {
            #expect(WeChatStatementParser.settlement(for: status) == .pending, "\(status)")
        }
    }

    @Test func previewUsesSharedRules() throws {
        let statement = try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows))
        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.csv", existingFingerprints: ["wechat|W0002"])
        #expect(preview.incomeExpenseRows.map(\.row.sourceTransactionID) == ["W0001", "W0003", "W0005"])
        #expect(preview.incomeExpenseRows.map(\.kind) == [.expense, .expense, .refund])
        #expect(preview.transferRows.map(\.transferTypeKey) == ["零钱提现|零钱|", "转入零钱通-来自零钱|零钱|"])
        #expect(preview.duplicateRows.map(\.row.sourceTransactionID) == ["W0002"])
        #expect(preview.skippedRows.map(\.row.sourceTransactionID) == ["W0006"])
        #expect(preview.uncertainRows.map(\.row.sourceTransactionID) == ["W0007"])
        #expect(preview.requiredMethodKeys == ["零钱", "测试银行(0000)"])
    }

    @MainActor
    @Test func commitsThroughTheSamePipeline() throws {
        let schema = Schema([Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self,
                             ImportBatch.self, ImportAccountMapping.self, ImportTransferMapping.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let ledger = Ledger(name: "合成账本")
        let wallet = Account(name: "合成零钱", kind: .digitalWallet, currencyCode: "CNY")
        let bank = Account(name: "合成银行卡", kind: .bank, currencyCode: "CNY")
        let fund = Account(name: "合成零钱通", kind: .digitalWallet, currencyCode: "CNY")
        context.insert(ledger); [wallet, bank, fund].forEach(context.insert); try context.save()

        let preview = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows)),
                                                    fileName: "synthetic.csv", existingFingerprints: [])
        let result = try StatementImportService.commit(
            preview, ledgerID: ledger.id, accountByMethod: ["零钱": wallet.id, "测试银行(0000)": bank.id, "": wallet.id],
            transferRoutes: ["零钱提现|零钱|": .init(fromAccountID: wallet.id, toAccountID: bank.id)],
            applyCategorySuggestions: false, context: context)
        #expect(result.inserted == 5) // 3 expense/refund + 1 income + 1 withdrawal
        let rows = try context.fetch(FetchDescriptor<SumiTransaction>())
        let withdrawal = try #require(rows.first { $0.sourceFingerprint == "wechat|W0004" })
        #expect(withdrawal.kind == .transfer && withdrawal.accountID == wallet.id && withdrawal.destinationAccountID == bank.id)
        #expect(rows.first { $0.sourceFingerprint == "wechat|W0002" }?.kind == .income)
        #expect(try StatementImportService.savedMappings(sourceID: "wechat", context: context).accounts["零钱"] == wallet.id)
        #expect(try StatementImportService.savedMappings(sourceID: "alipay", context: context).accounts.isEmpty)

        let again = StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: Self.csv(Self.sampleRows, bom: false)),
            fileName: "synthetic.csv", existingFingerprints: try StatementImportService.existingFingerprints(in: context))
        #expect(again.incomeExpenseRows.isEmpty)
        #expect(again.transferRows.map(\.row.sourceTransactionID) == ["W0008"])
    }

    // MARK: - xlsx

    @Test func parsesXLSXExportWithSharedAndInlineStrings() throws {
        let lines = Self.preamble(count: 3) + [Self.header] + Array(Self.sampleRows.prefix(3))
        let table = lines.map(CSVLine.split)
        let data = try SyntheticXLSX.make(rows: table, numericTimeRow: 15, deflate: true)
        #expect(XLSXReader.isXLSX(data))
        let statement = try StatementParserRegistry.parse(data: data)
        #expect(statement.sourceID == "wechat")
        #expect(statement.errors.isEmpty)
        #expect(statement.rows.map(\.sourceTransactionID) == ["W0001", "W0002", "W0003"])
        #expect(statement.rows[0].note == "拿铁,大杯")
        #expect(statement.rows[0].amountMinor == 3_250)
        // Row 16 stored its time as an Excel serial number; it must equal the text form.
        let csvStatement = try StatementParserRegistry.parse(data: Self.csv(Array(Self.sampleRows.prefix(3))))
        #expect(statement.rows.map(\.occurredAt) == csvStatement.rows.map(\.occurredAt))
        #expect(statement.rows.map(\.fingerprint) == csvStatement.rows.map(\.fingerprint))

        let stored = try SyntheticXLSX.make(rows: table, numericTimeRow: nil, deflate: false)
        #expect(try StatementParserRegistry.parse(data: stored).rows.count == 3)
    }

    @Test func brokenXLSXIsRejected() {
        var data = Data([0x50, 0x4B, 0x03, 0x04]); data.append(Data(repeating: 0, count: 64))
        #expect(throws: StatementImportError.unreadableSpreadsheet) { try StatementParserRegistry.parse(data: data) }
    }

    @Test func excelSerialDates() {
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let date = XLSXReader.date(fromSerial: "47120.5", timeZone: shanghai)
        #expect(date == WeChatStatementParser.parseDate("2029-01-02 12:00:00"))
        #expect(XLSXReader.date(fromSerial: "abc", timeZone: shanghai) == nil)
    }
}

/// Builds a minimal .xlsx in memory: shared strings for most cells, one
/// inline-string cell, and optionally a numeric (serial) time cell.
enum SyntheticXLSX {
    static func make(rows: [[String]], numericTimeRow: Int?, deflate: Bool) throws -> Data {
        var shared: [String] = []
        var index: [String: Int] = [:]
        func sharedIndex(_ text: String) -> Int {
            if let i = index[text] { return i }
            shared.append(text); index[text] = shared.count - 1
            return shared.count - 1
        }
        var sheet = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>"#
        for (r, row) in rows.enumerated() {
            let rowNumber = r + 1
            sheet += "<row r=\"\(rowNumber)\">"
            for (c, text) in row.enumerated() where !text.isEmpty {
                let ref = String(UnicodeScalar(UInt8(65 + c))) + "\(rowNumber)"
                if c == 0, rowNumber == numericTimeRow, let serial = serial(text) {
                    sheet += "<c r=\"\(ref)\" s=\"1\"><v>\(serial)</v></c>"
                } else if c == 2 && rowNumber > 15 {
                    sheet += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(escape(text))</t></is></c>"
                } else {
                    sheet += "<c r=\"\(ref)\" t=\"s\"><v>\(sharedIndex(text))</v></c>"
                }
            }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"
        let strings = #"<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
            + shared.map { "<si><t xml:space=\"preserve\">\(escape($0))</t></si>" }.joined() + "</sst>"
        let workbook = #"<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="合成" sheetId="1" r:id="rId1"/></sheets></workbook>"#
        let rels = #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/data.xml"/></Relationships>"#
        return try zip([
            ("[Content_Types].xml", #"<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>"#),
            ("xl/workbook.xml", workbook),
            ("xl/_rels/workbook.xml.rels", rels),
            ("xl/sharedStrings.xml", strings),
            ("xl/worksheets/data.xml", sheet),
        ], deflate: deflate)
    }

    /// "2030-01-03 12:30:05" → Excel serial in Asia/Shanghai.
    private static func serial(_ text: String) -> String? {
        guard let date = AlipayStatementParser.parseDate(text) else { return nil }
        let wallClock = date.timeIntervalSince1970 + Double(TimeZone(identifier: "Asia/Shanghai")!.secondsFromGMT(for: date))
        return String(format: "%.10f", (wallClock + 2_209_161_600) / 86_400)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func zip(_ files: [(String, String)], deflate: Bool) throws -> Data {
        var out = Data(); var central = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        func le32(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]) }
        for (name, text) in files {
            let raw = Data(text.utf8)
            let payload = deflate ? try compress(raw) : raw
            let method = deflate ? 8 : 0
            let offset = out.count
            let nameData = Data(name.utf8)
            let local: [Data] = [le32(0x0403_4B50), le16(20), le16(0), le16(method), le16(0), le16(0), le32(0),
                                 le32(payload.count), le32(raw.count), le16(nameData.count), le16(0), nameData, payload]
            local.forEach { out.append($0) }
            let entry: [Data] = [le32(0x0201_4B50), le16(20), le16(20), le16(0), le16(method), le16(0), le16(0), le32(0),
                                 le32(payload.count), le32(raw.count), le16(nameData.count), le16(0), le16(0), le16(0),
                                 le16(0), le32(0), le32(offset), nameData]
            entry.forEach { central.append($0) }
        }
        let centralOffset = out.count
        out.append(central)
        let end: [Data] = [le32(0x0605_4B50), le16(0), le16(0), le16(files.count), le16(files.count),
                           le32(central.count), le32(centralOffset), le16(0)]
        end.forEach { out.append($0) }
        return out
    }

    private static func compress(_ data: Data) throws -> Data {
        var output = Data(count: data.count + 1024)
        let written = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, data.count + 1024,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw StatementImportError.unreadableSpreadsheet }
        return output.prefix(written)
    }
}
