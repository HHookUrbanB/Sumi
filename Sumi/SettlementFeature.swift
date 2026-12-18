import SwiftData
import SwiftUI

enum SettlementKind: String, CaseIterable, Identifiable {
    case sharedExpense, reimbursement
    var id: String { rawValue }
    var title: String { self == .sharedExpense ? "AA 垫付" : "费用报销" }
    var icon: String { self == .sharedExpense ? "person.2.fill" : "briefcase.fill" }
}

@Model final class SettlementCase {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var operationID: UUID
    var kindRawValue: String
    var title: String
    var currencyCode: String
    var originalAmountMinor: Int64
    var personalShareMinor: Int64
    var committedReceivableMinor: Int64
    var receivedMinor: Int64
    var ledgerID: UUID
    var cashAccountID: UUID
    var receivableAccountID: UUID
    var expenseTransactionID: UUID
    var receivableTransactionID: UUID
    var createdAt: Date
    var isCancelled: Bool

    init(id: UUID = UUID(), operationID: UUID, kind: SettlementKind, title: String, currencyCode: String,
         originalAmountMinor: Int64, personalShareMinor: Int64, committedReceivableMinor: Int64,
         ledgerID: UUID, cashAccountID: UUID, receivableAccountID: UUID,
         expenseTransactionID: UUID, receivableTransactionID: UUID, createdAt: Date = .now) {
        self.id = id; self.operationID = operationID; self.kindRawValue = kind.rawValue; self.title = title
        self.currencyCode = currencyCode; self.originalAmountMinor = originalAmountMinor
        self.personalShareMinor = personalShareMinor; self.committedReceivableMinor = committedReceivableMinor
        self.receivedMinor = 0; self.ledgerID = ledgerID; self.cashAccountID = cashAccountID
        self.receivableAccountID = receivableAccountID; self.expenseTransactionID = expenseTransactionID
        self.receivableTransactionID = receivableTransactionID; self.createdAt = createdAt; self.isCancelled = false
    }
    var kind: SettlementKind { SettlementKind(rawValue: kindRawValue) ?? .sharedExpense }
    var outstandingMinor: Int64 { max(0, committedReceivableMinor - receivedMinor) }
}

@Model final class SettlementPayment {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var operationID: UUID
    var caseID: UUID
    var amountMinor: Int64
    var transactionID: UUID
    var receivedAt: Date
    var isReversed: Bool
    init(id: UUID = UUID(), operationID: UUID, caseID: UUID, amountMinor: Int64, transactionID: UUID, receivedAt: Date = .now) {
        self.id = id; self.operationID = operationID; self.caseID = caseID; self.amountMinor = amountMinor
        self.transactionID = transactionID; self.receivedAt = receivedAt; self.isReversed = false
    }
}

@Model final class SettlementOperation {
    @Attribute(.unique) var id: UUID
    var type: String
    var caseID: UUID
    var paymentID: UUID?
    var transactionID: UUID
    var secondaryTransactionID: UUID?
    var kindRawValue: String?
    var title: String?
    var currencyCode: String?
    var amountMinor: Int64
    var personalShareMinor: Int64
    var ledgerID: UUID?
    var cashAccountID: UUID?
    var receivableAccountID: UUID?
    var categoryID: UUID?
    var createdAt: Date

    init(id: UUID, type: String, caseID: UUID, paymentID: UUID? = nil, transactionID: UUID,
         secondaryTransactionID: UUID? = nil, kind: SettlementKind? = nil, title: String? = nil,
         currencyCode: String? = nil, amountMinor: Int64 = 0, personalShareMinor: Int64 = 0,
         ledgerID: UUID? = nil, cashAccountID: UUID? = nil, receivableAccountID: UUID? = nil,
         categoryID: UUID? = nil, createdAt: Date = .now) {
        self.id = id; self.type = type; self.caseID = caseID; self.paymentID = paymentID
        self.transactionID = transactionID; self.secondaryTransactionID = secondaryTransactionID
        self.kindRawValue = kind?.rawValue; self.title = title; self.currencyCode = currencyCode
        self.amountMinor = amountMinor; self.personalShareMinor = personalShareMinor
        self.ledgerID = ledgerID; self.cashAccountID = cashAccountID; self.receivableAccountID = receivableAccountID
        self.categoryID = categoryID; self.createdAt = createdAt
    }
}

