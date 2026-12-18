import Foundation
import SwiftData
import SwiftUI

enum YieldRateMode: String, CaseIterable, Identifiable {
    case fixedAnnualRate, sevenDayAnnualized, perTenThousandYield
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fixedAnnualRate: "固定年利率"
        case .sevenDayAnnualized: "七日年化（估算）"
        case .perTenThousandYield: "万份收益（估算）"
        }
    }
}

@Model final class YieldConfiguration {
    @Attribute(.unique) var id: UUID
    var accountID: UUID
    var ledgerID: UUID
    var isEnabled: Bool
    var rateModeRawValue: String
    var annualRatePercentText: String
    var effectiveDate: Date
    var timeZoneIdentifier: String
    var promptHour: Int
    var promptMinute: Int
    var dayCount: Int
    var productName: String = ""
    var productCode: String = ""
    var shareClass: String = ""
    var createdAt: Date
    var validUntil: Date?
    var supersedesConfigurationID: UUID?
    var updatedAt: Date = Date()

    var rateMode: YieldRateMode {
        get { YieldRateMode(rawValue: rateModeRawValue) ?? .fixedAnnualRate }
        set { rateModeRawValue = newValue.rawValue }
    }

    init(id: UUID = UUID(), accountID: UUID, ledgerID: UUID, isEnabled: Bool = true,
         rateMode: YieldRateMode, annualRatePercentText: String, effectiveDate: Date,
         timeZoneIdentifier: String, promptHour: Int, promptMinute: Int, dayCount: Int = 365,
         productName: String = "", productCode: String = "", shareClass: String = "",
         createdAt: Date = .now, validUntil: Date? = nil, supersedesConfigurationID: UUID? = nil,
         updatedAt: Date = .now) {
        self.id = id; self.accountID = accountID; self.ledgerID = ledgerID; self.isEnabled = isEnabled
        self.rateModeRawValue = rateMode.rawValue; self.annualRatePercentText = annualRatePercentText
        self.effectiveDate = effectiveDate; self.timeZoneIdentifier = timeZoneIdentifier
        self.promptHour = promptHour; self.promptMinute = promptMinute; self.dayCount = dayCount
        self.productName = productName; self.productCode = productCode; self.shareClass = shareClass
        self.createdAt = createdAt; self.validUntil = validUntil
        self.supersedesConfigurationID = supersedesConfigurationID; self.updatedAt = updatedAt
    }
}

@Model final class YieldReviewRecord {
    @Attribute(.unique) var dedupeKey: String
    var id: UUID
    var configurationID: UUID
    var accountID: UUID
    var localDateKey: String
    var expectedMinor: Int64
    var confirmedMinor: Int64?
    var status: String
    var transactionID: UUID?
    var reviewedAt: Date

    init(configurationID: UUID, accountID: UUID, localDateKey: String, expectedMinor: Int64,
         confirmedMinor: Int64?, status: String, transactionID: UUID?, reviewedAt: Date = .now) {
        self.id = UUID(); self.configurationID = configurationID; self.accountID = accountID
        self.localDateKey = localDateKey; self.expectedMinor = expectedMinor
        self.confirmedMinor = confirmedMinor; self.status = status; self.transactionID = transactionID
        self.reviewedAt = reviewedAt; self.dedupeKey = "\(configurationID.uuidString)|\(localDateKey)"
    }
}

struct YieldConfirmationDraft: Identifiable {
    let configurationID: UUID
    let accountID: UUID
    let ledgerID: UUID
    let accountName: String
    let currencyCode: String
    let localDateKey: String
    let accrualDate: Date
    let expectedMinor: Int64
    let basisMinor: Int64
    let mode: YieldRateMode
    let rateText: String
    let hasSameDayActualCandidate: Bool
    let actualCandidateTransactionID: UUID?
    let actualCandidateMinor: Int64?
    let isSharedWallet: Bool
    var id: String { "\(configurationID.uuidString)|\(localDateKey)" }
}

@MainActor enum YieldConfirmationEngine {
    /// Plain copy of the fields needed here. Reading SwiftData properties is slow,
    /// so each transaction is read once instead of once per pending day.
    private struct Entry {
        let id: UUID
        let occurredAt: Date
        let effectMinor: Int64
        let amountMinor: Int64
        let isYield: Bool
        let sourceFingerprint: String?
    }

