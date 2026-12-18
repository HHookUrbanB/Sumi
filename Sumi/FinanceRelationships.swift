import Foundation
import SwiftData
import SwiftUI

enum LoanDirection: String, Codable, CaseIterable, Identifiable {
    case borrowed, lent
    var id: String { rawValue }
    var title: String { self == .borrowed ? "借入" : "借出" }
}

@Model final class LoanCase {
    @Attribute(.unique) var id: UUID
    var directionRawValue: String
    var counterparty: String
    var currencyCode: String
    var principalMinor: Int64
    var settledPrincipalMinor: Int64
    var ledgerID: UUID
    var cashAccountID: UUID
    var positionAccountID: UUID
    var principalTransactionID: UUID
    var occurredAt: Date
    var note: String
    var isCancelled: Bool
    init(id: UUID = UUID(), direction: LoanDirection, counterparty: String, currencyCode: String,
         principalMinor: Int64, ledgerID: UUID, cashAccountID: UUID, positionAccountID: UUID,
         principalTransactionID: UUID, occurredAt: Date, note: String = "") {
        self.id = id; directionRawValue = direction.rawValue; self.counterparty = counterparty
        self.currencyCode = currencyCode; self.principalMinor = principalMinor; settledPrincipalMinor = 0
        self.ledgerID = ledgerID; self.cashAccountID = cashAccountID; self.positionAccountID = positionAccountID
        self.principalTransactionID = principalTransactionID; self.occurredAt = occurredAt
        self.note = note; isCancelled = false
    }
    var direction: LoanDirection { LoanDirection(rawValue: directionRawValue) ?? .borrowed }
    var outstandingPrincipalMinor: Int64 { max(0, principalMinor - settledPrincipalMinor) }
}

@Model final class LoanPayment {
    @Attribute(.unique) var id: UUID
    var caseID: UUID
    var principalMinor: Int64
    var interestMinor: Int64
    var principalTransactionID: UUID
    var interestTransactionID: UUID?
    var occurredAt: Date
    var note: String
    var isReversed: Bool
    init(id: UUID = UUID(), caseID: UUID, principalMinor: Int64, interestMinor: Int64,
         principalTransactionID: UUID, interestTransactionID: UUID?, occurredAt: Date, note: String = "") {
        self.id = id; self.caseID = caseID; self.principalMinor = principalMinor; self.interestMinor = interestMinor
        self.principalTransactionID = principalTransactionID; self.interestTransactionID = interestTransactionID
        self.occurredAt = occurredAt; self.note = note; isReversed = false
    }
}

enum RecoveryLinkKind: String, Codable, CaseIterable, Identifiable {
    case refund, reimbursement
    var id: String { rawValue }
    var title: String { self == .refund ? "退款" : "报销" }
}

/// Evidence relationship only. It never rewrites either source transaction.
@Model final class RecoveryLink {
    @Attribute(.unique) var id: UUID
    var kindRawValue: String
    var originalTransactionID: UUID
    var recoveryTransactionID: UUID
    var allocatedMinor: Int64
    var currencyCode: String
    var note: String
    var createdAt: Date
    init(id: UUID = UUID(), kind: RecoveryLinkKind, originalTransactionID: UUID,
         recoveryTransactionID: UUID, allocatedMinor: Int64, currencyCode: String,
         note: String = "", createdAt: Date = .now) {
        self.id = id; kindRawValue = kind.rawValue; self.originalTransactionID = originalTransactionID
        self.recoveryTransactionID = recoveryTransactionID; self.allocatedMinor = allocatedMinor
        self.currencyCode = currencyCode; self.note = note; self.createdAt = createdAt
    }
    var kind: RecoveryLinkKind { RecoveryLinkKind(rawValue: kindRawValue) ?? .refund }
}

