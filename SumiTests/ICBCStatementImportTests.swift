import Foundation
import Testing
@testable import Sumi

/// All content below is synthetic and only mimics the layout of ICBC's
/// 历史明细（电子版）PDFs: a ruled table drawn sideways on a page with
/// /Rotate 90, glyph-number codes with a ToUnicode map, a stamp printed over
/// the table and totals under it.
struct ICBCStatementImportTests {
    static let debitHeader = ["交易日期", "账号", "储种", "序号", "币种", "钞汇", "摘要", "地区", "收入/支出金额", "余额", "对方户名", "对方账号", "渠道"]
    static let creditHeader = ["入账日期", "交易卡号", "收支", "交易币种", "交易金额", "入账币种", "入账金额", "账户余额", "对方户名", "对方账号", "摘要", "交易场所"]

    static func debit(_ time: String, _ summary: String, _ amount: String, _ balance: String, _ counterparty: String = "（空）",
                      currency: String = "人民币", kind: String = "活期", otherAccount: String = "（空）") -> [String] {
        ["2030-01-02\n\(time)", "0000000000000000001", kind, "00000", currency, "钞", summary, "0000", amount, balance, counterparty, otherAccount, "快捷支付"]
    }

    static func credit(_ time: String, _ side: String, _ summary: String, _ charged: (String, String), _ posted: (String, String),
                       _ counterparty: String, _ place: String) -> [String] {
        ["2030-02-03\n\(time)", "0000000000000002", side, charged.0, charged.1, posted.0, posted.1, "0.00", counterparty, "", summary, place]
    }

    static func debitPDF(_ rows: [[String]], count: Int? = nil, out: String, in inflow: String) -> Data {
        SyntheticICBCPDF.make(title: "中国工商银行借记账户历史明细（电子版）",
                              holder: "卡号 0000000000000001234 户名：张三 起止日期：2030-01-01 — 2030-01-31",
                              pages: [[debitHeader] + rows],
                              footer: "本页交易笔数：\(count ?? rows.count)", totals: "本页支出算术合计：\(out) 本页收入算术合计：\(inflow)")
    }