    static func pendingDrafts(context: ModelContext, now: Date = .now) throws -> [YieldConfirmationDraft] {
        // Retired versions remain eligible inside their original validity window.
        // This preserves missing-day review without applying a new rate backwards.
        let configurations = try context.fetch(FetchDescriptor<YieldConfiguration>()).filter { $0.isEnabled || $0.validUntil != nil }
        guard !configurations.isEmpty else { return [] }
        let accounts = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Account>()).map { ($0.id, $0) })
        var entriesByAccount: [UUID: [Entry]] = [:]
        let reviewed = Set(try context.fetch(FetchDescriptor<YieldReviewRecord>()).map(\.dedupeKey))
        var drafts: [YieldConfirmationDraft] = []

        for configuration in configurations {
            guard let account = accounts[configuration.accountID], !account.isArchived,
                  let timeZone = TimeZone(identifier: configuration.timeZoneIdentifier),
                  let annualPercent = Decimal(string: configuration.annualRatePercentText), annualPercent >= 0,
                  configuration.dayCount > 0 else { continue }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
            let today = calendar.startOfDay(for: now)
            let promptDate = calendar.date(bySettingHour: configuration.promptHour, minute: configuration.promptMinute, second: 0, of: today) ?? today
            let lastEligibleDay = now >= promptDate ? today : (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
            var day = calendar.startOfDay(for: configuration.effectiveDate)
            let configuredEnd = configuration.validUntil.map { calendar.startOfDay(for: $0) }
            let effectiveEnd = min(configuredEnd ?? lastEligibleDay, lastEligibleDay)
            guard day <= effectiveEnd else { continue }
            let entries = try entriesByAccount[account.id] ?? loadEntries(accountID: account.id, context: context)
            entriesByAccount[account.id] = entries
            // Entries are sorted by date and days only move forward, so one pass
            // keeps the running balance up to date for every day.
            var nextIndex = 0
            var runningMinor = account.historicalOpeningEffectMinor
            while day <= effectiveEnd {
                let key = localDateKey(day, calendar: calendar)
                let dedupeKey = "\(configuration.id.uuidString)|\(key)"
                if !reviewed.contains(dedupeKey) {
                    let start = day
                    let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
                    while nextIndex < entries.count, entries[nextIndex].occurredAt < start {
                        runningMinor += entries[nextIndex].effectMinor
                        nextIndex += 1
                    }
                    let basis = runningMinor
                    let expected = dailyYieldMinor(balanceMinor: basis, input: annualPercent,
                                                   mode: configuration.rateMode, dayCount: configuration.dayCount)
                    let candidates = entries[nextIndex...].prefix { $0.occurredAt < end }.filter {
                        $0.isYield && $0.sourceFingerprint != "YIELD-CONFIRMED|\(configuration.id.uuidString)|\(key)"
                    }
                    let candidate = candidates.count == 1 ? candidates[0] : nil
                    drafts.append(.init(configurationID: configuration.id, accountID: account.id, ledgerID: configuration.ledgerID,
                                        accountName: account.name, currencyCode: account.currencyCode, localDateKey: key,
                                        accrualDate: promptDateForDay(day, configuration: configuration, calendar: calendar),
                                        expectedMinor: expected, basisMinor: basis, mode: configuration.rateMode,
                                        rateText: configuration.annualRatePercentText, hasSameDayActualCandidate: !candidates.isEmpty,
                                        actualCandidateTransactionID: candidate?.id, actualCandidateMinor: candidate?.amountMinor,
                                        isSharedWallet: SharedWalletIdentity.isSharedWallet(account)))
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return drafts.sorted { ($0.localDateKey, $0.accountName) < ($1.localDateKey, $1.accountName) }
    }

    static func confirm(_ decisions: [YieldDecision], context: ModelContext) throws {
        let existingKeys = Set(try context.fetch(FetchDescriptor<YieldReviewRecord>()).map(\.dedupeKey))
        do {
            for decision in decisions {
                let draft = decision.draft
                let key = "\(draft.configurationID.uuidString)|\(draft.localDateKey)"
                if existingKeys.contains(key) { continue }
                if decision.isIncluded, let candidateID = draft.actualCandidateTransactionID,
                   let candidateMinor = draft.actualCandidateMinor, decision.actualMinor == candidateMinor {
                    context.insert(YieldReviewRecord(configurationID: draft.configurationID, accountID: draft.accountID,
                                                     localDateKey: draft.localDateKey, expectedMinor: draft.expectedMinor,
                                                     confirmedMinor: candidateMinor, status: "matched-existing", transactionID: candidateID))
                } else if decision.isIncluded, decision.actualMinor > 0 {
                    let transactionID = UUID()
                    context.insert(SumiTransaction(
                        id: transactionID, kind: draft.isSharedWallet ? .sharedYield : .investmentIncome,
                        occurredAt: decision.occurredAt, amountMinor: decision.actualMinor,
                        currencyCode: draft.currencyCode, ledgerID: draft.ledgerID, accountID: draft.accountID,
                        counterparty: draft.isSharedWallet ? "共同钱包收益" : "预计收益确认",
                        note: draft.isSharedWallet
                            ? "共同账户总余额收益，经用户确认；个人份额未分配，不计个人收入"
                            : (draft.mode == .sevenDayAnnualized ? "七日年化估算，经用户确认" : "收益估算，经用户确认"),
                        sourceFingerprint: "YIELD-CONFIRMED|\(draft.configurationID.uuidString)|\(draft.localDateKey)"
                    ))
                    context.insert(YieldReviewRecord(configurationID: draft.configurationID, accountID: draft.accountID,
                                                     localDateKey: draft.localDateKey, expectedMinor: draft.expectedMinor,
                                                     confirmedMinor: decision.actualMinor, status: "confirmed", transactionID: transactionID))
                } else {
                    context.insert(YieldReviewRecord(configurationID: draft.configurationID, accountID: draft.accountID,
                                                     localDateKey: draft.localDateKey, expectedMinor: draft.expectedMinor,
                                                     confirmedMinor: nil, status: "skipped", transactionID: nil))
                }
            }
            try context.save()
        } catch { context.rollback(); throw error }
    }

    /// Only the transactions that touch this account, oldest first.
    private static func loadEntries(accountID: UUID, context: ModelContext) throws -> [Entry] {
        let optionalAccountID: UUID? = accountID
        let descriptor = FetchDescriptor<SumiTransaction>(
            predicate: #Predicate { $0.accountID == accountID || $0.destinationAccountID == optionalAccountID },
            sortBy: [SortDescriptor(\.occurredAt)]
        )
        return try context.fetch(descriptor).map { transaction in
            let kind = transaction.kind
            return Entry(id: transaction.id, occurredAt: transaction.occurredAt,
                         effectMinor: transaction.balanceEffectMinor(for: accountID),
                         amountMinor: transaction.amountMinor,
                         isYield: transaction.accountID == accountID && (kind == .investmentIncome || kind == .sharedYield),
                         sourceFingerprint: transaction.sourceFingerprint)
        }
    }

    private static func dailyYieldMinor(balanceMinor: Int64, input: Decimal, mode: YieldRateMode, dayCount: Int) -> Int64 {
        guard balanceMinor > 0 else { return 0 }
        var value: Decimal
        switch mode {
        case .fixedAnnualRate, .sevenDayAnnualized:
            value = Decimal(balanceMinor) * input / 100 / Decimal(dayCount)
        case .perTenThousandYield:
            value = Decimal(balanceMinor) * input / 10_000
        }
        var rounded = Decimal(); NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    private static func localDateKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func promptDateForDay(_ day: Date, configuration: YieldConfiguration, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: configuration.promptHour, minute: configuration.promptMinute, second: 0, of: day) ?? day
    }
}

struct YieldDecision: Identifiable {
    let draft: YieldConfirmationDraft
    var actualMinor: Int64
    var isIncluded: Bool
    let occurredAt: Date
    var id: String { draft.id }
}

struct YieldConfirmationView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var decisions: [YieldDecision]
    @State private var errorMessage: String?
    let onSaved: () -> Void

    init(drafts: [YieldConfirmationDraft], onSaved: @escaping () -> Void) {
        _decisions = State(initialValue: drafts.map { .init(draft: $0, actualMinor: $0.actualCandidateMinor ?? $0.expectedMinor, isIncluded: true, occurredAt: $0.accrualDate) })
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("确认前仅为预计值，不影响真实余额。可修改金额或取消单项；七日年化始终标记为估算。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach($decisions) { $decision in
                    Section("\(decision.draft.localDateKey) · \(decision.draft.accountName)") {
                        Toggle("计入", isOn: $decision.isIncluded)
                        LabeledContent("计算余额", value: money(decision.draft.basisMinor, decision.draft.currencyCode))
                        LabeledContent("规则", value: "\(decision.draft.mode.title) · \(decision.draft.rateText)%")
                        HStack {
                            Text("确认收益")
                            Spacer()
                            TextField("0.00", value: Binding(
                                get: { Decimal(decision.actualMinor) / 100 },
                                set: { decision.actualMinor = NSDecimalNumber(decimal: $0 * 100).int64Value }
                            ), format: .number.precision(.fractionLength(2)))
                            .sumiDecimalKeyboard().multilineTextAlignment(.trailing)
                        }
                        if decision.draft.hasSameDayActualCandidate {
                            Label(decision.draft.actualCandidateTransactionID == nil
                                  ? "当天有多笔实际收益候选，请人工核对；不会自动合并。"
                                  : "当天已有一笔实际收益；金额保持一致时只建立核实关联，不重复入账。",
                                  systemImage: "link.circle.fill")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if decision.draft.isSharedWallet {
                            Label("共同账户收益：增加钱包总余额，不计个人收入，个人份额保持未分配。", systemImage: "person.2.fill")
                                .font(.caption).foregroundStyle(.purple)
                        }
                    }
                }
            }
            .navigationTitle("确认每日收益")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("稍后") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("统一记账") { save() } }
            }
            .alert("无法保存", isPresented: .constant(errorMessage != nil)) { Button("好") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
        }
    }

    private func save() {
        do { try YieldConfirmationEngine.confirm(decisions, context: context); onSaved(); dismiss() }
        catch { errorMessage = error.localizedDescription }
    }
    private func money(_ minor: Int64, _ currency: String) -> String { (Decimal(minor) / 100).formatted(.currency(code: currency)) }
}