@Model final class CommuteTemplate {
    @Attribute(.unique) var id: UUID
    var name: String
    var outboundCounterparty: String
    var returnCounterparty: String
    var outboundAmountMinor: Int64
    var returnAmountMinor: Int64
    var currencyCode: String
    var ledgerID: UUID
    var accountID: UUID
    var categoryID: UUID?
    var outboundHour: Int
    var outboundMinute: Int
    var returnHour: Int
    var returnMinute: Int
    var isArchived: Bool
    init(id: UUID = UUID(), name: String, outboundCounterparty: String, returnCounterparty: String,
         outboundAmountMinor: Int64, returnAmountMinor: Int64, currencyCode: String,
         ledgerID: UUID, accountID: UUID, categoryID: UUID? = nil,
         outboundHour: Int = 8, outboundMinute: Int = 0, returnHour: Int = 18, returnMinute: Int = 0) {
        self.id = id; self.name = name; self.outboundCounterparty = outboundCounterparty
        self.returnCounterparty = returnCounterparty; self.outboundAmountMinor = outboundAmountMinor
        self.returnAmountMinor = returnAmountMinor; self.currencyCode = currencyCode
        self.ledgerID = ledgerID; self.accountID = accountID; self.categoryID = categoryID
        self.outboundHour = outboundHour; self.outboundMinute = outboundMinute
        self.returnHour = returnHour; self.returnMinute = returnMinute; isArchived = false
    }
}

@Model final class CommutePosting {
    @Attribute(.unique) var id: UUID
    var templateID: UUID
    var outboundTransactionID: UUID
    var returnTransactionID: UUID
    var postedAt: Date
    var isReversed: Bool
    init(id: UUID = UUID(), templateID: UUID, outboundTransactionID: UUID,
         returnTransactionID: UUID, postedAt: Date = .now, isReversed: Bool = false) {
        self.id = id; self.templateID = templateID; self.outboundTransactionID = outboundTransactionID
        self.returnTransactionID = returnTransactionID; self.postedAt = postedAt; self.isReversed = isReversed
    }
}

enum FinanceRelationshipError: LocalizedError {
    case invalidAmount, currencyMismatch, overAllocation, invalidTransactionKind, duplicateLink, missingTransaction, hasPayments
    var errorDescription: String? {
        switch self {
        case .invalidAmount: "金额必须大于零，且本金不能超过尚未结清金额。"
        case .currencyMismatch: "关联流水或账户币种不一致。"
        case .overAllocation: "关联金额超过原消费或回款尚未分配的金额。"
        case .invalidTransactionKind: "请选择一笔支出和一笔退款或报销流水。"
        case .duplicateLink: "这两笔流水已经关联。"
        case .missingTransaction: "关联流水不存在，无法安全执行。"
        case .hasPayments: "已有未撤销的归还记录，请先逐笔撤销。"
        }
    }
}

@MainActor enum LoanService {
    static func create(direction: LoanDirection, counterparty: String, principal: Int64,
                       ledgerID: UUID, cashAccount: Account, occurredAt: Date, note: String,
                       context: ModelContext) throws -> LoanCase {
        guard principal > 0 else { throw FinanceRelationshipError.invalidAmount }
        let position = try positionAccount(direction: direction, currency: cashAccount.currencyCode, context: context)
        let transactionID = UUID(), groupID = UUID()
        let transaction = direction == .borrowed
            ? SumiTransaction(id: transactionID, kind: .transfer, occurredAt: occurredAt, amountMinor: principal,
                currencyCode: cashAccount.currencyCode, ledgerID: ledgerID, accountID: position.id,
                destinationAccountID: cashAccount.id, transferGroupID: groupID, counterparty: counterparty,
                note: "借入本金 · \(note)")
            : SumiTransaction(id: transactionID, kind: .transfer, occurredAt: occurredAt, amountMinor: principal,
                currencyCode: cashAccount.currencyCode, ledgerID: ledgerID, accountID: cashAccount.id,
                destinationAccountID: position.id, transferGroupID: groupID, counterparty: counterparty,
                note: "借出本金 · \(note)")
        let item = LoanCase(direction: direction, counterparty: counterparty,
                            currencyCode: cashAccount.currencyCode, principalMinor: principal,
                            ledgerID: ledgerID, cashAccountID: cashAccount.id, positionAccountID: position.id,
                            principalTransactionID: transactionID, occurredAt: occurredAt, note: note)
        context.insert(transaction); context.insert(item)
        do { try context.save(); return item } catch { context.rollback(); throw error }
    }

