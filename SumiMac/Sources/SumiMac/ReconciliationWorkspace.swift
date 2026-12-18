import SwiftUI
import SumiMacCore

struct ReconciliationWorkspace: View {
    let snapshot: DesktopLedgerSnapshot
    @State private var selectedDate = Calendar.current.startOfDay(for: .now)
    @State private var document: ReconciliationDraftDocument
    @State private var selectedSourceID: UUID?
    @State private var editingID: UUID?
    @State private var mode = ReconciliationDraftMode.existingTransactionChange
    @State private var purpose = ""
    @State private var amountText = ""
    @State private var currency = ""
    @State private var account = ""
    @State private var suggestedType = ""
    @State private var category = ""
    @State private var uncertainty = ""
    @State private var status = ReconciliationDraftStatus.draft
    @State private var errorMessage: String?
    @State private var loadError: String?

    private let storeURL: URL
    private let isDemo: Bool
    private var dayTransactions: [DesktopTransaction] { DailyReconciliation.transactions(on: selectedDate, in: snapshot) }
    private var dayDrafts: [ReconciliationDraft] { ReconciliationDraftStore.drafts(on: selectedDate, in: document) }

    init(snapshot: DesktopLedgerSnapshot, isDemo: Bool) {
        self.snapshot = snapshot
        self.isDemo = isDemo
        let directory = URL.applicationSupportDirectory.appending(path: "SumiMacPreview", directoryHint: .isDirectory)
        let url = directory.appending(path: isDemo ? "reconciliation-demo-drafts.json" : "reconciliation-drafts.json")
        storeURL = url
        do {
            let initial = try ReconciliationDraftStore.load(from: url, baseSnapshotLabel: snapshot.label)
            _document = State(initialValue: initial)
        } catch {
            _document = State(initialValue: ReconciliationDraftDocument(baseSnapshotLabel: snapshot.label))
            _loadError = State(initialValue: "已有草稿无法读取。为保护原文件，本窗口不会保存或撤销草稿。请备份草稿文件后再检查。")
        }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                dateHeader
                if dayTransactions.isEmpty && dayDrafts.isEmpty {
                    ContentUnavailableView("尚无流水", systemImage: "calendar.badge.exclamationmark",
                                           description: Text("不代表当天没有消费。等待账单或你的说明，不会自动补金额或余额。"))
                } else {
                    List(selection: $selectedSourceID) {
                        Section("只读账本流水 · \(dayTransactions.count) 笔") {
                            ForEach(dayTransactions) { item in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack { Text(item.counterparty); Spacer(); Text(moneyText(item.amountMinor, item.currencyCode)).monospacedDigit() }
                                    Text("\(item.kind.title) · \(item.category) · \(item.accountDisplay)").font(.caption).foregroundStyle(.secondary)
                                }.tag(item.id)
                            }
                        }
                        Section("本地核账草稿 · \(dayDrafts.count) 条") {
                            ForEach(dayDrafts) { draft in
                                Button { beginEditing(draft) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack { Text(draft.userPlainLanguagePurpose); Spacer(); Text(draft.status.title).foregroundStyle(.secondary) }
                                        Text(draft.mode.title + " · " + (draft.proposedValue.amountMinor.map { moneyText($0, draft.proposedValue.currencyCode ?? "") } ?? "金额未知"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }.frame(minWidth: 430)
            if let loadError {
                ContentUnavailableView("草稿暂不可编辑", systemImage: "lock.doc", description: Text(loadError))
                    .frame(minWidth: 330, idealWidth: 390)
            } else {
                draftEditor.frame(minWidth: 330, idealWidth: 390)
            }
        }
        .alert("草稿未保存", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "未知错误") }
    }

    private var dateHeader: some View {
        HStack {
            Button { selectedDate = Calendar.current.date(byAdding: .day, value: -1, to: selectedDate)!; clearEditor() } label: { Label("前一天", systemImage: "chevron.left") }
            Spacer()
            DatePicker("核账日期", selection: Binding(get: { selectedDate }, set: { newDate in
                selectedDate = newDate
                clearEditor()
            }), in: ...Date(), displayedComponents: .date).labelsHidden()
            Button("回到今天") { selectedDate = Calendar.current.startOfDay(for: .now); clearEditor() }
            Spacer()
            Text(isDemo ? "演示草稿 · 与实际草稿分开" : snapshot.label)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.padding(12).background(.bar)
    }

    private var draftEditor: some View {
        Form {
            Section("草稿类型") {
                Picker("类型", selection: $mode) { ForEach(ReconciliationDraftMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .disabled(editingID != nil)
                if mode == .existingTransactionChange {
                    LabeledContent("来源流水", value: selectedSourceID?.uuidString ?? "请在左侧选择")
                } else {
                    Text("新流水草稿不关联已有 UUID；金额未知时可以留空。") .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("你的说明") {
                TextField("用大白话说明真实用途", text: $purpose, axis: .vertical)
                TextField("不确定点，例如付款账户待确认", text: $uncertainty, axis: .vertical)
            }
            Section("建议值") {
                TextField("金额（未知留空）", text: $amountText)
                TextField("币种（未知留空）", text: $currency)
                TextField("付款账户（未知留空）", text: $account)
                Picker("交易类型", selection: $suggestedType) {
                    Text("未判断").tag("")
                    ForEach(DesktopTransactionKind.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                TextField("分类（未知留空）", text: $category)
                Picker("确认状态", selection: $status) { ForEach(ReconciliationDraftStatus.allCases.filter { $0 != .withdrawn }, id: \.self) { Text($0.title).tag($0) } }
            }
            Section {
                HStack {
                    Button(editingID == nil ? "保存草稿" : "更新草稿") { saveDraft() }.buttonStyle(.borderedProminent)
                    Button("清空") { clearEditor() }
                    if let editingID { Button("撤销此草稿", role: .destructive) { withdraw(editingID) } }
                }
            }
        }.formStyle(.grouped)
    }

    private func saveDraft() {
        do {
            let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAmount.isEmpty && parseMinor(trimmedAmount) == nil {
                errorMessage = "金额格式无效；请输入最多两位小数，或者留空表示未知。"
                return
            }
            guard loadError == nil else { return }
            let prior = editingID.flatMap { id in document.drafts.first { $0.id == id } }
            let sourceID = prior?.sourceTransactionID ?? selectedSourceID
            let source = mode == .existingTransactionChange ? dayTransactions.first(where: { $0.id == sourceID }) : nil
            if let prior, prior.mode == .existingTransactionChange, source == nil {
                throw ReconciliationDraftError.sourceTransactionMissing
            }
            let date = prior?.date ?? source?.occurredAt ?? selectedDate
            let baseline = prior?.proposedValue ?? DraftFieldValues(date: date)
            let proposed = baseline.replacingEditableFields(amountMinor: parseMinor(amountText),
                currencyCode: emptyNil(currency), paymentAccount: emptyNil(account),
                transactionType: DesktopTransactionKind(rawValue: suggestedType), category: emptyNil(category))
            let draft = ReconciliationDraft(id: prior?.id ?? UUID(), mode: mode, date: date,
                sourceTransactionID: source?.id, userPlainLanguagePurpose: purpose,
                originalValue: prior?.originalValue ?? source.map(DraftFieldValues.init(transaction:)),
                proposedValue: proposed, status: status, uncertainty: uncertainty)
            var updated = document
            try ReconciliationDraftStore.upsert(draft, in: &updated, sourceTransactions: Set(snapshot.transactions.map(\.id)))
            try ReconciliationDraftStore.save(updated, replacing: document, to: storeURL)
            document = try ReconciliationDraftStore.load(from: storeURL, baseSnapshotLabel: updated.baseSnapshotLabel)
            clearEditor()
        } catch { errorMessage = error.localizedDescription }
    }

    private func beginEditing(_ draft: ReconciliationDraft) {
        editingID = draft.id; mode = draft.mode; selectedSourceID = draft.sourceTransactionID
        selectedDate = draft.date; purpose = draft.userPlainLanguagePurpose; uncertainty = draft.uncertainty
        amountText = draft.proposedValue.amountMinor.map { NSDecimalNumber(value: $0).dividing(by: 100).stringValue } ?? ""
        currency = draft.proposedValue.currencyCode ?? ""; account = draft.proposedValue.paymentAccount ?? ""
        suggestedType = draft.proposedValue.transactionType?.rawValue ?? ""; category = draft.proposedValue.category ?? ""; status = draft.status
    }

    private func withdraw(_ id: UUID) {
        guard loadError == nil else { return }
        var updated = document
        ReconciliationDraftStore.withdraw(id, in: &updated)
        do {
            try ReconciliationDraftStore.save(updated, replacing: document, to: storeURL)
            document = try ReconciliationDraftStore.load(from: storeURL, baseSnapshotLabel: updated.baseSnapshotLabel)
            clearEditor()
        } catch { errorMessage = error.localizedDescription }
    }

    private func clearEditor() {
        editingID = nil; selectedSourceID = nil; purpose = ""; amountText = ""; currency = ""; account = ""
        suggestedType = ""; category = ""; uncertainty = ""; status = .draft
    }

    private func parseMinor(_ value: String) -> Int64? {
        guard let decimal = Decimal(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var scaled = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard scaled == rounded else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
    private func emptyNil(_ value: String) -> String? { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func moneyText(_ minor: Int64, _ currency: String) -> String { (Decimal(minor) / 100).formatted(.currency(code: currency.isEmpty ? "CNY" : currency)) }
}
