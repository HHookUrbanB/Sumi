import SwiftData
import SwiftUI
import UIKit

struct TransactionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    @Query(sort: \Account.name) private var accounts: [Account]
    @Query(sort: \LedgerCategory.name) private var categories: [LedgerCategory]
    @Query private var allComponents: [TransactionComponent]

    let transaction: SumiTransaction?
    let duplicateSource: SumiTransaction?

    @State private var kind: TransactionKind = .expense
    @State private var amountText = ""
    @State private var occurredAt = Date()
    @State private var ledgerID: UUID?
    @State private var accountID: UUID?
    @State private var destinationAccountID: UUID?
    @State private var destinationAmountText = ""
    @State private var categoryID: UUID?
    @State private var currencyCode = "CNY"
    @State private var counterparty = ""
    @State private var note = ""
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var categoryWasClearedForLedgerChange = false
    @State private var showsComponents = false
    @State private var componentTexts: [TransactionComponentKind: String] = [:]
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true

    private var locksTransactionKind: Bool {
        duplicateSource != nil || transaction?.sourceFingerprint != nil || transaction?.relatedTransactionID != nil || transaction?.transferGroupID != nil
    }

    init(transaction: SumiTransaction? = nil, defaultAccountID: UUID? = nil, defaultKind: TransactionKind = .expense) {
        self.transaction = transaction
        self.duplicateSource = nil
        _kind = State(initialValue: transaction?.kind ?? defaultKind)
        _amountText = State(initialValue: transaction.map { (Decimal($0.amountMinor) / 100).formatted(.number.precision(.fractionLength(2))) } ?? "")
        _occurredAt = State(initialValue: transaction?.occurredAt ?? Date())
        _ledgerID = State(initialValue: transaction?.ledgerID)
        _accountID = State(initialValue: transaction?.accountID ?? defaultAccountID)
        _destinationAccountID = State(initialValue: transaction?.destinationAccountID)
        _destinationAmountText = State(initialValue: transaction?.destinationAmountMinor.map { (Decimal($0) / 100).formatted(.number.precision(.fractionLength(2))) } ?? "")
        _categoryID = State(initialValue: transaction?.categoryID)
        _currencyCode = State(initialValue: transaction?.currencyCode ?? "CNY")
        _counterparty = State(initialValue: transaction?.counterparty ?? "")
        _note = State(initialValue: transaction?.note ?? "")
    }

    init(duplicateOf source: SumiTransaction) {
        self.transaction = nil
        self.duplicateSource = source
        _kind = State(initialValue: source.kind)
        _amountText = State(initialValue: (Decimal(source.amountMinor) / 100).formatted(.number.precision(.fractionLength(2))))
        _occurredAt = State(initialValue: .now)
        _ledgerID = State(initialValue: source.ledgerID)
        _accountID = State(initialValue: source.accountID)
        _destinationAccountID = State(initialValue: nil)
        _destinationAmountText = State(initialValue: "")
        _categoryID = State(initialValue: source.categoryID)
        _currencyCode = State(initialValue: source.currencyCode)
        _counterparty = State(initialValue: source.counterparty)
        _note = State(initialValue: source.note)
    }

    private var selectedAccount: Account? { accounts.first { $0.id == accountID } }
    private var selectedDestinationAccount: Account? { accounts.first { $0.id == destinationAccountID } }
    private var isCrossCurrencyTransfer: Bool {
        kind == .transfer && selectedDestinationAccount?.currencyCode != nil
            && selectedDestinationAccount?.currencyCode != currencyCode
    }
    private var availableCategories: [LedgerCategory] {
        let requiredKind: CategoryKind = kind == .expense ? .expense : .income
        return kind == .sharedContribution ? [] : categories.filter {
            $0.kind == requiredKind && !$0.isArchived && ($0.ledgerID == nil || $0.ledgerID == ledgerID)
        }
    }
    private var availableTransactionKinds: [TransactionKind] {
        let internalKinds: Set<TransactionKind> = [.sharedContribution, .sharedYield]
        return kind == .sharedContribution || transaction?.kind == .sharedContribution
            ? TransactionKind.allCases.filter { $0 != .sharedYield }
            : TransactionKind.allCases.filter { !internalKinds.contains($0) }
    }
    private func parsedMinor(_ text: String) -> Int64? {
        let normalized = text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let decimal = Decimal(string: normalized), decimal > 0 else { return nil }
        var value = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
    private var parsedAmountMinor: Int64? { parsedMinor(amountText) }
    private var parsedDestinationAmountMinor: Int64? { parsedMinor(destinationAmountText) }
    private var canSave: Bool {
        guard !isSaving, parsedAmountMinor != nil, ledgerID != nil, accountID != nil else { return false }
        if kind == .sharedContribution {
            guard let selectedAccount, SharedWalletIdentity.isSharedWallet(selectedAccount) else { return false }
        }
        if showsComponents && TransactionComponentService.total(componentValues) != parsedAmountMinor { return false }
        guard kind == .transfer else { return true }
        guard destinationAccountID != nil, destinationAccountID != accountID else { return false }
        return !isCrossCurrencyTransfer || parsedDestinationAmountMinor != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("这笔是什么") {
                    Picker("类型", selection: $kind) {
                        ForEach(availableTransactionKinds) { item in
                            Label(item.title, systemImage: item.systemImage).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(locksTransactionKind)
                    if duplicateSource != nil {
                        Text("复制草稿仅支持普通收入或支出；保存后会生成一条独立的新记录。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if locksTransactionKind {
                        Text("这笔交易来自导入或带有关联关系，不能在此更改交易类型，以免破坏来源或双边关系。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if kind == .sharedContribution {
                        Text("增加共同钱包全额余额，但不计为本人收入；个人份额保持未分配。本人从自己的账户存入时，请使用“转账”。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("金额和时间") {
                    HStack {
                        Text(CurrencyOption.supported.first { $0.code == currencyCode }?.symbol ?? currencyCode)
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .font(.title2.monospacedDigit())
                    }
                    DatePicker("时间", selection: $occurredAt)
                    Picker("币种", selection: $currencyCode) {
                        ForEach(CurrencyOption.supported) { currency in
                            Text("\(currency.code) · \(currency.name)").tag(currency.code)
                        }
                    }
                }
                Section("记到哪里") {
                    Picker("账本", selection: $ledgerID) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(ledgers) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Picker(kind == .transfer ? "转出账户" : "账户", selection: $accountID) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(accounts.filter {
                            !$0.isArchived && (kind != .sharedContribution || SharedWalletIdentity.isSharedWallet($0))
                        }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("transaction-account")
                    if kind == .transfer {
                        Picker("转入账户", selection: $destinationAccountID) {
                            Text("请选择").tag(UUID?.none)
                            ForEach(accounts.filter { !$0.isArchived && $0.id != accountID }) { Text($0.name).tag(Optional($0.id)) }
                        }
                        if isCrossCurrencyTransfer, let destinationCurrency = selectedDestinationAccount?.currencyCode {
                            HStack {
                                Text(CurrencyOption.supported.first { $0.code == destinationCurrency }?.symbol ?? destinationCurrency)
                                    .foregroundStyle(.secondary)
                                TextField("实际转入金额", text: $destinationAmountText)
                                    .keyboardType(.decimalPad)
                                    .font(.title3.monospacedDigit())
                            }
                            Text("请填写目标账户的实际入账金额；兑换关系会按两端金额原样保存。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if kind != .openingBalance && kind != .sharedContribution {
                        Picker("分类", selection: $categoryID) {
                            Text("暂不分类").tag(UUID?.none)
                            ForEach(availableCategories) { Text($0.name).tag(Optional($0.id)) }
                        }
                        if categoryWasClearedForLedgerChange {
                            Text("切换账本后已清空原分类，请从新账本自己的分类中重新选择，或暂存为未分类。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                Section("补充信息") {
                    TextField("商家或对方", text: $counterparty)
                    TextField("写点备注（可选）", text: $note, axis: .vertical).lineLimit(2...4)
                }
                if [.expense, .income, .refund, .reimbursement, .investmentIncome].contains(kind) {
                    Section {
                        DisclosureGroup("金额组成与优惠", isExpanded: $showsComponents) {
                            ForEach(TransactionComponentKind.allCases) { component in
                                HStack {
                                    Text(component.title)
                                    Spacer()
                                    TextField("0.00", text: componentBinding(component)).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                                }
                            }
                            LabeledContent("组成后合计", value: money(TransactionComponentService.total(componentValues)))
                            if let total = parsedAmountMinor, TransactionComponentService.total(componentValues) != total {
                                Text("还差 \(money(total - TransactionComponentService.total(componentValues))) 才与交易总额守恒。")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                    } footer: { Text("手续费、利息、运费、税费和服务费为加项，优惠为减项；这里只拆分当前交易，不新增资金流水。") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .tint(Color(red: 0.48, green: 0.36, blue: 0.76))
            .navigationTitle(duplicateSource != nil ? "复制为新记录" : (transaction == nil ? "记一笔" : "编辑交易"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!canSave) }
            }
            .onAppear {
                ledgerID = ledgerID ?? ledgers.first?.id
                accountID = accountID ?? accounts.first?.id
                if let selectedAccount { currencyCode = selectedAccount.currencyCode }
                loadComponents()
            }
            .onChange(of: kind) {
                categoryID = nil
                if kind != .transfer {
                    destinationAccountID = nil
                    destinationAmountText = ""
                }
            }
            .onChange(of: accountID) {
                if let selectedAccount { currencyCode = selectedAccount.currencyCode }
            }
            .onChange(of: destinationAccountID) { previous, current in
                if previous != current && transaction?.destinationAccountID != current {
                    destinationAmountText = ""
                }
            }
            .onChange(of: ledgerID) { previousLedgerID, newLedgerID in
                guard previousLedgerID != nil, previousLedgerID != newLedgerID, categoryID != nil else { return }
                categoryID = nil
                categoryWasClearedForLedgerChange = true
            }
            .alert("无法保存", isPresented: .constant(saveError != nil)) {
                Button("好") { saveError = nil }
            } message: { Text(saveError ?? "") }
        }
    }

    private func save() {
        guard !isSaving, let amountMinor = parsedAmountMinor, let ledgerID, let accountID else { return }
        if kind == .sharedContribution {
            guard let selectedAccount, SharedWalletIdentity.isSharedWallet(selectedAccount) else {
                saveError = "“对方存入共同钱包”只能记入支付宝小荷包账户。"
                return
            }
        }
        isSaving = true
        let cleanCounterparty = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let destinationAmountMinor = isCrossCurrencyTransfer ? parsedDestinationAmountMinor : nil
        let destinationCurrencyCode = isCrossCurrencyTransfer ? selectedDestinationAccount?.currencyCode : nil
        var savedTransaction: SumiTransaction?
        if let transaction {
            transaction.kind = kind
            transaction.occurredAt = occurredAt
            transaction.amountMinor = amountMinor
            transaction.currencyCode = currencyCode
            transaction.ledgerID = ledgerID
            transaction.accountID = accountID
            transaction.destinationAccountID = kind == .transfer ? destinationAccountID : nil
            transaction.destinationAmountMinor = kind == .transfer ? destinationAmountMinor : nil
            transaction.destinationCurrencyCode = kind == .transfer ? destinationCurrencyCode : nil
            transaction.categoryID = kind == .transfer || kind == .openingBalance || kind == .sharedContribution ? nil : categoryID
            if kind == .transfer && transaction.transferGroupID == nil { transaction.transferGroupID = UUID() }
            if kind != .transfer { transaction.transferGroupID = nil }
            transaction.counterparty = cleanCounterparty
            transaction.note = cleanNote
            transaction.updatedAt = .now
            savedTransaction = transaction
        } else if let duplicateSource, let copy = SumiTransaction.duplicateDraft(from: duplicateSource, occurredAt: occurredAt) {
            copy.kind = kind
            copy.amountMinor = amountMinor
            copy.currencyCode = currencyCode
            copy.ledgerID = ledgerID
            copy.accountID = accountID
            copy.categoryID = categoryID
            copy.counterparty = cleanCounterparty
            copy.note = cleanNote
            modelContext.insert(copy)
            savedTransaction = copy
        } else {
            let created = SumiTransaction(
                kind: kind,
                occurredAt: occurredAt,
                amountMinor: amountMinor,
                currencyCode: currencyCode,
                ledgerID: ledgerID,
                accountID: accountID,
                destinationAccountID: kind == .transfer ? destinationAccountID : nil,
                destinationAmountMinor: kind == .transfer ? destinationAmountMinor : nil,
                destinationCurrencyCode: kind == .transfer ? destinationCurrencyCode : nil,
                categoryID: kind == .transfer || kind == .openingBalance || kind == .sharedContribution ? nil : categoryID,
                transferGroupID: kind == .transfer ? UUID() : nil,
                counterparty: cleanCounterparty,
                note: cleanNote
            )
            modelContext.insert(created); savedTransaction = created
        }
        do {
            if showsComponents, let savedTransaction {
                try TransactionComponentService.replace(for: savedTransaction, values: componentValues, context: modelContext)
            }
            try modelContext.save()
            if hapticsEnabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            dismiss()
        } catch {
            modelContext.rollback()
            saveError = error.localizedDescription
            isSaving = false
        }
    }

    private var componentValues: [TransactionComponentKind: Int64] {
        Dictionary(uniqueKeysWithValues: TransactionComponentKind.allCases.map { kind in
            let text = componentTexts[kind, default: ""]
            let value = Decimal(string: text).map { NSDecimalNumber(decimal: $0 * 100).int64Value } ?? 0
            return (kind, max(0, value))
        })
    }
    private func componentBinding(_ kind: TransactionComponentKind) -> Binding<String> {
        Binding(get: { componentTexts[kind, default: ""] }, set: { componentTexts[kind] = $0 })
    }
    private func loadComponents() {
        guard let transaction else { return }
        let rows = allComponents.filter { $0.transactionID == transaction.id }
        guard !rows.isEmpty else { return }
        showsComponents = true
        for row in rows { componentTexts[row.kind] = (Decimal(row.amountMinor) / 100).formatted(.number.precision(.fractionLength(2))) }
    }
    private func money(_ minor: Int64) -> String { (Decimal(minor) / 100).formatted(.currency(code: currencyCode)) }
}

extension SumiTransaction {
    static func duplicateDraft(from source: SumiTransaction, occurredAt: Date = .now) -> SumiTransaction? {
        guard source.kind == .income || source.kind == .expense else { return nil }
        let now = Date.now
        return SumiTransaction(
            kind: source.kind,
            occurredAt: occurredAt,
            amountMinor: source.amountMinor,
            currencyCode: source.currencyCode,
            ledgerID: source.ledgerID,
            accountID: source.accountID,
            categoryID: source.categoryID,
            counterparty: source.counterparty,
            note: source.note,
            createdAt: now,
            updatedAt: now
        )
    }
}