    static func recordPayment(case item: LoanCase, principal: Int64, interest: Int64,
                              occurredAt: Date, note: String, context: ModelContext) throws -> LoanPayment {
        guard !item.isCancelled, principal > 0, principal <= item.outstandingPrincipalMinor, interest >= 0 else {
            throw FinanceRelationshipError.invalidAmount
        }
        let principalID = UUID(), interestID = interest > 0 ? UUID() : nil, groupID = UUID()
        let principalTransaction = item.direction == .borrowed
            ? SumiTransaction(id: principalID, kind: .transfer, occurredAt: occurredAt, amountMinor: principal,
                currencyCode: item.currencyCode, ledgerID: item.ledgerID, accountID: item.cashAccountID,
                destinationAccountID: item.positionAccountID, transferGroupID: groupID,
                counterparty: item.counterparty, note: "归还借入本金 · \(note)")
            : SumiTransaction(id: principalID, kind: .transfer, occurredAt: occurredAt, amountMinor: principal,
                currencyCode: item.currencyCode, ledgerID: item.ledgerID, accountID: item.positionAccountID,
                destinationAccountID: item.cashAccountID, transferGroupID: groupID,
                counterparty: item.counterparty, note: "收回借出本金 · \(note)")
        context.insert(principalTransaction)
        if let interestID {
            context.insert(SumiTransaction(id: interestID,
                kind: item.direction == .borrowed ? .expense : .income, occurredAt: occurredAt,
                amountMinor: interest, currencyCode: item.currencyCode, ledgerID: item.ledgerID,
                accountID: item.cashAccountID, counterparty: item.counterparty,
                note: item.direction == .borrowed ? "借款利息 · \(note)" : "借出利息 · \(note)"))
        }
        let payment = LoanPayment(caseID: item.id, principalMinor: principal, interestMinor: interest,
                                  principalTransactionID: principalID, interestTransactionID: interestID,
                                  occurredAt: occurredAt, note: note)
        context.insert(payment); item.settledPrincipalMinor += principal
        do { try context.save(); return payment } catch { context.rollback(); throw error }
    }

    static func updatePayment(_ payment: LoanPayment, case item: LoanCase, principal: Int64, interest: Int64,
                              occurredAt: Date, note: String, context: ModelContext) throws {
        let available = item.outstandingPrincipalMinor + payment.principalMinor
        guard !payment.isReversed, principal > 0, principal <= available, interest >= 0 else { throw FinanceRelationshipError.invalidAmount }
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>())
        guard let principalTransaction = transactions.first(where: { $0.id == payment.principalTransactionID }) else { throw FinanceRelationshipError.missingTransaction }
        item.settledPrincipalMinor += principal - payment.principalMinor
        payment.principalMinor = principal; payment.interestMinor = interest; payment.occurredAt = occurredAt; payment.note = note
        principalTransaction.amountMinor = principal; principalTransaction.occurredAt = occurredAt; principalTransaction.updatedAt = .now
        if let interestID = payment.interestTransactionID, let interestTransaction = transactions.first(where: { $0.id == interestID }) {
            if interest == 0 { context.delete(interestTransaction); payment.interestTransactionID = nil }
            else { interestTransaction.amountMinor = interest; interestTransaction.occurredAt = occurredAt; interestTransaction.updatedAt = .now }
        } else if interest > 0 {
            let interestID = UUID(); payment.interestTransactionID = interestID
            context.insert(SumiTransaction(id: interestID, kind: item.direction == .borrowed ? .expense : .income,
                occurredAt: occurredAt, amountMinor: interest, currencyCode: item.currencyCode,
                ledgerID: item.ledgerID, accountID: item.cashAccountID, counterparty: item.counterparty,
                note: item.direction == .borrowed ? "借款利息 · \(note)" : "借出利息 · \(note)"))
        }
        do { try context.save() } catch { context.rollback(); throw error }
    }

    static func reverse(_ payment: LoanPayment, case item: LoanCase, context: ModelContext) throws {
        guard !payment.isReversed else { return }
        let ids = Set([payment.principalTransactionID, payment.interestTransactionID].compactMap { $0 })
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>()).filter { ids.contains($0.id) }
        guard transactions.contains(where: { $0.id == payment.principalTransactionID }) else { throw FinanceRelationshipError.missingTransaction }
        transactions.forEach(context.delete); item.settledPrincipalMinor = max(0, item.settledPrincipalMinor - payment.principalMinor)
        payment.isReversed = true
        do { try context.save() } catch { context.rollback(); throw error }
    }

    static func cancel(_ item: LoanCase, context: ModelContext) throws {
        let active = try context.fetch(FetchDescriptor<LoanPayment>()).contains { $0.caseID == item.id && !$0.isReversed }
        guard !active else { throw FinanceRelationshipError.hasPayments }
        let id = item.principalTransactionID
        guard let transaction = try context.fetch(FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.id == id })).first else { throw FinanceRelationshipError.missingTransaction }
        context.delete(transaction); item.isCancelled = true
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private static func positionAccount(direction: LoanDirection, currency: String, context: ModelContext) throws -> Account {
        let name = "\(direction == .borrowed ? "应付款" : "应收款") · \(currency)"
        if let existing = try context.fetch(FetchDescriptor<Account>()).first(where: { $0.name == name && $0.currencyCode == currency }) { return existing }
        let account = Account(name: name, kind: direction == .borrowed ? .credit : .other, currencyCode: currency)
        context.insert(account); return account
    }
}