struct YieldSettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.name) private var accounts: [Account]
    @Query(sort: \Ledger.name) private var ledgers: [Ledger]
    @Query private var configurations: [YieldConfiguration]
    @State private var showsEditor = false
    @State private var editingConfiguration: YieldConfiguration?
    @State private var deletingConfiguration: YieldConfiguration?

    var body: some View {
        List {
            Section {
                Text("默认关闭。只在配置后于前台打开时计算并请求确认；iOS 不保证固定时刻执行后台任务。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("收益账户") {
                ForEach(configurations) { configuration in
                    let account = accounts.first { $0.id == configuration.accountID }
                    HStack {
                        VStack(alignment: .leading) {
                            Text(account?.name ?? "账户已移除")
                            Text("\(configuration.rateMode.title) · \(configuration.annualRatePercentText)%")
                                .font(.caption).foregroundStyle(.secondary)
                            if let validUntil = configuration.validUntil {
                                Text("历史版本 · 截止 \(validUntil.formatted(date: .numeric, time: .omitted))")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { configuration.isEnabled }, set: { enabled in
                            if enabled {
                                editingConfiguration = configuration; showsEditor = true
                            } else {
                                configuration.isEnabled = false
                                configuration.validUntil = Calendar.current.startOfDay(for: .now)
                                configuration.updatedAt = .now
                                try? context.save()
                            }
                        }))
                            .labelsHidden()
                            .disabled(configuration.validUntil != nil)
                        Menu {
                            Button("编辑新版本") { editingConfiguration = configuration; showsEditor = true }
                            Button("删除规则", role: .destructive) { deletingConfiguration = configuration }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
                Button("添加收益规则") { showsEditor = true }
            }
        }
        .navigationTitle("每日收益确认")
        .sheet(isPresented: $showsEditor, onDismiss: { editingConfiguration = nil }) {
            YieldConfigurationEditor(accounts: accounts, ledgers: ledgers, configuration: editingConfiguration)
        }
        .confirmationDialog("删除这条收益规则？", isPresented: Binding(get: { deletingConfiguration != nil }, set: { if !$0 { deletingConfiguration = nil } }), titleVisibility: .visible) {
            Button("删除并保留历史", role: .destructive) {
                guard let configuration = deletingConfiguration else { return }
                configuration.isEnabled = false
                configuration.validUntil = Calendar.current.startOfDay(for: .now)
                configuration.updatedAt = .now
                try? context.save(); deletingConfiguration = nil
            }
        } message: { Text("已确认的收益与审核记录不会删除；规则只停止产生新的待确认日期。") }
    }
}

private struct YieldConfigurationEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let accounts: [Account]
    let ledgers: [Ledger]
    let configuration: YieldConfiguration?
    @State private var accountID: UUID?
    @State private var ledgerID: UUID?
    @State private var mode: YieldRateMode
    @State private var rateText: String
    @State private var effectiveDate: Date
    @State private var promptTime: Date
    @State private var dayCount: Int
    @State private var productName: String
    @State private var productCode: String
    @State private var shareClass: String

    init(accounts: [Account], ledgers: [Ledger], configuration: YieldConfiguration? = nil) {
        self.accounts = accounts; self.ledgers = ledgers; self.configuration = configuration
        _accountID = State(initialValue: configuration?.accountID)
        _ledgerID = State(initialValue: configuration?.ledgerID)
        _mode = State(initialValue: configuration?.rateMode ?? .fixedAnnualRate)
        _rateText = State(initialValue: configuration?.annualRatePercentText ?? "")
        _effectiveDate = State(initialValue: configuration == nil ? .now : Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
        _promptTime = State(initialValue: Calendar.current.date(bySettingHour: configuration?.promptHour ?? 20, minute: configuration?.promptMinute ?? 0, second: 0, of: .now) ?? .now)
        _dayCount = State(initialValue: configuration?.dayCount ?? 365)
        _productName = State(initialValue: configuration?.productName ?? "")
        _productCode = State(initialValue: configuration?.productCode ?? "")
        _shareClass = State(initialValue: configuration?.shareClass ?? "")
    }

    private var eligibleAccounts: [Account] {
        accounts.filter { !$0.isArchived && $0.kind != .credit }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("账户", selection: $accountID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(eligibleAccounts) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("账本", selection: $ledgerID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(ledgers.filter { !$0.isArchived }) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("利率类型", selection: $mode) { ForEach(YieldRateMode.allCases) { Text($0.title).tag($0) } }
                TextField(mode == .perTenThousandYield ? "每万份当日收益" : "年化利率 %", text: $rateText).sumiDecimalKeyboard()
                if mode != .perTenThousandYield {
                    Picker("年计息天数", selection: $dayCount) { Text("365").tag(365); Text("360").tag(360) }
                }
                Section("产品资料（可选）") {
                    TextField("基金或产品名称", text: $productName)
                    TextField("基金代码", text: $productCode)
                    TextField("份额类别", text: $shareClass)
                }
                DatePicker("生效日", selection: $effectiveDate, displayedComponents: .date)
                DatePicker("每日提示时间", selection: $promptTime, displayedComponents: .hourAndMinute)
                Text(mode == .fixedAnnualRate
                     ? "平台起息、余额门槛或舍入规则未知时，结果仅按所填固定年率估算。"
                     : "该指标会随产品和日期变化，仅用于估算；确认时请按实际收益修改。缺失数据不会按 0 处理。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle(configuration == nil ? "收益规则" : "编辑为新版本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!canSave) }
            }
        }
    }

    private var canSave: Bool { accountID != nil && ledgerID != nil && Decimal(string: rateText) != nil }
    private func save() {
        guard let accountID, let ledgerID else { return }
        let components = Calendar.current.dateComponents([.hour, .minute], from: promptTime)
        if let configuration {
            configuration.isEnabled = false
            configuration.validUntil = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: effectiveDate))
            configuration.updatedAt = .now
        }
        context.insert(YieldConfiguration(accountID: accountID, ledgerID: ledgerID, rateMode: mode,
                                          annualRatePercentText: rateText, effectiveDate: effectiveDate,
                                          timeZoneIdentifier: TimeZone.current.identifier,
                                          promptHour: components.hour ?? 20, promptMinute: components.minute ?? 0,
                                          dayCount: dayCount, productName: productName.trimmingCharacters(in: .whitespacesAndNewlines),
                                          productCode: productCode.trimmingCharacters(in: .whitespacesAndNewlines),
                                          shareClass: shareClass.trimmingCharacters(in: .whitespacesAndNewlines),
                                          supersedesConfigurationID: configuration?.id))
        try? context.save(); dismiss()
    }
}

private extension View {
    @ViewBuilder func sumiDecimalKeyboard() -> some View {
        #if os(iOS)
        self.keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
