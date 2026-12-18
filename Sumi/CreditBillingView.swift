import SwiftData
import SwiftUI

struct CreditBillingView: View {
    @Query private var accounts: [Account]
    @Query private var transactions: [SumiTransaction]
    @Query private var allocations: [CreditPaymentAllocation]
    @Query private var confirmations: [CreditStatementConfirmation]
    @Query private var installmentPlans: [InstallmentPlan]

    let account: Account
    let balanceMinor: Int64
    @State private var showsRepaymentEditor = false

    private var schedule: CreditBillingSchedule? {
        CreditBillingSchedule.fromInstallmentPlans(for: account, plans: installmentPlans,
                                                   transactions: transactions, allocations: allocations)
    }
    private var confirmedStatement: CreditStatementConfirmation? {
        confirmations.filter { $0.accountID == account.id && $0.statementTotalMinor == nil }
            .max { $0.monthKey < $1.monthKey }
    }
    private var confirmedRemainingMinor: Int64? {
        guard let confirmedStatement else { return nil }
        return CreditBillingCore.confirmedRemainingMinor(
            confirmedMinor: confirmedStatement.confirmedOutstandingMinor, confirmedAt: confirmedStatement.confirmedAt,
            accountID: account.id, monthKey: confirmedStatement.monthKey,
            allocations: allocations.map { .init(accountID: $0.accountID, targetMonth: $0.targetMonth,
                                                  amountMinor: $0.amountMinor, createdAt: $0.createdAt) })
    }
    private var reviewedMonthlyStatements: [CreditStatementConfirmation] {
        confirmations.filter { $0.accountID == account.id && $0.statementTotalMinor != nil }
            .sorted { $0.monthKey > $1.monthKey }
    }
    private var ledgerMonthSummaries: [CreditLedgerMonthSummary] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let entries = transactions.map {
            CreditLedgerEntry(occurredAt: $0.occurredAt, effectMinor: $0.balanceEffectMinor(for: account.id))
        }.filter { $0.effectMinor != 0 }
        return CreditBillingCore.ledgerMonthSummaries(entries: entries, currentBalanceMinor: balanceMinor,
                                                      calendar: calendar)
    }
    private var transactionCoverageText: String? {
        guard let first = transactions.min(by: { $0.occurredAt < $1.occurredAt })?.occurredAt,
              let last = transactions.max(by: { $0.occurredAt < $1.occurredAt })?.occurredAt else { return nil }
        return "\(first.formatted(date: .numeric, time: .omitted)) 至 \(last.formatted(date: .numeric, time: .omitted))"
    }
    private var recordedRepayments: [(CreditPaymentAllocation, SumiTransaction)] {
        allocations.filter { $0.accountID == account.id }.compactMap { allocation in
            transactions.first(where: { $0.id == allocation.transactionID }).map { (allocation, $0) }
        }.sorted { $0.1.occurredAt > $1.1.occurredAt }
    }

    init(account: Account, balanceMinor: Int64) {
        self.account = account
        self.balanceMinor = balanceMinor
        let accountID = account.id
        _transactions = Query(
            filter: #Predicate<SumiTransaction> {
                $0.accountID == accountID || $0.destinationAccountID == accountID
            },
            sort: [SortDescriptor(\SumiTransaction.occurredAt, order: .reverse)]
        )
    }

    var body: some View {
        let activeSchedule = schedule
        List {
            Section {
                LabeledContent(VerifiedCreditAccountTerms.balanceLabel(for: balanceMinor, account: account)) {
                    Text(money(VerifiedCreditAccountTerms.displayedMinor(for: balanceMinor, account: account)))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
                if let schedule = activeSchedule {
                    Label(schedule.sourceLabel, systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("账期按明确的还款计划归属，不按消费日或付款发生月推算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("分期管理") {
                NavigationLink { InstallmentPlansView(account: account) } label: { Label("通用订单分期方案", systemImage: "calendar.badge.clock") }
                Text("可选择已有消费或新建消费，二者互斥；只录入用户确认的本金、费用、期数与账期。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if VerifiedCreditAccountTerms.isPrepaidCredit(account) {
                Section("信用卡约定") {
                    LabeledContent("授信额度", value: money(0))
                    Text("此卡按预存型使用：只先存入再消费、不透支。正余额是存入的可用资金，负余额才是待还；额度为 0 不会把真实余额清零。若流水出现负余额，将保留并提示核查。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("月度资金记录") {
                    ForEach(ledgerMonthSummaries) { month in
                        CreditLedgerMonthSummaryRow(month: month, currencyCode: account.currencyCode,
                                                    prepaidOnly: true)
                    }
                    Text("按自然月汇总真实流水，不把存入或退款当成信用还款，也不按付款日推定账期。月末可用资金由当前余额向前回推。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let confirmation = confirmedStatement, let remaining = confirmedRemainingMinor {
                Section("\(Self.monthTitle(confirmation.monthKey))账单确认") {
                    LabeledContent("已确认剩余待还", value: money(remaining))
                    LabeledContent("还款日", value: "\(Self.monthTitle(confirmation.monthKey)) \(confirmation.dueDay) 日")
                    Text("这是用户确认时的剩余待还，不是账单总额。总额和累计已还金额未知时不显示虚构进度；此后只有明确分配到该账期的还款才会减少剩余金额。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button { showsRepaymentEditor = true } label: {
                        Label("记还款", systemImage: "creditcard.and.123")
                    }
                }
                Section("历史、当前与未来覆盖") {
                    if let transactionCoverageText {
                        LabeledContent("已导入流水范围", value: transactionCoverageText)
                    }
                    Text("历史流水可以按自然月核对；没有账单级证据的账期不会生成历史应还，没有已确认分期计划时也不生成未来应还。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("历史流水月视图（非账期）") {
                    ForEach(ledgerMonthSummaries) { month in
                        CreditLedgerMonthSummaryRow(month: month, currencyCode: account.currencyCode,
                                                    prepaidOnly: false)
                    }
                    Text("这里只汇总消费与入账，不按付款发生月推定对应账期。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !recordedRepayments.isEmpty {
                    Section("已记账还款") {
                        ForEach(recordedRepayments, id: \.0.id) { allocation, transaction in
                            NavigationLink {
                                CreditRepaymentEditor(creditAccount: account,
                                    defaultMonth: allocation.targetMonth,
                                    defaultAmountMinor: allocation.amountMinor,
                                    transaction: transaction, allocation: allocation)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("\(allocation.targetMonth) · \(money(allocation.amountMinor))")
                                    Text(transaction.occurredAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text("可点入修改付款来源、金额、时间和目标账期，或撤销整笔账本记录。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let schedule = activeSchedule {
                Section("最近状态") {
                    if let next = schedule.months.first(where: { $0.remainingMinor > 0 }) {
                        Label("下一未付账期：\(next.title)", systemImage: "calendar.badge.clock")
                        Text("该账期待还 \(money(next.remainingMinor))，来自已确认的分期计划。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("已确认分期均已分配还款", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                Section("未来还款计划") {
                    ForEach(schedule.months) { month in
                        NavigationLink {
                            CreditBillingMonthView(month: month, currencyCode: account.currencyCode)
                        } label: {
                            CreditBillingMonthRow(month: month, currencyCode: account.currencyCode)
                        }
                    }
                }

                Section("还款账期分配") {
                    NavigationLink("分配或修改还款目标月份") {
                        CreditAllocationListView(account: account, transactions: transactions,
                                                 allocations: allocations, months: schedule.months)
                    }
                    Text("只使用明确选择的目标账期；提前还款、多月还款和退款都不会按发生月份自动推断。未分配流水不会改变计划。")
                        .font(.caption).foregroundStyle(.secondary)
                }

            } else if !reviewedMonthlyStatements.isEmpty {
                Section("已核对月付账单") {
                    ForEach(reviewedMonthlyStatements) { statement in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(statement.monthKey).font(.headline)
                                Spacer()
                                Label("已结清", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                            LabeledContent("账单总额", value: money(statement.statementTotalMinor ?? 0))
                            if (statement.refundMinor ?? 0) > 0 {
                                LabeledContent("账单退款", value: money(statement.refundMinor ?? 0))
                            }
                            LabeledContent("账单记载已还", value: money(statement.repaidMinor ?? 0))
                            LabeledContent("剩余", value: money(statement.confirmedOutstandingMinor))
                            Text(statement.statementPeriod ?? "").font(.caption2).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }
                    Text("已还金额来自账单记载；具体付款账户未绑定时，不会创建任何还款流水。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if confirmedStatement != nil {
                Section("已核验账单状态") {
                    Label("当前账单已按用户确认保存", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("待还金额和还款日见上方。尚无可靠的下一账期金额或分期计划，因此不生成虚构的未来账单。")
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink("查看已有交易") {
                        AccountTransactionsView(account: account, balanceMinor: balanceMinor)
                    }
                }
            } else {
                Section("已核验账户状态") {
                    Label(verifiedCurrentStateTitle, systemImage: "checkmark.seal.fill")
                        .foregroundStyle(balanceMinor == 0 ? .green : .primary)
                    Text(verifiedCurrentStateExplanation)
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink("查看已有交易") {
                        AccountTransactionsView(account: account, balanceMinor: balanceMinor)
                    }
                }
            }

            Section {
                NavigationLink("查看交易流水") {
                    AccountTransactionsView(account: account, balanceMinor: balanceMinor)
                }
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsRepaymentEditor) {
            if let confirmedStatement, let remaining = confirmedRemainingMinor {
                CreditRepaymentEditor(creditAccount: account, defaultMonth: confirmedStatement.monthKey,
                                      defaultAmountMinor: remaining)
            }
        }
    }

    private var verifiedCurrentStateTitle: String {
        if VerifiedCreditAccountTerms.isPrepaidCredit(account) {
            return balanceMinor >= 0 ? "当前无透支，余额为已存入可用资金" : "当前存在待核对透支"
        }
        return balanceMinor == 0 ? "当前待还为 0" : "当前待还以账户真实余额显示"
    }

    private var verifiedCurrentStateExplanation: String {
        if VerifiedCreditAccountTerms.isPrepaidCredit(account) {
            return "该账户授信额度为 0，只能先存入再使用；正余额不记作欠款。没有可靠月账单时仅展示真实流水，不推测账期。"
        }
        return "此处使用已核对账户余额和真实流水。没有可靠账单日、还款日或未来分期证据时，不显示虚构月份，也不把资料缺口误写成欠款。"
    }

    private func money(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: account.currencyCode))
    }

    private static func monthTitle(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]) else { return key }
        return "\(year) 年 \(month) 月"
    }
}

struct CreditRepaymentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.name) private var accounts: [Account]
    @Query private var ledgers: [Ledger]
    let creditAccount: Account
    let transaction: SumiTransaction?
    let allocation: CreditPaymentAllocation?
    @State private var sourceAccountID: UUID?
    @State private var targetMonth: String
    @State private var amountText: String
    @State private var occurredAt: Date
    @State private var error: String?
    @State private var confirmsDelete = false

    init(creditAccount: Account, defaultMonth: String, defaultAmountMinor: Int64,
         transaction: SumiTransaction? = nil, allocation: CreditPaymentAllocation? = nil) {
        self.creditAccount = creditAccount; self.transaction = transaction; self.allocation = allocation
        _sourceAccountID = State(initialValue: transaction?.accountID)
        _targetMonth = State(initialValue: allocation?.targetMonth ?? defaultMonth)
        _amountText = State(initialValue: (Decimal(allocation?.amountMinor ?? defaultAmountMinor) / 100)
            .formatted(.number.precision(.fractionLength(2))))
        _occurredAt = State(initialValue: transaction?.occurredAt ?? .now)
    }

    private var sources: [Account] {
        accounts.filter { !$0.isArchived && $0.id != creditAccount.id && $0.kind != .credit &&
            $0.currencyCode == creditAccount.currencyCode }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("还款记录") {
                    LabeledContent("信用账户", value: creditAccount.name)
                    TextField("目标账期 YYYY-MM", text: $targetMonth)
                    Picker("付款来源", selection: $sourceAccountID) {
                        Text("请选择").tag(Optional<UUID>.none)
                        ForEach(sources) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("实际还款金额", text: $amountText).keyboardType(.decimalPad)
                    DatePicker("实际还款时间", selection: $occurredAt)
                }
                Section {
                    Text("这里只记录已经实际完成的还款，不会替你向银行或平台付款。目标账期必须明确选择；不会按付款日期自动推断。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if transaction != nil {
                    Section {
                        Button("撤销这笔还款记录", role: .destructive) { confirmsDelete = true }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(transaction == nil ? "记还款" : "修改还款")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .confirmationDialog("撤销还款记录？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("撤销账本记录", role: .destructive) { deleteRecord() }
                Button("取消", role: .cancel) { }
            } message: { Text("只删除 Sumi 中这笔转账和账期分配，不会撤销银行或平台里的真实还款。") }
            .onAppear {
                if sourceAccountID == nil {
                    sourceAccountID = sources.first?.id
                }
            }
        }
    }

    private func save() {
        guard targetMonth.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil,
              let sourceAccountID,
              let decimal = Decimal(string: amountText.replacingOccurrences(of: ",", with: "")), decimal > 0,
              let ledgerID = transaction?.ledgerID ?? ledgers.first?.id else {
            error = "请选择付款来源，并填写有效金额和 YYYY-MM 账期。"; return
        }
        let minor = NSDecimalNumber(decimal: decimal * 100).int64Value
        do {
            _ = try CreditRepaymentService.save(transaction: transaction, allocation: allocation,
                creditAccountID: creditAccount.id, sourceAccountID: sourceAccountID, ledgerID: ledgerID,
                currencyCode: creditAccount.currencyCode, targetMonth: targetMonth, amountMinor: minor,
                occurredAt: occurredAt, into: context)
            dismiss()
        } catch { context.rollback(); self.error = error.localizedDescription }
    }

    private func deleteRecord() {
        guard let transaction, let allocation else { return }
        do {
            try CreditRepaymentService.delete(transaction: transaction, allocation: allocation, from: context)
            dismiss()
        } catch { context.rollback(); self.error = error.localizedDescription }
    }
}

private struct CreditLedgerMonthSummaryRow: View {
    let month: CreditLedgerMonthSummary
    let currencyCode: String
    let prepaidOnly: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(month.monthKey).font(.headline)
                Spacer()
                Text(endingLabel).font(.caption).foregroundStyle(.secondary)
                Text(money(abs(month.endingBalanceMinor))).font(.caption.monospacedDigit())
            }
            HStack {
                amount("消费/转出", month.spentMinor)
                Spacer()
                amount("存入/退款", month.depositedOrRefundedMinor)
                Spacer()
                amount("净变化", month.netMinor)
            }
        }
        .padding(.vertical, 3)
    }

    private var endingLabel: String {
        if prepaidOnly { return month.endingBalanceMinor >= 0 ? "月末可用" : "月末待核查" }
        return month.endingBalanceMinor < 0 ? "月末待还" : "月末结余"
    }
    private func amount(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(money(value)).font(.caption.monospacedDigit())
        }
    }
    private func money(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: currencyCode))
    }
}

private struct CreditBillingMonthRow: View {
    let month: CreditBillingMonth
    let currencyCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(month.title).font(.headline)
                Spacer()
                Text(month.dueMinor == month.remainingMinor ? "待还" : "部分已还")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                billingAmount("应还", month.dueMinor)
                Spacer()
                billingAmount("已还", month.paidMinor)
                Spacer()
                billingAmount("剩余", month.remainingMinor)
            }
            ProgressView(value: month.progress)
                .tint(month.remainingMinor == 0 ? .green : Color(red: 0.48, green: 0.36, blue: 0.76))
        }
        .padding(.vertical, 4)
    }

    private func billingAmount(_ label: String, _ amount: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(Decimal(amount) / 100, format: .currency(code: currencyCode))
                .font(.caption.monospacedDigit())
        }
    }
}

private struct CreditBillingMonthView: View {
    let month: CreditBillingMonth
    let currencyCode: String
    @AppStorage("creditInstallmentShowsOriginalPurchase") private var showsOriginalPurchase = true
    @AppStorage("hideBillAmounts") private var hideBillAmounts = false

    var body: some View {
        List {
            Section("账期概览") {
                LabeledContent("应还", value: money(month.dueMinor))
                LabeledContent("已还", value: money(month.paidMinor))
                LabeledContent("剩余待还", value: money(month.remainingMinor))
                LabeledContent("还款日", value: "每月 30 日（短月待确认）")
                ProgressView(value: month.progress)
            }
            Section("分期") {
                Toggle("显示原始消费名称", isOn: $showsOriginalPurchase)
                ForEach(month.installments) { installment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(showsOriginalPurchase ? installment.title : "分期消费")
                            Spacer()
                            Text(money(installment.amountMinor)).monospacedDigit()
                        }
                        Text("剩余计划第 \(installment.sequence)/\(installment.total) 期 · 用户确认计划")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("隐藏只影响界面名称，不改变分期金额、期数或原始流水。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("消费") {
                Text("没有可可靠归属到此目标账期的新增消费。")
                    .foregroundStyle(.secondary)
            }
            Section("还款与调整") {
                Text("尚无已确认分配到此账期的还款、优惠或退款。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(month.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func money(_ minor: Int64) -> String {
        hideBillAmounts ? "••••" : (Decimal(minor) / 100).formatted(.currency(code: currencyCode))
    }
}

private struct CreditAllocationListView: View {
    let account: Account
    let transactions: [SumiTransaction]
    let allocations: [CreditPaymentAllocation]
    let months: [CreditBillingMonth]

    private var candidates: [SumiTransaction] {
        // Imported repayments keep the statement mapping of their source. Only
        // manual/new un-sourced rows (or rows already explicitly allocated)
        // enter this allocation workflow.
        let allocatedIDs = Set(allocations.map(\.transactionID))
        return transactions.filter {
            $0.balanceEffectMinor(for: account.id) > 0 && $0.kind != .openingBalance
                && ($0.sourceFingerprint == nil || allocatedIDs.contains($0.id))
        }
            .sorted { $0.occurredAt > $1.occurredAt }
    }

    var body: some View {
        List {
            if candidates.isEmpty {
                ContentUnavailableView("没有可分配还款", systemImage: "calendar.badge.clock")
            }
            ForEach(candidates) { transaction in
                NavigationLink {
                    CreditAllocationEditor(account: account, transaction: transaction,
                                           existing: allocations.filter { $0.transactionID == transaction.id }, months: months)
                } label: {
                    VStack(alignment: .leading) {
                        Text(transaction.counterparty.isEmpty ? transaction.kind.title : transaction.counterparty)
                        Text("\(transaction.occurredAt.formatted(date: .abbreviated, time: .shortened)) · \((Decimal(transaction.balanceEffectMinor(for: account.id)) / 100).formatted(.currency(code: account.currencyCode)))")
                            .font(.caption).foregroundStyle(.secondary)
                        let assigned = allocations.filter { $0.transactionID == transaction.id }.reduce(Int64.zero) { $0 + $1.amountMinor }
                        Text(assigned > 0 ? "已明确分配 \((Decimal(assigned) / 100).formatted(.currency(code: account.currencyCode)))" : "待分配：不会自动按发生月入账期")
                            .font(.caption).foregroundStyle(assigned > 0 ? .green : .orange)
                    }
                }
            }
        }
        .navigationTitle("还款目标账期")
    }
}

private struct CreditAllocationEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let account: Account
    let transaction: SumiTransaction
    let existing: [CreditPaymentAllocation]
    let months: [CreditBillingMonth]
    @State private var amounts: [String: String] = [:]
    @State private var error: String?

    init(account: Account, transaction: SumiTransaction, existing: [CreditPaymentAllocation], months: [CreditBillingMonth]) {
        self.account = account; self.transaction = transaction; self.existing = existing; self.months = months
        _amounts = State(initialValue: Dictionary(uniqueKeysWithValues: existing.map {
            ($0.targetMonth, (Decimal($0.amountMinor) / 100).formatted(.number.precision(.fractionLength(2))))
        }))
    }

    var body: some View {
        Form {
            Section("可分配金额") {
                Text((Decimal(transaction.balanceEffectMinor(for: account.id)) / 100).formatted(.currency(code: account.currencyCode)))
                Text("可分到一个或多个明确账期；清空金额即可删除该月分配。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("目标账期") {
                ForEach(months) { month in
                    HStack {
                        Text(month.title)
                        Spacer()
                        TextField("0.00", text: Binding(get: { amounts[month.id] ?? "" }, set: { amounts[month.id] = $0 }))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("分配还款")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) } }
    }

    private func save() {
        let parsed: [(String, Int64)] = amounts.compactMap { key, text in
            guard let decimal = Decimal(string: text.replacingOccurrences(of: ",", with: "")), decimal > 0 else { return nil }
            return (key, NSDecimalNumber(decimal: decimal * 100).int64Value)
        }
        let available = transaction.balanceEffectMinor(for: account.id)
        guard parsed.reduce(Int64.zero, { $0 + $1.1 }) <= available else {
            error = "分配合计不能超过这笔还款的实际入账金额。"; return
        }
        do {
            existing.forEach(context.delete)
            parsed.forEach { context.insert(CreditPaymentAllocation(transactionID: transaction.id, accountID: account.id,
                                                                     targetMonth: $0.0, amountMinor: $0.1)) }
            try context.save(); dismiss()
        } catch { context.rollback(); self.error = error.localizedDescription }
    }
}

private struct CreditBillingSchedule {
    let sourceLabel: String
    let months: [CreditBillingMonth]

    /// Builds the forward schedule from the user's confirmed installment plans
    /// on this account. Returns nil when there is no plan with a current or
    /// future period, so no month is ever invented.
    @MainActor
    static func fromInstallmentPlans(for account: Account, plans: [InstallmentPlan],
                                     transactions: [SumiTransaction],
                                     allocations: [CreditPaymentAllocation],
                                     now: Date = .now) -> CreditBillingSchedule? {
        let active = plans.filter { $0.accountID == account.id && !$0.isArchived }
        guard !active.isEmpty else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let currentKey = String(format: "%04d-%02d", calendar.component(.year, from: now), calendar.component(.month, from: now))
        var itemsByMonth: [String: [CreditInstallmentItem]] = [:]
        for plan in active {
            let periods = (try? InstallmentPlanService.periods(principal: plan.principalMinor, fee: plan.totalFeeMinor,
                                                                count: plan.periodCount, firstMonth: plan.firstMonthKey)) ?? []
            for period in periods where period.monthKey >= currentKey {
                itemsByMonth[period.monthKey, default: []].append(
                    .init(title: plan.title, amountMinor: period.totalMinor, sequence: period.index, total: plan.periodCount))
            }
        }
        guard !itemsByMonth.isEmpty else { return nil }
        let available = Dictionary(transactions.map { ($0.id, max(0, $0.balanceEffectMinor(for: account.id))) },
                                   uniquingKeysWith: { first, _ in first })
        let values = allocations.filter { $0.accountID == account.id }.map {
            CreditAllocationValue(transactionID: $0.transactionID, targetMonth: $0.targetMonth, amountMinor: $0.amountMinor)
        }
        let paidByMonth = CreditBillingCore.paidByMonth(allocations: values, availableByTransaction: available)
        let months = itemsByMonth.keys.sorted().compactMap { key -> CreditBillingMonth? in
            let parts = key.split(separator: "-")
            guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]) else { return nil }
            return CreditBillingMonth(year: year, month: month, installments: itemsByMonth[key] ?? [],
                                      paidMinor: paidByMonth[key] ?? 0)
        }
        return CreditBillingSchedule(sourceLabel: "来自已确认的分期计划", months: months)
    }
}

private struct CreditBillingMonth: Identifiable {
    let year: Int
    let month: Int
    let installments: [CreditInstallmentItem]
    let paidMinor: Int64

    var id: String { String(format: "%04d-%02d", year, month) }
    var title: String { "\(year) 年 \(month) 月" }
    var dueMinor: Int64 { installments.reduce(0) { $0 + $1.amountMinor } }
    var remainingMinor: Int64 { max(0, dueMinor - paidMinor) }
    var progress: Double { dueMinor == 0 ? 0 : Double(paidMinor) / Double(dueMinor) }
}

private struct CreditInstallmentItem: Identifiable {
    let title: String
    let amountMinor: Int64
    let sequence: Int
    let total: Int
    var id: String { "\(title)-\(sequence)-\(total)" }
}