@MainActor enum RecoveryLinkService {
    static func link(kind: RecoveryLinkKind, original: SumiTransaction, recovery: SumiTransaction,
                     amount: Int64, note: String, context: ModelContext) throws -> RecoveryLink {
        guard original.kind == .expense,
              (recovery.kind == .refund || recovery.kind == .reimbursement) else { throw FinanceRelationshipError.invalidTransactionKind }
        guard original.currencyCode == recovery.currencyCode else { throw FinanceRelationshipError.currencyMismatch }
        guard amount > 0 else { throw FinanceRelationshipError.invalidAmount }
        let links = try context.fetch(FetchDescriptor<RecoveryLink>())
        guard !links.contains(where: { $0.originalTransactionID == original.id && $0.recoveryTransactionID == recovery.id }) else { throw FinanceRelationshipError.duplicateLink }
        let originalAllocated = links.filter { $0.originalTransactionID == original.id }.reduce(0) { $0 + $1.allocatedMinor }
        let recoveryAllocated = links.filter { $0.recoveryTransactionID == recovery.id }.reduce(0) { $0 + $1.allocatedMinor }
        guard amount <= original.amountMinor - originalAllocated,
              amount <= recovery.amountMinor - recoveryAllocated else { throw FinanceRelationshipError.overAllocation }
        let link = RecoveryLink(kind: kind, originalTransactionID: original.id, recoveryTransactionID: recovery.id,
                                allocatedMinor: amount, currencyCode: original.currencyCode, note: note)
        context.insert(link)
        do { try context.save(); return link } catch { context.rollback(); throw error }
    }
    static func unlink(_ link: RecoveryLink, context: ModelContext) throws {
        context.delete(link); do { try context.save() } catch { context.rollback(); throw error }
    }
}