    @Test func parsesDebitCardRows() throws {
        let rows = [
            Self.debit("08:00:00", "消费", "-12.50", "987.50", "合成便利店"),
            Self.debit("08:00:00", "消费", "-12.50", "975.00", "合成便利店"),
            Self.debit("09:00:00", "退款", "+12.50", "987.50", "合成便利店"),
            Self.debit("10:00:00", "利息", "+1.00", "988.50"),
            Self.debit("11:00:00", "张三支付宝\n转账", "+100.00", "1,088.50", "张三"),
            Self.debit("12:00:00", "个人购汇", "+20.00", "20.00", "张三", currency: "美元"),
            Self.debit("13:00:00", "数字人民币\n消费(合成", "-5.00", "1,083.50", "张三"),
            Self.debit("14:00:00", "汇款冲正", "+3.00", "1,086.50", "李四"),
            Self.debit("15:00:00", "开户", "+0.00", "0.00"),
            Self.debit("16:00:00", "部提", "-50.00", "0.00", kind: "定期"),
        ]
        let statement = try StatementParserRegistry.parse(data: Self.debitPDF(rows, out: "80.00", in: "136.50"))
        #expect(statement.sourceID == "icbc")
        #expect(statement.errors.isEmpty)
        try #require(statement.rows.count == 10)
        let parsed = statement.rows
        #expect(parsed.map(\.direction) == [.outflow, .outflow, .inflow, .inflow, .neutral, .neutral, .outflow, .inflow, .neutral, .neutral])
        #expect(parsed[0].amountMinor == 1_250 && parsed[0].counterparty == "合成便利店")
        #expect(parsed[0].paymentMethod == "工商银行储蓄卡(1234)")
        #expect(parsed[5].paymentMethod == "工商银行储蓄卡(1234) USD" && parsed[5].currencyCode == "USD")
        #expect(parsed[6].counterparty == "合成")
        #expect(parsed[9].paymentMethod == "工商银行定期存款(1234)")
        // The holder's name never becomes part of a remembered type.
        #expect(parsed.allSatisfy { !$0.note.contains("张三") })
        // Equal purchases in one second differ in the balance after them.
        #expect(Set(parsed.map(\.fingerprint)).count == 10)

        let preview = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf", existingFingerprints: [])
        #expect(preview.incomeExpenseRows.map(\.kind) == [.expense, .expense, .refund, .income, .expense])
        #expect(preview.uncertainRows.map(\.row.note) == ["汇款冲正"])
        #expect(preview.skippedRows.count == 1)
        #expect(preview.transferTypes.map(\.key).sorted() == [
            "外汇买卖|工商银行储蓄卡(1234) USD|转入", "定期存取|工商银行定期存款(1234)|转出", "本人转账|工商银行储蓄卡(1234)|转入 支付宝转账",
        ].sorted())
        let again = StatementPreviewBuilder.build(statement, fileName: "synthetic.pdf", existingFingerprints: Set(parsed.map(\.fingerprint)))
        #expect(again.newRows.isEmpty)
    }

    @Test func parsesCreditCardRows() throws {
        let yuan = "人民币"
        let rows = [
            Self.credit("08:00:00", "借", "消费", (yuan, "30.00"), (yuan, "30.00"), "", "支付宝-合成餐厅"),
            Self.credit("09:00:00", "借", "消费", ("港币", "100.00"), (yuan, "92.00"), "", "SYNTHETIC SHOP"),
            Self.credit("10:00:00", "贷", "转帐收入", (yuan, "50.00"), (yuan, "50.00"), "", "财付通"),
            Self.credit("11:00:00", "贷", "转帐", ("美元", "8.00"), ("美元", "8.00"), "张三", "手机银行"),
            Self.credit("12:00:00", "贷", "退货", (yuan, "30.00"), (yuan, "30.00"), "", "支付宝-合成餐厅"),
        ]
        let pdf = SyntheticICBCPDF.make(title: "中国工商银行信用卡历史明细（电子版）",
                                        holder: "卡号: 0000000000005678 户名：张三 起止日期：2030-01-01 — 2030-02-28",
                                        pages: [[Self.creditHeader] + rows], footer: "本页交易笔数：5",
                                        totals: "本页支出算术合计：130.00 本页收入算术合计：88.00")
        let statement = try StatementParserRegistry.parse(data: pdf)
        #expect(statement.errors.isEmpty)
        try #require(statement.rows.count == 5)
        #expect(statement.rows.map(\.direction) == [.outflow, .outflow, .neutral, .neutral, .inflow])
        #expect(statement.rows.map(\.amountMinor) == [3_000, 9_200, 5_000, 800, 3_000])
        #expect(statement.rows[1].currencyCode == "CNY" && statement.rows[1].note == "消费 · 港币 100.00")
        #expect(statement.rows[0].counterparty == "支付宝-合成餐厅" && statement.rows[0].paymentMethod == "工商银行信用卡(5678)")
        #expect(statement.rows[2].sourceCategory == "信用借还" && statement.rows[2].itemDescription == "转入 微信")
        // Two rows went through Alipay, whose own bill lists them as well.
        #expect(statement.notice?.contains("2 笔") == true)
        #expect(StatementPreviewBuilder.build(statement, fileName: "x", existingFingerprints: []).notice == statement.notice)
    }

    @Test func ownNamePaymentsAreToldApartByTheOtherAccount() throws {
        let rows = [
            Self.debit("08:00:00", "银联入账", "+1.00", "1.00", "张三", otherAccount: "1000****\n0001"),
            Self.debit("09:00:00", "银联入账", "+2.00", "3.00", "张三", otherAccount: "2000****0002"),
            Self.debit("10:00:00", "银联入账", "+3.00", "6.00", "张三", otherAccount: "1000****0001"),
            Self.debit("11:00:00", "银联入账", "+4.00", "10.00", "张三"),
            Self.debit("12:00:00", "支付宝转账", "+5.00", "15.00", "张三", otherAccount: "3000****0003"),
            Self.debit("13:00:00", "消费", "-6.00", "9.00", "合成便利店", otherAccount: "4000****0004"),
        ]
        let statement = try StatementParserRegistry.parse(data: Self.debitPDF(rows, out: "6.00", in: "15.00"))
        #expect(statement.errors.isEmpty)
        let preview = StatementPreviewBuilder.build(statement, fileName: "x", existingFingerprints: [])
        let card = "工商银行储蓄卡(1234)"
        #expect(preview.transferRows.map(\.transferTypeKey) == [
            "本人转账（对方尾号 0001）|\(card)|转入 银联入账", "本人转账（对方尾号 0002）|\(card)|转入 银联入账",
            "本人转账（对方尾号 0001）|\(card)|转入 银联入账", "本人转账|\(card)|转入 银联入账",
            "本人转账|\(card)|转入 支付宝转账",
        ])
        // Rows recorded before the number was read must still be recognised.
        let blank = rows.map { row in row.enumerated().map { $0.offset == 11 ? "（空）" : $0.element } }
        let before = try StatementParserRegistry.parse(data: Self.debitPDF(blank, out: "6.00", in: "15.00"))
        #expect(before.rows.map(\.fingerprint) == statement.rows.map(\.fingerprint))
        #expect(ICBCStatementParser.accountTail("合成账户") == nil && ICBCStatementParser.accountTail("123") == nil)
    }

    @Test func reportsWhatItCannotReadOrReconcile() throws {
        let rows = [
            Self.debit("08:00:00", "消费", "12.50", "0.00", "合成便利店"),
            Self.debit("09:00:00", "消费", "-1.00", "0.00", "合成便利店", currency: "合成币"),
            Self.debit("10:00:00", "消费", "-2.00", "0.00", "合成便利店"),
        ]
        let unreadable = try StatementParserRegistry.parse(data: Self.debitPDF(rows, out: "15.50", in: "0.00"))
        #expect(unreadable.rows.map(\.amountMinor) == [200])
        #expect(unreadable.errors.map(\.line) == [1, 2])
        let missingRow = try StatementParserRegistry.parse(data: Self.debitPDF([rows[2]], count: 2, out: "2.00", in: "0.00"))
        #expect(missingRow.errors.map(\.message) == ["第 1 页写明有 2 笔交易，实际读到 1 笔，请核对这一页"])
        let wrongTotal = try StatementParserRegistry.parse(data: Self.debitPDF([rows[2]], out: "3.00", in: "0.00"))
        #expect(wrongTotal.errors.count == 1)
    }

    @Test func recognisesTheHolderAndPlatforms() {
        #expect(ICBCStatementParser.isHolder("ZHANG SAN", name: "张三"))
        #expect(ICBCStatementParser.isHolder("San Zhang", name: "张三"))
        #expect(!ICBCStatementParser.isHolder("李四", name: "张三"))
        func kind(_ summary: String, _ counterparty: String, inflow: Bool) -> ICBCStatementParser.Kind {
            ICBCStatementParser.classify(summary: summary, counterparty: counterparty, place: "", isOwn: false, isInflow: inflow,
                                         isTimeDeposit: false, isCredit: false)
        }
        #expect(kind("银联入账", "财付通支付科技有限公司", inflow: true) == .movement("钱包提现"))
        #expect(kind("银联入账", "合成科技有限公司", inflow: true) == .income(""))
        #expect(kind("充值", "合成用品馆", inflow: false) == .spending)
        #expect(kind("还款", "合成金融", inflow: false) == .movement("信用借还"))
        #expect(ICBCStatementParser.otherSide(of: "钱包提现", summary: "银联入账", counterparty: "财付通支付科技有限公司", place: "") == "微信")
    }

    @Test func otherICBCDocumentsAreNotRecognised() {
        let other = SyntheticICBCPDF.make(title: "合成银行历史明细", holder: "卡号 0000000000000001234 户名：张三 起止日期：2030-01-01",
                                          pages: [[Self.debitHeader]], footer: "", totals: "")
        #expect(throws: StatementImportError.unknownSource) { try StatementParserRegistry.parse(data: other) }
    }

    @Test func readsToUnicodeMaps() {
        let map = PDFTableExtractor.unicodeMap("""
            1 begincodespacerange <0000> <FFFF> endcodespacerange
            1 beginbfchar <0003> <4E2D> endbfchar
            2 beginbfrange <0010> <0012> <0041> <0020> <0021> [<5DE5> <00410042>] endbfrange
            """)
        #expect(map == [0x03: "中", 0x10: "A", 0x11: "B", 0x12: "C", 0x20: "工", 0x21: "AB"])
    }

    @Test func unicodeRangesCarryIntoTheWholeDestination() {
        let map = PDFTableExtractor.unicodeMap("""
            4 beginbfrange <0001> <0002> <4EFF> <0003> <0004> <0041FFFF> <0005> <0006> <D83DDFFF> <0007> <0008> <FFFF> endbfrange
            """)
        #expect(map[1] == "\u{4EFF}" && map[2] == "\u{4F00}")
        #expect(map[4] == "\u{42}\u{0}")
        #expect(map[5] == "\u{1F7FF}" && map[6] == "\u{1F800}")
        #expect(map[8] == "\u{FFFD}")
    }

    @Test func rowsWithUndecodableTextGoToReview() throws {
        // "缺" has no entry in the ToUnicode map.
        let rows = [
            Self.debit("08:00:00", "网转", "+10.00", "10.00", "张缺"),
            Self.debit("09:00:00", "网缺", "-10.00", "0.00", "合成便利店"),
            Self.debit("10:00:00", "消费", "-1.00", "-1.00", "合成便利店", kind: "缺期"),
            Self.debit("11:00:00", "消费", "-2.00", "-3.00", "合成便利店"),
        ]
        func preview(_ rows: [[String]], name: String = "张三", header: [String] = Self.debitHeader) throws -> StatementPreview {
            let pdf = SyntheticICBCPDF.make(title: "中国工商银行借记账户历史明细（电子版）",
                                            holder: "卡号 0000000000000001234 户名：\(name) 起止日期：2030-01-01 — 2030-01-31",
                                            pages: [[header] + rows], footer: "本页交易笔数：\(rows.count)", totals: "", unmapped: "缺")
            return StatementPreviewBuilder.build(try StatementParserRegistry.parse(data: pdf), fileName: "x", existingFingerprints: [])
        }
        let damaged = try preview(rows)
        #expect(damaged.errors.isEmpty)
        #expect(damaged.uncertainRows.map(\.row.line) == [1, 2, 3])
        #expect(damaged.newRows.map(\.row.amountMinor) == [200])
        // A damaged holder name or heading affects every row.
        #expect(try preview([rows[3]], name: "张缺").newRows.isEmpty)
        #expect(try preview([rows[3]], header: Self.debitHeader.map { $0 == "储种" ? "储缺" : $0 }).newRows.isEmpty)
    }

    @Test func undecodableTextFromAnySourceGoesToReview() {
        func disposition(counterparty: String = "", method: String = "", category: String = "") -> StatementRowDisposition {
            let row = StatementRow(line: 1, occurredAt: Date(timeIntervalSince1970: 0), amountMinor: 1, currencyCode: "CNY",
                                   direction: .inflow, counterparty: counterparty, note: "", sourceCategory: category,
                                   paymentMethod: method, status: "", sourceTransactionID: "T", fingerprint: "x|T", settlement: .settled)
            return StatementPreviewBuilder.build(ParsedStatement(sourceID: "x", sourceName: "x", rows: [row], errors: []),
                                                 fileName: "x", existingFingerprints: []).rows[0].disposition
        }
        let review = StatementRowDisposition.uncertain(StatementRow.unreadableTextReason)
        #expect(disposition() == .new)
        #expect(disposition(counterparty: "合\u{FFFD}") == review)
        #expect(disposition(method: "\u{FFFD}") == review)
        #expect(disposition(category: "退\u{FFFD}") == review)
    }
}