@MainActor enum SettlementStore {
    static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let schema = Schema([SettlementCase.self, SettlementPayment.self, SettlementOperation.self])
        if inMemory { return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)) }
        let base = SumiUITestStore.directory ?? URL.applicationSupportDirectory.appending(path: "Sumi", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let config = ModelConfiguration("SumiSettlements", schema: schema, url: base.appending(path: "settlements.store"))
        return try ModelContainer(for: schema, configurations: config)
    }
}

enum SettlementError: LocalizedError {
    case invalidAmount, currencyMismatch, overpayment, alreadyPaid, duplicateOperation, missingTransaction, inconsistentStores
    var errorDescription: String? {
        switch self {
        case .invalidAmount: "金额必须大于零，且个人承担与应收之和必须等于实际付款。"
        case .currencyMismatch: "首版仅支持同币种垫付与回款。"
        case .overpayment: "到账金额不能超过当前未收金额。"
        case .alreadyPaid: "已有到账记录，请先逐笔撤销后再取消原垫付。"
        case .duplicateOperation: "这次操作已经处理，请勿重复提交。"
        case .missingTransaction: "关联流水已不存在，无法安全执行。"
        case .inconsistentStores: "账务记录需要恢复，请重新打开 AA 与报销后再试。"
        }
    }
}

@MainActor enum SettlementService {
    static func create(kind: SettlementKind, title: String, total: Int64, personal: Int64, currency: String,
                       ledgerID: UUID, cashAccount: Account, categoryID: UUID?, operationID: UUID,
                       main: ModelContext, settlements: ModelContext,
                       afterMainSave: (() throws -> Void)? = nil) throws -> SettlementCase {
        guard total > 0, personal >= 0, personal <= total else { throw SettlementError.invalidAmount }
        guard cashAccount.currencyCode == currency else { throw SettlementError.currencyMismatch }
        let existingOperations = try settlements.fetch(FetchDescriptor<SettlementCase>())
        guard !existingOperations.contains(where: { $0.operationID == operationID }) else { throw SettlementError.duplicateOperation }
        let committed = total - personal
        guard committed > 0 else { throw SettlementError.invalidAmount }
        let receivable = try receivableAccount(currency: currency, main: main)
        let caseID = UUID(), expenseID = UUID(), transferID = UUID(), createdAt = Date.now
        let operation = SettlementOperation(id: operationID, type: "create", caseID: caseID,
                                            transactionID: expenseID, secondaryTransactionID: transferID,
                                            kind: kind, title: title, currencyCode: currency,
                                            amountMinor: total, personalShareMinor: personal, ledgerID: ledgerID,
                                            cashAccountID: cashAccount.id, receivableAccountID: receivable.id,
                                            categoryID: categoryID, createdAt: createdAt)
        settlements.insert(operation)
        do { try settlements.save() } catch { main.rollback(); throw error }
        let expense = SumiTransaction(id: expenseID, kind: .expense, occurredAt: createdAt, amountMinor: personal, currencyCode: currency,
                                      ledgerID: ledgerID, accountID: cashAccount.id, categoryID: categoryID,
                                      counterparty: title, note: kind.title)
        let transfer = SumiTransaction(id: transferID, kind: .transfer, occurredAt: createdAt, amountMinor: committed, currencyCode: currency,
                                       ledgerID: ledgerID, accountID: cashAccount.id, destinationAccountID: receivable.id,
                                       transferGroupID: UUID(), counterparty: title, note: "待收 · \(kind.title)")
        main.insert(expense); main.insert(transfer)
        do { try main.save() }
        catch { main.rollback(); settlements.delete(operation); try? settlements.save(); throw error }
        try afterMainSave?()
        let item = SettlementCase(id: caseID, operationID: operationID, kind: kind, title: title, currencyCode: currency,
                                  originalAmountMinor: total, personalShareMinor: personal, committedReceivableMinor: committed,
                                  ledgerID: ledgerID, cashAccountID: cashAccount.id, receivableAccountID: receivable.id,
                                  expenseTransactionID: expense.id, receivableTransactionID: transfer.id, createdAt: createdAt)
        settlements.insert(item); settlements.delete(operation)
        try settlements.save()
        return item
    }

