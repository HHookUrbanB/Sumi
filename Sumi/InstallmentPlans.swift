import Foundation
import SwiftData
import SwiftUI

@Model final class InstallmentPlan {
    @Attribute(.unique) var id: UUID
    var accountID: UUID
    var sourceTransactionID: UUID
    var createdPurchaseTransactionID: UUID?
    var title: String
    var currencyCode: String
    var principalMinor: Int64
    var totalFeeMinor: Int64
    var periodCount: Int
    var firstMonthKey: String
    var dueDay: Int
    var createdAt: Date
    var updatedAt: Date
    var isArchived: Bool
    init(id: UUID = UUID(), accountID: UUID, sourceTransactionID: UUID, createdPurchaseTransactionID: UUID?,
         title: String, currencyCode: String, principalMinor: Int64, totalFeeMinor: Int64,
         periodCount: Int, firstMonthKey: String, dueDay: Int, createdAt: Date = .now,
         updatedAt: Date = .now, isArchived: Bool = false) {
        self.id = id; self.accountID = accountID; self.sourceTransactionID = sourceTransactionID
        self.createdPurchaseTransactionID = createdPurchaseTransactionID; self.title = title
        self.currencyCode = currencyCode; self.principalMinor = principalMinor; self.totalFeeMinor = totalFeeMinor
        self.periodCount = periodCount; self.firstMonthKey = firstMonthKey; self.dueDay = dueDay
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.isArchived = isArchived
    }
}

@Model final class InstallmentPlanRevision {
    @Attribute(.unique) var id: UUID
    var planID: UUID
    var action: String
    var snapshotJSON: String
    var createdAt: Date
    init(id: UUID = UUID(), planID: UUID, action: String, snapshotJSON: String, createdAt: Date = .now) {
        self.id = id; self.planID = planID; self.action = action; self.snapshotJSON = snapshotJSON; self.createdAt = createdAt
    }
}

struct InstallmentPeriod: Identifiable, Equatable {
    let index: Int; let monthKey: String; let principalMinor: Int64; let feeMinor: Int64
    var id: Int { index }; var totalMinor: Int64 { principalMinor + feeMinor }
}

enum InstallmentPlanError: LocalizedError {
    case invalid, duplicateSource, currencyMismatch, sourceAmountMismatch, sourceInvariantBroken, principalImmutable, paidPeriodProtected
    var errorDescription: String? {
        switch self {
        case .invalid: "请填写有效的期数、账期、还款日、本金与费用。"
        case .duplicateSource: "这笔消费已经属于另一份有效分期计划。"
        case .currencyMismatch: "分期计划只支持信用账户原币，不做跨币种推算。"
        case .sourceAmountMismatch: "已有消费金额必须与分期本金一致；费用请单独填写。"
        case .sourceInvariantBroken: "原消费已被修改或不存在，分期方案不能继续编辑；请先核对原消费。"
        case .principalImmutable: "分期本金必须始终等于原消费金额。若本金有误，请归档此方案，核对原消费后重新建立。"
        case .paidPeriodProtected: "已有还款分配，不能修改本金、费用、期数或首期；请先撤销对应还款。"
        }
    }
}