/// Writes a landscape table sideways on portrait pages with /Rotate 90. Text
/// uses made-up glyph numbers that only the ToUnicode map explains.
enum SyntheticICBCPDF {
    static func make(title: String, holder: String, pages: [[[String]]], footer: String, totals: String,
                     unmapped: String = "") -> Data {
        var glyphs: [UInt16: Int] = [:]
        // (x, y) as displayed on the 842 × 595 page.
        func text(_ string: String, x: Double, y: Double) -> String {
            let hex = string.utf16.map { unit -> String in
                if glyphs[unit] == nil { glyphs[unit] = glyphs.count + 1 }
                return String(format: "%04X", glyphs[unit]!)
            }.joined()
            return "BT\n/F1 7 Tf\n0 1 -1 0 \(595 - y) \(x) Tm\n<\(hex)> Tj\nET\n"
        }
        let streams = pages.map { rows -> String in
            var content = text(title, x: 300, y: 570) + text(holder, x: 30, y: 550)
            var top = 530.0
            for row in rows {
                for (column, cell) in row.enumerated() {
                    content += "\(595 - top) \(30 + column * 60) 24 60 re\nS\n"
                    for (line, part) in cell.components(separatedBy: "\n").enumerated() {
                        content += text(part, x: Double(33 + column * 60), y: top - 9 - Double(line) * 9)
                    }
                }
                top -= 24
            }
            // Printed across the first data row, starting inside a cell.
            content += text("中国工商银行 00000000 2030-03-01 00:00:00 0A0B0C0D", x: 95, y: 530 - 24 - 12)
            return content + text(footer, x: 30, y: 60) + text(totals, x: 30, y: 40)
        }
        for unit in unmapped.utf16 { glyphs[unit] = nil }
        let map = "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n\(glyphs.count) beginbfchar\n"
            + glyphs.map { String(format: "<%04X> <%04X>\n", $0.value, $0.key) }.joined() + "endbfchar\n"
        var objects: [String] = []
        let kids = (0..<streams.count).map { "\(6 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(streams.count) >>")
        objects.append("<< /Type /Font /Subtype /Type0 /BaseFont /SyntheticSong /Encoding /Identity-H /DescendantFonts [4 0 R] /ToUnicode 5 0 R >>")
        objects.append("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /SyntheticSong /DW 1000 >>")
        objects.append("<< /Length \(map.utf8.count) >>\nstream\n\(map)\nendstream")
        for (index, stream) in streams.enumerated() {
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Rotate 90 /Resources << /Font << /F1 3 0 R >> >> /Contents \(7 + index * 2) 0 R >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