    static func receive(_ amount: Int64, for item: SettlementCase, operationID: UUID,
                        main: ModelContext, settlements: ModelContext,
                        afterMainSave: (() throws -> Void)? = nil) throws -> SettlementPayment {
        guard amount > 0 else { throw SettlementError.invalidAmount }
        guard !item.isCancelled, amount <= item.outstandingMinor else { throw SettlementError.overpayment }
        let operations = try settlements.fetch(FetchDescriptor<SettlementPayment>())
        guard !operations.contains(where: { $0.operationID == operationID }) else { throw SettlementError.duplicateOperation }
        let paymentID = UUID(), transactionID = UUID(), receivedAt = Date.now
        let operation = SettlementOperation(id: operationID, type: "receive", caseID: item.id, paymentID: paymentID,
                                            transactionID: transactionID, amountMinor: amount, createdAt: receivedAt)
        settlements.insert(operation); try settlements.save()
        let transaction = SumiTransaction(id: transactionID, kind: .transfer, occurredAt: receivedAt, amountMinor: amount,
                                          currencyCode: item.currencyCode, ledgerID: item.ledgerID,
                                          accountID: item.receivableAccountID, destinationAccountID: item.cashAccountID,
                                          transferGroupID: UUID(), counterparty: item.title, note: "到账 · \(item.kind.title)")
        main.insert(transaction)
        do { try main.save() }
        catch { main.rollback(); settlements.delete(operation); try? settlements.save(); throw error }
        try afterMainSave?()
        let payment = SettlementPayment(id: paymentID, operationID: operationID, caseID: item.id,
                                        amountMinor: amount, transactionID: transaction.id, receivedAt: receivedAt)
        settlements.insert(payment); item.receivedMinor += amount; settlements.delete(operation)
        try settlements.save()
        return payment
    }

    static func reverse(_ payment: SettlementPayment, item: SettlementCase, main: ModelContext, settlements: ModelContext,
                        afterMainSave: (() throws -> Void)? = nil) throws {
        guard !payment.isReversed else { return }
        let id = payment.transactionID
        guard let transaction = try main.fetch(FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.id == id })).first else { throw SettlementError.missingTransaction }
        let operation = SettlementOperation(id: UUID(), type: "reverse", caseID: item.id, paymentID: payment.id,
                                            transactionID: id, amountMinor: payment.amountMinor)
        settlements.insert(operation); try settlements.save()
        main.delete(transaction)
        do { try main.save() }
        catch { main.rollback(); settlements.delete(operation); try? settlements.save(); throw error }
        try afterMainSave?()
        payment.isReversed = true; item.receivedMinor = max(0, item.receivedMinor - payment.amountMinor)
        settlements.delete(operation); try settlements.save()
    }

    static func cancel(_ item: SettlementCase, main: ModelContext, settlements: ModelContext,
                       afterMainSave: (() throws -> Void)? = nil) throws {
        guard item.receivedMinor == 0 else { throw SettlementError.alreadyPaid }
        let expenseID = item.expenseTransactionID, receivableID = item.receivableTransactionID
        let transactions = try main.fetch(FetchDescriptor<SumiTransaction>())
        guard let expense = transactions.first(where: { $0.id == expenseID }),
              let receivable = transactions.first(where: { $0.id == receivableID }) else { throw SettlementError.missingTransaction }
        let operation = SettlementOperation(id: UUID(), type: "cancel", caseID: item.id,
                                            transactionID: expenseID, secondaryTransactionID: receivableID)
        settlements.insert(operation); try settlements.save()
        main.delete(expense); main.delete(receivable)
        do { try main.save() }
        catch { main.rollback(); settlements.delete(operation); try? settlements.save(); throw error }
        try afterMainSave?()
        item.isCancelled = true; settlements.delete(operation); try settlements.save()
    }

    static func recover(main: ModelContext, settlements: ModelContext) throws {
        let operations = try settlements.fetch(FetchDescriptor<SettlementOperation>(sortBy: [SortDescriptor(\.createdAt)]))
        guard !operations.isEmpty else { return }
        let mainTransactions = try main.fetch(FetchDescriptor<SumiTransaction>())
        var cases = try settlements.fetch(FetchDescriptor<SettlementCase>())
        var payments = try settlements.fetch(FetchDescriptor<SettlementPayment>())
        for operation in operations {
            let primaryExists = mainTransactions.contains { $0.id == operation.transactionID }
            let secondaryExists = operation.secondaryTransactionID.map { id in mainTransactions.contains { $0.id == id } }
            switch operation.type {
            case "create":
                if primaryExists && secondaryExists == true && !cases.contains(where: { $0.id == operation.caseID }) {
                    guard let kindRaw = operation.kindRawValue, let kind = SettlementKind(rawValue: kindRaw),
                          let title = operation.title, let currency = operation.currencyCode,
                          let ledgerID = operation.ledgerID, let cashID = operation.cashAccountID,
                          let receivableID = operation.receivableAccountID, let transferID = operation.secondaryTransactionID else { throw SettlementError.inconsistentStores }
                    let item = SettlementCase(id: operation.caseID, operationID: operation.id, kind: kind, title: title,
                                              currencyCode: currency, originalAmountMinor: operation.amountMinor,
                                              personalShareMinor: operation.personalShareMinor,
                                              committedReceivableMinor: operation.amountMinor - operation.personalShareMinor,
                                              ledgerID: ledgerID, cashAccountID: cashID, receivableAccountID: receivableID,
                                              expenseTransactionID: operation.transactionID, receivableTransactionID: transferID,
                                              createdAt: operation.createdAt)
                    settlements.insert(item); cases.append(item)
                } else if primaryExists != (secondaryExists == true) { throw SettlementError.inconsistentStores }
            case "receive":
                if primaryExists && !payments.contains(where: { $0.operationID == operation.id }) {
                    guard let paymentID = operation.paymentID else { throw SettlementError.inconsistentStores }
                    let payment = SettlementPayment(id: paymentID, operationID: operation.id, caseID: operation.caseID,
                                                    amountMinor: operation.amountMinor, transactionID: operation.transactionID,
                                                    receivedAt: operation.createdAt)
                    settlements.insert(payment); payments.append(payment)
                }
            case "reverse":
                if !primaryExists, let paymentID = operation.paymentID,
                   let payment = payments.first(where: { $0.id == paymentID }) { payment.isReversed = true }
            case "cancel":
                if !primaryExists && secondaryExists == false,
                   let item = cases.first(where: { $0.id == operation.caseID }) { item.isCancelled = true }
                else if primaryExists != (secondaryExists == true) { throw SettlementError.inconsistentStores }
            default: throw SettlementError.inconsistentStores
            }
            settlements.delete(operation)
        }
        for item in cases {
            item.receivedMinor = payments.filter { $0.caseID == item.id && !$0.isReversed }.reduce(0) { $0 + $1.amountMinor }
        }
        try settlements.save()
    }

    private static func receivableAccount(currency: String, main: ModelContext) throws -> Account {
        let name = "待收款 · \(currency)"
        if let found = try main.fetch(FetchDescriptor<Account>()).first(where: { $0.name == name && $0.currencyCode == currency }) { return found }
        let account = Account(name: name, kind: .cash, currencyCode: currency)
        main.insert(account); return account
    }
}