@MainActor enum CommuteTemplateService {
    static func post(_ template: CommuteTemplate, on day: Date, useCurrentTime: Bool = false,
                     context: ModelContext) throws -> CommutePosting {
        guard template.outboundAmountMinor > 0, template.returnAmountMinor > 0 else { throw FinanceRelationshipError.invalidAmount }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        func time(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        let group = UUID()
        let outboundTime = useCurrentTime ? day : time(template.outboundHour, template.outboundMinute)
        let returnBase = useCurrentTime ? calendar.date(byAdding: .minute, value: 1, to: day) ?? day : time(template.returnHour, template.returnMinute)
        let outbound = SumiTransaction(kind: .expense, occurredAt: outboundTime,
            amountMinor: template.outboundAmountMinor, currencyCode: template.currencyCode, ledgerID: template.ledgerID,
            accountID: template.accountID, categoryID: template.categoryID, transferGroupID: group,
            counterparty: template.outboundCounterparty, note: "通勤模板 · \(template.name) · 去程")
        let back = SumiTransaction(kind: .expense, occurredAt: returnBase,
            amountMinor: template.returnAmountMinor, currencyCode: template.currencyCode, ledgerID: template.ledgerID,
            accountID: template.accountID, categoryID: template.categoryID, transferGroupID: group,
            counterparty: template.returnCounterparty, note: "通勤模板 · \(template.name) · 返程")
        let posting = CommutePosting(templateID: template.id, outboundTransactionID: outbound.id,
                                     returnTransactionID: back.id, postedAt: day)
        context.insert(outbound); context.insert(back); context.insert(posting)
        do { try context.save(); return posting } catch { context.rollback(); throw error }
    }
    static func reverse(_ posting: CommutePosting, context: ModelContext) throws {
        guard !posting.isReversed else { return }
        let ids = Set([posting.outboundTransactionID, posting.returnTransactionID])
        let rows = try context.fetch(FetchDescriptor<SumiTransaction>()).filter { ids.contains($0.id) }
        guard rows.count == 2 else { throw FinanceRelationshipError.missingTransaction }
        rows.forEach(context.delete); posting.isReversed = true
        do { try context.save() } catch { context.rollback(); throw error }
    }
}

#if os(iOS)
struct FinanceRelationshipCenterView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LoanCase.occurredAt, order: .reverse) private var loans: [LoanCase]
    @Query(sort: \RecoveryLink.createdAt, order: .reverse) private var recoveryLinks: [RecoveryLink]
    @Query(sort: \CommuteTemplate.name) private var commuteTemplates: [CommuteTemplate]
    @Query(sort: \CommutePosting.postedAt, order: .reverse) private var commutePostings: [CommutePosting]
    @State private var showsNewLoan = false
    @State private var showsRecoveryLink = false
    @State private var editingTemplate: CommuteTemplate?
    @State private var showsNewTemplate = false
    @State private var message: String?
    var body: some View {
        List {
            Section("借入与借出") {
                ForEach(loans.filter { !$0.isCancelled }) { item in
                    NavigationLink { LoanDetailView(item: item) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text("\(item.direction.title) · \(item.counterparty)"); Spacer(); Text(money(item.outstandingPrincipalMinor, item.currencyCode)).monospacedDigit() }
                            Text(item.outstandingPrincipalMinor == 0 ? "已结清" : "剩余本金，不含利息").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if loans.allSatisfy(\.isCancelled) { Text("暂无记录").foregroundStyle(.secondary) }
                Button { showsNewLoan = true } label: { Label("新建借入或借出", systemImage: "plus") }
            }
            Section("退款与报销关联") {
                LabeledContent("已保存关系", value: "\(recoveryLinks.count)")
                Button { showsRecoveryLink = true } label: { Label("关联历史退款或报销", systemImage: "link.badge.plus") }
                ForEach(recoveryLinks.prefix(20)) { link in
                    HStack { Text("\(link.kind.title) · \(money(link.allocatedMinor, link.currencyCode))"); Spacer(); Button("撤销", role: .destructive) { do { try RecoveryLinkService.unlink(link, context: context) } catch { message = error.localizedDescription } } }.font(.subheadline)
                }
                Text("只保存分配关系，不改变原消费或回款流水；双方金额上限、重复关系和币种均会校验。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("通勤模板") {
                LabeledContent("可用模板", value: "\(commuteTemplates.filter { !$0.isArchived }.count)")
                ForEach(commuteTemplates.filter { !$0.isArchived }) { template in
                    VStack(alignment: .leading) {
                        Button(template.name) { editingTemplate = template }.font(.headline)
                        HStack { Button("现在记去回") { post(template) }; Spacer(); Text("\(money(template.outboundAmountMinor, template.currencyCode)) + \(money(template.returnAmountMinor, template.currencyCode))").foregroundStyle(.secondary) }
                    }
                }
                Button { showsNewTemplate = true } label: { Label("新建通勤模板", systemImage: "plus") }
                if let latest = commutePostings.first(where: { !$0.isReversed }) {
                    Button("撤销最近一次通勤记账", role: .destructive) { do { try CommuteTemplateService.reverse(latest, context: context) } catch { message = error.localizedDescription } }
                }
            }
        }
        .navigationTitle("借还与关联")
        .sheet(isPresented: $showsNewLoan) { NewLoanView() }
        .sheet(isPresented: $showsRecoveryLink) { RecoveryLinkEditorView() }
        .sheet(isPresented: $showsNewTemplate) { CommuteTemplateEditorView() }
        .sheet(item: $editingTemplate) { CommuteTemplateEditorView(template: $0) }
        .alert("结果", isPresented: .constant(message != nil)) { Button("好") { message = nil } } message: { Text(message ?? "") }
    }
    private func money(_ minor: Int64, _ code: String) -> String { (Decimal(minor) / 100).formatted(.currency(code: code)) }
    private func post(_ template: CommuteTemplate) { do { _ = try CommuteTemplateService.post(template, on: .now, useCurrentTime: true, context: context); message = "已按当前时间记下去程和返程；两笔都可在明细中编辑。" } catch { message = error.localizedDescription } }
}

private struct NewLoanView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.createdAt) private var ledgers: [Ledger]
    @Query(sort: \Account.sortOrder) private var accounts: [Account]
    @State private var direction = LoanDirection.borrowed
    @State private var counterparty = ""
    @State private var amount = ""
    @State private var ledgerID: UUID?
    @State private var accountID: UUID?
    @State private var occurredAt = Date.now
    @State private var note = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Picker("方向", selection: $direction) { ForEach(LoanDirection.allCases) { Text($0.title).tag($0) } }
                TextField("对方", text: $counterparty)
                TextField("本金", text: $amount).keyboardType(.decimalPad)
                Picker("账本", selection: $ledgerID) { Text("请选择").tag(UUID?.none); ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) } }
                Picker("收付款账户", selection: $accountID) { Text("请选择").tag(UUID?.none); ForEach(accounts.filter { !$0.isArchived && $0.kind != .credit }) { Text("\($0.name) · \($0.currencyCode)").tag(Optional($0.id)) } }
                DatePicker("日期", selection: $occurredAt)
                TextField("备注", text: $note, axis: .vertical)
                Text("本金使用账户间转账记录；利息只在实际支付或收到时另记收支。").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("新建借还关系").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!canSave) }
            }
            .onAppear { ledgerID = ledgerID ?? ledgers.first(where: { !$0.isArchived })?.id; accountID = accountID ?? accounts.first(where: { !$0.isArchived && $0.kind != .credit })?.id }
            .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
        }
    }
    private var parsedMinor: Int64? { Decimal(string: amount).map { NSDecimalNumber(decimal: $0 * 100).int64Value }.flatMap { $0 > 0 ? $0 : nil } }
    private var canSave: Bool { !counterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedMinor != nil && ledgerID != nil && accountID != nil }
    private func save() {
        guard let principal = parsedMinor, let ledgerID, let account = accounts.first(where: { $0.id == accountID }) else { return }
        do { _ = try LoanService.create(direction: direction, counterparty: counterparty.trimmingCharacters(in: .whitespacesAndNewlines), principal: principal, ledgerID: ledgerID, cashAccount: account, occurredAt: occurredAt, note: note, context: context); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct LoanDetailView: View {
    @Environment(\.modelContext) private var context
    let item: LoanCase
    @Query private var allPayments: [LoanPayment]
    @State private var showsPayment = false
    @State private var error: String?
    private var payments: [LoanPayment] { allPayments.filter { $0.caseID == item.id } }
    var body: some View {
        List {
            Section("本金") {
                LabeledContent("原始本金", value: money(item.principalMinor))
                LabeledContent("已经归还", value: money(item.settledPrincipalMinor))
                LabeledContent("尚未结清", value: money(item.outstandingPrincipalMinor))
            }
            Section("归还记录") {
                ForEach(payments) { payment in
                    VStack(alignment: .leading) {
                        HStack { Text("本金 \(money(payment.principalMinor))"); Spacer(); Text("利息 \(money(payment.interestMinor))") }
                        HStack { Text(payment.occurredAt, format: .dateTime.year().month().day()); Spacer(); if payment.isReversed { Text("已撤销") } else { Button("撤销", role: .destructive) { reverse(payment) } } }.font(.caption).foregroundStyle(.secondary)
                    }
                }
                if payments.isEmpty { Text("暂无归还记录").foregroundStyle(.secondary) }
            }
            if item.outstandingPrincipalMinor > 0 { Button("登记部分或全部归还") { showsPayment = true }.buttonStyle(.borderedProminent) }
            Button("取消借还关系", role: .destructive) { cancel() }.disabled(payments.contains { !$0.isReversed })
        }
        .navigationTitle(item.counterparty).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsPayment) { LoanPaymentView(item: item) }
        .alert("无法执行", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
    private func money(_ minor: Int64) -> String { (Decimal(minor) / 100).formatted(.currency(code: item.currencyCode)) }
    private func reverse(_ payment: LoanPayment) { do { try LoanService.reverse(payment, case: item, context: context) } catch { self.error = error.localizedDescription } }
    private func cancel() { do { try LoanService.cancel(item, context: context) } catch { self.error = error.localizedDescription } }
}

private struct LoanPaymentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let item: LoanCase
    @State private var principal = ""
    @State private var interest = "0"
    @State private var occurredAt = Date.now
    @State private var note = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("剩余本金", value: money(item.outstandingPrincipalMinor))
                TextField("本次本金", text: $principal).keyboardType(.decimalPad)
                TextField("本次利息", text: $interest).keyboardType(.decimalPad)
                DatePicker("日期", selection: $occurredAt)
                TextField("备注", text: $note)
                Text("本金减少应收或应付；利息单独计作收入或支出，不混入本金。").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("登记归还").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(principalMinor == nil || interestMinor == nil) } }
            .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
        }
    }
    private func parse(_ value: String) -> Int64? { Decimal(string: value).map { NSDecimalNumber(decimal: $0 * 100).int64Value } }
    private var principalMinor: Int64? { parse(principal).flatMap { $0 > 0 ? $0 : nil } }
    private var interestMinor: Int64? { parse(interest).flatMap { $0 >= 0 ? $0 : nil } }
    private func money(_ minor: Int64) -> String { (Decimal(minor) / 100).formatted(.currency(code: item.currencyCode)) }
    private func save() { guard let principalMinor, let interestMinor else { return }; do { _ = try LoanService.recordPayment(case: item, principal: principalMinor, interest: interestMinor, occurredAt: occurredAt, note: note, context: context); dismiss() } catch { self.error = error.localizedDescription } }
}