@MainActor enum InstallmentPlanService {
    static func periods(principal: Int64, fee: Int64, count: Int, firstMonth: String) throws -> [InstallmentPeriod] {
        guard principal > 0, fee >= 0, count > 0, count <= 120,
              let first = monthDate(firstMonth) else { throw InstallmentPlanError.invalid }
        let pq = principal / Int64(count), pr = principal % Int64(count)
        let fq = fee / Int64(count), fr = fee % Int64(count)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return (0..<count).map { offset in
            let date = calendar.date(byAdding: .month, value: offset, to: first)!
            return InstallmentPeriod(index: offset + 1, monthKey: monthKey(date),
                principalMinor: pq + (Int64(offset) < pr ? 1 : 0), feeMinor: fq + (Int64(offset) < fr ? 1 : 0))
        }
    }
    static func create(account: Account, existingPurchase: SumiTransaction?, newTitle: String,
                       ledgerID: UUID?, principal: Int64, fee: Int64, count: Int,
                       firstMonth: String, dueDay: Int, context: ModelContext) throws -> InstallmentPlan {
        guard account.kind == .credit, principal > 0, fee >= 0, (1...28).contains(dueDay) else { throw InstallmentPlanError.invalid }
        _ = try periods(principal: principal, fee: fee, count: count, firstMonth: firstMonth)
        guard existingPurchase?.currencyCode ?? account.currencyCode == account.currencyCode else { throw InstallmentPlanError.currencyMismatch }
        var purchase = existingPurchase
        if let existingPurchase {
            guard existingPurchase.accountID == account.id, existingPurchase.kind == .expense,
                  existingPurchase.amountMinor == principal else { throw InstallmentPlanError.sourceAmountMismatch }
            let used = try context.fetch(FetchDescriptor<InstallmentPlan>()).contains { !$0.isArchived && $0.sourceTransactionID == existingPurchase.id }
            guard !used else { throw InstallmentPlanError.duplicateSource }
        } else {
            guard let ledgerID else { throw InstallmentPlanError.invalid }
            let created = SumiTransaction(kind: .expense, occurredAt: .now, amountMinor: principal,
                currencyCode: account.currencyCode, ledgerID: ledgerID, accountID: account.id,
                counterparty: newTitle, note: "用户确认的新分期消费本金")
            context.insert(created); purchase = created
        }
        guard let purchase else { throw InstallmentPlanError.invalid }
        let plan = InstallmentPlan(accountID: account.id, sourceTransactionID: purchase.id,
            createdPurchaseTransactionID: existingPurchase == nil ? purchase.id : nil,
            title: newTitle, currencyCode: account.currencyCode, principalMinor: principal,
            totalFeeMinor: fee, periodCount: count, firstMonthKey: firstMonth, dueDay: dueDay)
        context.insert(plan); context.insert(revision(plan, action: "create"))
        do { try context.save(); return plan } catch { context.rollback(); throw error }
    }
    static func update(_ plan: InstallmentPlan, title: String, principal: Int64, fee: Int64,
                       count: Int, firstMonth: String, dueDay: Int, allocations: [CreditPaymentAllocation],
                       context: ModelContext) throws {
        guard principal == plan.principalMinor else { throw InstallmentPlanError.principalImmutable }
        let sourceID = plan.sourceTransactionID
        let sources = try context.fetch(FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.id == sourceID }))
        guard let source = sources.first,
              source.accountID == plan.accountID,
              source.kind == .expense,
              source.currencyCode == plan.currencyCode,
              source.amountMinor == plan.principalMinor else { throw InstallmentPlanError.sourceInvariantBroken }
        let hasPaid = !allocations.filter { $0.accountID == plan.accountID }.filter { allocation in
            (try? periods(principal: plan.principalMinor, fee: plan.totalFeeMinor, count: plan.periodCount, firstMonth: plan.firstMonthKey).map(\.monthKey).contains(allocation.targetMonth)) ?? false
        }.isEmpty
        if hasPaid && (principal != plan.principalMinor || fee != plan.totalFeeMinor || count != plan.periodCount || firstMonth != plan.firstMonthKey) { throw InstallmentPlanError.paidPeriodProtected }
        _ = try periods(principal: principal, fee: fee, count: count, firstMonth: firstMonth)
        context.insert(revision(plan, action: "before-update")); plan.title = title; plan.principalMinor = principal
        plan.totalFeeMinor = fee; plan.periodCount = count; plan.firstMonthKey = firstMonth; plan.dueDay = dueDay; plan.updatedAt = .now
        do { try context.save() } catch { context.rollback(); throw error }
    }
    static func archive(_ plan: InstallmentPlan, context: ModelContext) throws {
        context.insert(revision(plan, action: "before-archive")); plan.isArchived = true; plan.updatedAt = .now
        do { try context.save() } catch { context.rollback(); throw error }
    }
    private static func revision(_ p: InstallmentPlan, action: String) -> InstallmentPlanRevision {
        let value = "\(p.title)|\(p.principalMinor)|\(p.totalFeeMinor)|\(p.periodCount)|\(p.firstMonthKey)|\(p.dueDay)|\(p.isArchived)"
        return InstallmentPlanRevision(planID: p.id, action: action, snapshotJSON: value)
    }
    private static func monthDate(_ key: String) -> Date? { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM"; return f.date(from: key) }
    private static func monthKey(_ d: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM"; return f.string(from: d) }
}

#if os(iOS)
struct InstallmentPlansView: View {
    @Query(sort: \InstallmentPlan.createdAt, order: .reverse) private var plans: [InstallmentPlan]
    let account: Account
    @State private var showsNew = false
    @State private var showsRepayment = false
    var body: some View {
        List {
            ForEach(plans.filter { $0.accountID == account.id && !$0.isArchived }) { plan in
                NavigationLink { InstallmentPlanEditor(account: account, plan: plan) } label: {
                    VStack(alignment: .leading) { Text(plan.title).font(.headline); Text("\(plan.periodCount)期 · 本金 \(money(plan.principalMinor)) · 总费用 \(money(plan.totalFeeMinor))").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button { showsNew = true } label: { Label("录入已确认分期方案", systemImage: "plus") }
            if let first = plans.first(where: { $0.accountID == account.id && !$0.isArchived }) {
                Button { showsRepayment = true } label: { Label("记录并分配还款", systemImage: "creditcard.and.123") }
                    .sheet(isPresented: $showsRepayment) { CreditRepaymentEditor(creditAccount: account, defaultMonth: first.firstMonthKey, defaultAmountMinor: (try? InstallmentPlanService.periods(principal: first.principalMinor, fee: first.totalFeeMinor, count: first.periodCount, firstMonth: first.firstMonthKey).first?.totalMinor) ?? 0) }
            }
            Text("仅保存用户确认的方案，不根据历史账单自动推定费用或期数。删除计划不会删除原消费。")
                .font(.footnote).foregroundStyle(.secondary)
        }.navigationTitle("分期方案").sheet(isPresented: $showsNew) { InstallmentPlanEditor(account: account) }
    }
    private func money(_ v: Int64) -> String { (Decimal(v)/100).formatted(.currency(code: account.currencyCode)) }
}

private struct InstallmentPlanEditor: View {
    @Environment(\.dismiss) private var dismiss; @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]; @Query private var transactions: [SumiTransaction]; @Query private var allocations: [CreditPaymentAllocation]
    let account: Account; let plan: InstallmentPlan?
    @State private var usesExisting = true; @State private var sourceID: UUID?; @State private var title = ""
    @State private var principal = ""; @State private var fee = "0"; @State private var count = 1
    @State private var firstMonth = Date.now.formatted(.dateTime.year().month(.twoDigits)); @State private var dueDay = 25
    @State private var ledgerID: UUID?; @State private var error: String?
    init(account: Account, plan: InstallmentPlan? = nil) { self.account = account; self.plan = plan; _usesExisting = State(initialValue: plan?.createdPurchaseTransactionID == nil); _sourceID = State(initialValue: plan?.sourceTransactionID); _title = State(initialValue: plan?.title ?? ""); _principal = State(initialValue: plan.map { String(format:"%.2f",Double($0.principalMinor)/100) } ?? ""); _fee = State(initialValue: plan.map { String(format:"%.2f",Double($0.totalFeeMinor)/100) } ?? "0"); _count = State(initialValue: plan?.periodCount ?? 1); _firstMonth = State(initialValue: plan?.firstMonthKey ?? Self.currentMonth); _dueDay = State(initialValue: plan?.dueDay ?? 25) }
    static var currentMonth: String { let f=DateFormatter(); f.dateFormat="yyyy-MM"; return f.string(from:.now) }
    var body: some View { NavigationStack { Form {
        if plan == nil { Picker("消费来源", selection:$usesExisting) { Text("选择已有消费").tag(true); Text("创建新消费").tag(false) }; if usesExisting { Picker("已有消费",selection:$sourceID){ Text("请选择").tag(UUID?.none); ForEach(candidates){ Text("\($0.counterparty) · \(money($0.amountMinor))").tag(Optional($0.id)) } } } else { Picker("新消费账本",selection:$ledgerID){ Text("请选择").tag(UUID?.none); ForEach(ledgers.filter{!$0.isArchived}){Text($0.name).tag(Optional($0.id))} } } }
        TextField("方案或商品名称",text:$title); TextField("本金",text:$principal).keyboardType(.decimalPad); TextField("总费用（免息填0）",text:$fee).keyboardType(.decimalPad)
        Stepper("期数 \(count)",value:$count,in:1...120); TextField("首期账期 YYYY-MM",text:$firstMonth); Stepper("还款日 \(dueDay)日",value:$dueDay,in:1...28)
        if let preview { Section("精确分摊预览") { ForEach(preview){ p in LabeledContent("第\(p.index)期 · \(p.monthKey)",value:"本金\(money(p.principalMinor)) + 费用\(money(p.feeMinor)) = \(money(p.totalMinor))") }; LabeledContent("合计",value:money(preview.reduce(0){$0+$1.totalMinor})) } }
        if plan != nil { Button("删除计划（保留原消费）",role:.destructive){ archive() } }
    }.navigationTitle(plan == nil ? "录入分期" : "编辑分期").toolbar{ToolbarItem(placement:.cancellationAction){Button("取消"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("保存",action:save).disabled(preview == nil || title.isEmpty)}}.onAppear{ledgerID=ledgerID ?? ledgers.first?.id}.alert("无法保存",isPresented:.constant(error != nil)){Button("好"){error=nil}}message:{Text(error ?? "")} } }
    private var candidates:[SumiTransaction]{transactions.filter{$0.accountID==account.id && $0.kind == .expense && $0.currencyCode==account.currencyCode}}
    private func parse(_ s:String)->Int64?{Decimal(string:s).map{NSDecimalNumber(decimal:$0*100).int64Value}}
    private var preview:[InstallmentPeriod]?{guard let p=parse(principal),let f=parse(fee)else{return nil};return try? InstallmentPlanService.periods(principal:p,fee:f,count:count,firstMonth:firstMonth)}
    private func money(_ v:Int64)->String{(Decimal(v)/100).formatted(.currency(code:account.currencyCode))}
    private func save(){guard let p=parse(principal),let f=parse(fee)else{return};do{if let plan{try InstallmentPlanService.update(plan,title:title,principal:p,fee:f,count:count,firstMonth:firstMonth,dueDay:dueDay,allocations:allocations,context:context)}else{_ = try InstallmentPlanService.create(account:account,existingPurchase:usesExisting ? candidates.first{$0.id==sourceID}:nil,newTitle:title,ledgerID:usesExisting ? nil:ledgerID,principal:p,fee:f,count:count,firstMonth:firstMonth,dueDay:dueDay,context:context)};dismiss()}catch{self.error=error.localizedDescription}}
    private func archive(){guard let plan else{return};do{try InstallmentPlanService.archive(plan,context:context);dismiss()}catch{self.error=error.localizedDescription}}
}
#endif