struct SettlementRootView: View {
    @Environment(\.modelContext) private var mainContext
    @State private var container: ModelContainer?
    @State private var error: String?
    var body: some View {
        Group {
            if let container { SettlementListView(mainContext: mainContext).modelContainer(container) }
            else if let error { ContentUnavailableView("无法打开待收", systemImage: "exclamationmark.triangle", description: Text(error)) }
            else { ProgressView("正在准备待收清单…") }
        }
        .task {
            guard container == nil, error == nil else { return }
            do {
                let opened = try SettlementStore.makeContainer(inMemory: ProcessInfo.processInfo.arguments.contains("--ui-testing") && !SumiUITestStore.isDiskBacked)
                try SettlementService.recover(main: mainContext, settlements: opened.mainContext)
                container = opened
            }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct SettlementListView: View {
    let mainContext: ModelContext
    @Query(sort: \SettlementCase.createdAt, order: .reverse) private var cases: [SettlementCase]
    @State private var showsNew = false
    var body: some View {
        List {
            Section {
                ForEach(outstandingByCurrency, id: \.code) { balance in
                    LabeledContent("未收 — \(balance.code)") {
                        Text(Decimal(balance.amount) / 100, format: .currency(code: balance.code)).monospacedDigit()
                    }
                }
            } footer: { Text("不同币种不会合并；首版创建与到账必须使用同一币种。") }
            Section("待收与记录") {
                ForEach(activeCases) { item in
                    NavigationLink { SettlementDetailView(item: item, mainContext: mainContext) } label: { SettlementRow(item: item) }
                }
                if activeCases.isEmpty { Text("暂无待收记录").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("AA 与报销")
        .toolbar { Button { showsNew = true } label: { Label("新建", systemImage: "plus") } }
        .sheet(isPresented: $showsNew) { SettlementEditorView(mainContext: mainContext) }
    }
    private var outstandingByCurrency: [(code: String, amount: Int64)] {
        Dictionary(grouping: cases.filter { !$0.isCancelled && $0.outstandingMinor > 0 }, by: \.currencyCode)
            .map { (code: $0.key, amount: $0.value.reduce(0) { $0 + $1.outstandingMinor }) }
            .sorted { $0.code < $1.code }
    }
    private var activeCases: [SettlementCase] {
        cases.filter { !$0.isCancelled }.sorted {
            if ($0.outstandingMinor > 0) != ($1.outstandingMinor > 0) { return $0.outstandingMinor > 0 }
            return $0.createdAt > $1.createdAt
        }
    }
}

private struct SettlementRow: View {
    let item: SettlementCase
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(item.title, systemImage: item.kind.icon).font(.headline)
            Text(item.outstandingMinor == 0 ? "已结清" : "待收中")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(item.outstandingMinor == 0 ? .green : .orange)
            HStack { Text("应收 \(money(item.committedReceivableMinor))"); Spacer(); Text("已收 \(money(item.receivedMinor))"); Spacer(); Text("待收 \(money(item.outstandingMinor))").fontWeight(.semibold) }
                .font(.caption).foregroundStyle(.secondary)
        }.accessibilityIdentifier("settlement-case-\(item.id.uuidString)")
    }
    private func money(_ value: Int64) -> String { (Decimal(value) / 100).formatted(.currency(code: item.currencyCode)) }
}

private struct SettlementEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var settlements
    let mainContext: ModelContext
    @State private var ledgers: [Ledger] = []
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCategory] = []
    @State private var kind = SettlementKind.sharedExpense
    @State private var title = ""
    @State private var total = ""
    @State private var personal = ""
    @State private var ledgerID: UUID?
    @State private var accountID: UUID?
    @State private var categoryID: UUID?
    @State private var isSaving = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("类型") { Picker("类型", selection: $kind) { ForEach(SettlementKind.allCases) { Label($0.title, systemImage: $0.icon).tag($0) } } }
                Section("垫付") {
                    TextField(kind == .sharedExpense ? "例如：和朋友吃饭" : "例如：差旅报销", text: $title)
                        .accessibilityIdentifier("settlement-title")
                    TextField("实际付款", text: $total).keyboardType(.decimalPad)
                        .accessibilityIdentifier("settlement-total")
                    TextField("个人最终承担", text: $personal).keyboardType(.decimalPad)
                        .accessibilityIdentifier("settlement-personal")
                    if let committed { LabeledContent(kind == .sharedExpense ? "朋友应还" : "承诺应报", value: (Decimal(committed) / 100).formatted(.currency(code: selectedAccount?.currencyCode ?? "CNY"))) }
                }
                Section("记账位置") {
                    Picker("账本", selection: $ledgerID) { Text("请选择").tag(UUID?.none); ForEach(ledgers) { Text($0.name).tag(Optional($0.id)) } }
                    Picker("付款账户", selection: $accountID) { Text("请选择").tag(UUID?.none); ForEach(accounts.filter { !$0.isArchived && !$0.name.hasPrefix("待收款 ·") }) { Text("\($0.name) · \($0.currencyCode)").tag(Optional($0.id)) } }
                    Picker("个人支出分类", selection: $categoryID) { Text("暂不分类").tag(UUID?.none); ForEach(categories.filter { $0.kind == .expense && !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) } }
                }
            }
            .navigationTitle("新建 \(kind.title)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(!canSave || isSaving) } }
            .onAppear {
                ledgers = (try? mainContext.fetch(FetchDescriptor<Ledger>())) ?? []
                accounts = (try? mainContext.fetch(FetchDescriptor<Account>())) ?? []
                categories = (try? mainContext.fetch(FetchDescriptor<LedgerCategory>())) ?? []
                ledgerID = ledgerID ?? ledgers.first?.id
                accountID = accountID ?? accounts.first(where: { !$0.name.hasPrefix("待收款 ·") })?.id
            }
            .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
        }
    }
    private var selectedAccount: Account? { accounts.first { $0.id == accountID } }
    private var totalMinor: Int64? { minor(total) }
    private var personalMinor: Int64? { minor(personal) }
    private var committed: Int64? { guard let totalMinor, let personalMinor, totalMinor >= personalMinor else { return nil }; return totalMinor - personalMinor }
    private var canSave: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ledgerID != nil && selectedAccount != nil && (committed ?? 0) > 0 }
    private func minor(_ text: String) -> Int64? { Decimal(string: text).map { NSDecimalNumber(decimal: $0 * 100).int64Value } }
    private func save() {
        guard let totalMinor, let personalMinor, let ledgerID, let account = selectedAccount else { return }
        isSaving = true
        do {
            _ = try SettlementService.create(kind: kind, title: title.trimmingCharacters(in: .whitespacesAndNewlines), total: totalMinor, personal: personalMinor,
                                             currency: account.currencyCode, ledgerID: ledgerID, cashAccount: account, categoryID: categoryID,
                                             operationID: UUID(), main: mainContext, settlements: settlements)
            dismiss()
        } catch { self.error = error.localizedDescription; isSaving = false }
    }
}