private struct RecoveryLinkEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var expenses: [SumiTransaction] = []
    @State private var recoveries: [SumiTransaction] = []
    @State private var originalID: UUID?
    @State private var recoveryID: UUID?
    @State private var amount = ""
    @State private var note = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("原消费") { Picker("最近 250 笔支出", selection: $originalID) { Text("请选择").tag(UUID?.none); ForEach(expenses) { Text(label($0)).tag(Optional($0.id)) } } }
                Section("实际回款") { Picker("最近 250 笔退款或报销", selection: $recoveryID) { Text("请选择").tag(UUID?.none); ForEach(compatibleRecoveries) { Text(label($0)).tag(Optional($0.id)) } } }
                Section {
                    TextField("本次分配金额", text: $amount).keyboardType(.decimalPad)
                    if let maxAmount { LabeledContent("本次最多可关联", value: money(maxAmount, selectedOriginal?.currencyCode ?? "CNY")) }
                    TextField("说明", text: $note)
                } header: { Text("关联") } footer: { Text("可做部分退款或部分报销；已分配金额会从双方可用上限扣除。") }
            }
            .navigationTitle("关联退款或报销").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(parsed == nil || selectedOriginal == nil || selectedRecovery == nil) } }
            .task { load() }
            .alert("无法关联", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
        }
    }
    private var selectedOriginal: SumiTransaction? { expenses.first { $0.id == originalID } }
    private var selectedRecovery: SumiTransaction? { recoveries.first { $0.id == recoveryID } }
    private var compatibleRecoveries: [SumiTransaction] { guard let original = selectedOriginal else { return recoveries }; return recoveries.filter { $0.currencyCode == original.currencyCode } }
    private var parsed: Int64? { Decimal(string: amount).map { NSDecimalNumber(decimal: $0 * 100).int64Value }.flatMap { value in guard value > 0, value <= (maxAmount ?? 0) else { return nil }; return value } }
    private var maxAmount: Int64? {
        guard let original = selectedOriginal, let recovery = selectedRecovery else { return nil }
        let links = (try? context.fetch(FetchDescriptor<RecoveryLink>())) ?? []
        let leftOriginal = original.amountMinor - links.filter { $0.originalTransactionID == original.id }.reduce(0) { $0 + $1.allocatedMinor }
        let leftRecovery = recovery.amountMinor - links.filter { $0.recoveryTransactionID == recovery.id }.reduce(0) { $0 + $1.allocatedMinor }
        return max(0, min(leftOriginal, leftRecovery))
    }
    private func load() {
        var expenseDescriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.kindRawValue == "expense" }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse)]); expenseDescriptor.fetchLimit = 250
        var recoveryDescriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.kindRawValue == "refund" || $0.kindRawValue == "reimbursement" }, sortBy: [SortDescriptor(\.occurredAt, order: .reverse)]); recoveryDescriptor.fetchLimit = 250
        expenses = (try? context.fetch(expenseDescriptor)) ?? []; recoveries = (try? context.fetch(recoveryDescriptor)) ?? []
    }
    private func label(_ row: SumiTransaction) -> String { "\(row.occurredAt.formatted(.dateTime.year().month().day())) · \(row.counterparty.isEmpty ? "未填写对方" : row.counterparty) · \(money(row.amountMinor, row.currencyCode))" }
    private func money(_ minor: Int64, _ code: String) -> String { (Decimal(minor) / 100).formatted(.currency(code: code)) }
    private func save() { guard let original = selectedOriginal, let recovery = selectedRecovery, let parsed else { return }; do { _ = try RecoveryLinkService.link(kind: recovery.kind == .refund ? .refund : .reimbursement, original: original, recovery: recovery, amount: parsed, note: note, context: context); dismiss() } catch { self.error = error.localizedDescription } }
}