private struct SettlementDetailView: View {
    @Environment(\.modelContext) private var settlements
    let item: SettlementCase
    let mainContext: ModelContext
    @State private var payments: [SettlementPayment] = []
    @State private var showsReceive = false
    @State private var error: String?
    var body: some View {
        List {
            Section("金额") {
                LabeledContent("实际付款", value: money(item.originalAmountMinor))
                LabeledContent("个人承担", value: money(item.personalShareMinor))
                LabeledContent(item.kind == .sharedExpense ? "朋友应还" : "承诺应报", value: money(item.committedReceivableMinor))
                LabeledContent("实际到账", value: money(item.receivedMinor))
                LabeledContent("尚未到账", value: money(item.outstandingMinor))
                    .accessibilityIdentifier("settlement-outstanding")
            }
            Section("到账记录") {
                ForEach(payments.filter { $0.caseID == item.id }) { payment in
                    HStack { VStack(alignment: .leading) { Text(money(payment.amountMinor)); Text(payment.receivedAt, format: .dateTime.year().month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }; Spacer()
                        if payment.isReversed { Text("已撤销").foregroundStyle(.secondary) }
                        else { Button("撤销", role: .destructive) { reverse(payment) } }
                    }
                }
                if payments.allSatisfy({ $0.caseID != item.id }) { Text("尚无实际到账；承诺不会自动视为已报。" ).foregroundStyle(.secondary) }
            }
            if item.outstandingMinor > 0 && !item.isCancelled { Button("登记到账") { showsReceive = true }.buttonStyle(.borderedProminent).accessibilityIdentifier("settlement-receive") }
            if !item.isCancelled { Button("取消这笔垫付", role: .destructive) { cancel() } }
        }
        .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsReceive, onDismiss: loadPayments) { ReceiveSettlementView(item: item, mainContext: mainContext) }
        .onAppear(perform: loadPayments)
        .alert("无法执行", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
    private func money(_ value: Int64) -> String { (Decimal(value) / 100).formatted(.currency(code: item.currencyCode)) }
    private func loadPayments() { payments = ((try? settlements.fetch(FetchDescriptor<SettlementPayment>())) ?? []).filter { $0.caseID == item.id } }
    private func reverse(_ payment: SettlementPayment) { do { try SettlementService.reverse(payment, item: item, main: mainContext, settlements: settlements); loadPayments() } catch { self.error = error.localizedDescription } }
    private func cancel() { do { try SettlementService.cancel(item, main: mainContext, settlements: settlements) } catch { self.error = error.localizedDescription } }
}

private struct ReceiveSettlementView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var settlements
    let item: SettlementCase; let mainContext: ModelContext
    @State private var amount = ""; @State private var isSaving = false; @State private var error: String?
    var body: some View {
        NavigationStack {
            Form { Section { LabeledContent("当前待收", value: (Decimal(item.outstandingMinor) / 100).formatted(.currency(code: item.currencyCode))); TextField("本次实际到账", text: $amount).keyboardType(.decimalPad).accessibilityIdentifier("settlement-receipt-amount") } footer: { Text("到账只减少应收并增加付款账户余额，不计作收入。") } }
            .navigationTitle("登记到账").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(isSaving || parsed == nil) } }
            .alert("无法保存", isPresented: .constant(error != nil)) { Button("好") { error = nil } } message: { Text(error ?? "") }
        }
    }
    private var parsed: Int64? { Decimal(string: amount).map { NSDecimalNumber(decimal: $0 * 100).int64Value }.flatMap { $0 > 0 ? $0 : nil } }
    private func save() { guard let parsed else { return }; isSaving = true; do { _ = try SettlementService.receive(parsed, for: item, operationID: UUID(), main: mainContext, settlements: settlements); dismiss() } catch { self.error = error.localizedDescription; isSaving = false } }
}