private struct CommuteTemplateEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    @Query(sort: \Account.name) private var accounts: [Account]
    let template: CommuteTemplate?
    @State private var name = ""; @State private var outbound = ""; @State private var back = ""
    @State private var outboundAmount = ""; @State private var returnAmount = ""
    @State private var ledgerID: UUID?; @State private var accountID: UUID?; @State private var error: String?
    init(template: CommuteTemplate? = nil) {
        self.template = template
        _name = State(initialValue: template?.name ?? ""); _outbound = State(initialValue: template?.outboundCounterparty ?? "")
        _back = State(initialValue: template?.returnCounterparty ?? ""); _ledgerID = State(initialValue: template?.ledgerID)
        _accountID = State(initialValue: template?.accountID)
        _outboundAmount = State(initialValue: template.map { String(format: "%.2f", Double($0.outboundAmountMinor) / 100) } ?? "")
        _returnAmount = State(initialValue: template.map { String(format: "%.2f", Double($0.returnAmountMinor) / 100) } ?? "")
    }
    var body: some View {
        NavigationStack { Form {
            TextField("模板名称", text: $name); TextField("去程对方", text: $outbound); TextField("返程对方", text: $back)
            TextField("去程金额", text: $outboundAmount).keyboardType(.decimalPad); TextField("返程金额", text: $returnAmount).keyboardType(.decimalPad)
            Picker("账本", selection: $ledgerID) { Text("请选择").tag(UUID?.none); ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) } }
            Picker("账户", selection: $accountID) { Text("请选择").tag(UUID?.none); ForEach(accounts.filter { !$0.isArchived && $0.kind != .credit }) { Text("\($0.name) · \($0.currencyCode)").tag(Optional($0.id)) } }
            if template != nil { Button("停用模板", role: .destructive) { template?.isArchived = true; try? context.save(); dismiss() } }
        }
        .navigationTitle(template == nil ? "新建通勤模板" : "编辑通勤模板").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!canSave) } }
        .onAppear { ledgerID = ledgerID ?? ledgers.first(where: { !$0.isArchived })?.id; accountID = accountID ?? accounts.first(where: { !$0.isArchived && $0.kind != .credit })?.id }
        .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") } }
    }
    private func minor(_ text: String) -> Int64? { Decimal(string: text).map { NSDecimalNumber(decimal: $0 * 100).int64Value }.flatMap { $0 > 0 ? $0 : nil } }
    private var canSave: Bool { !name.isEmpty && !outbound.isEmpty && !back.isEmpty && minor(outboundAmount) != nil && minor(returnAmount) != nil && ledgerID != nil && accountID != nil }
    private func save() { guard let ledgerID, let account = accounts.first(where: { $0.id == accountID }), let out = minor(outboundAmount), let ret = minor(returnAmount) else { return }; if let template { template.name = name; template.outboundCounterparty = outbound; template.returnCounterparty = back; template.outboundAmountMinor = out; template.returnAmountMinor = ret; template.currencyCode = account.currencyCode; template.ledgerID = ledgerID; template.accountID = account.id } else { context.insert(CommuteTemplate(name: name, outboundCounterparty: outbound, returnCounterparty: back, outboundAmountMinor: out, returnAmountMinor: ret, currencyCode: account.currencyCode, ledgerID: ledgerID, accountID: account.id)) }; do { try context.save(); dismiss() } catch { self.error = error.localizedDescription } }
}
#endif
