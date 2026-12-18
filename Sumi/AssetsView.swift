import SwiftData
import SwiftUI

struct AssetsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.sortOrder) private var accounts: [Account]
    @State private var balances: [UUID: Int64] = [:]
    @State private var concealsAmounts = false
    @State private var showsTransfer = false
    /// Empty set means every institution section stays expanded (unlike the home tab, which starts collapsed).
    @State private var collapsedInstitutions: Set<String> = []

    private var visible: [Account] {
        accounts.filter { !$0.isArchived && !$0.isHiddenFromOverview }
    }
    private var currencies: [String] { Set(visible.filter(\.includeInAssets).map(\.currencyCode)).sorted() }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("每种币种独立汇总；没有可靠汇率时不折算成人民币，也不显示虚假的跨币种净资产。", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(currencies, id: \.self) { currency in
                    Section(currency) {
                        LabeledContent("资产", value: amount(assetTotal(currency), currency))
                        LabeledContent("负债", value: amount(liabilityTotal(currency), currency))
                        LabeledContent("原币净额", value: amount(assetTotal(currency) - liabilityTotal(currency), currency))
                    }
                }
                ForEach(AccountDisplayGroup.allCases) { group in
                    let rows = visible.filter { group.matches($0) }
                    if !rows.isEmpty {
                        Section(group.title) {
                            ForEach(AccountInstitutionGroup.bankGroups(for: rows, type: group)) { institution in
                                DisclosureGroup(isExpanded: institutionExpansionBinding(institution.id)) {
                                    ForEach(institution.accounts) { account in
                                        accountRow(account)
                                    }
                                } label: {
                                    Label("\(institution.title) · \(institution.accounts.count)", systemImage: institution.icon)
                                }
                            }
                            ForEach(AccountInstitutionGroup.directAccounts(for: rows, type: group)) { account in
                                accountRow(account)
                            }
                        }
                    }
                }
            }
            .navigationTitle("资产")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { concealsAmounts.toggle() } label: {
                        Image(systemName: concealsAmounts ? "eye.slash" : "eye")
                    }.accessibilityLabel(concealsAmounts ? "显示金额" : "隐藏金额")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { showsTransfer = true } label: {
                        Label("账户间转账", systemImage: "arrow.left.arrow.right")
                    }
                    .buttonStyle(.bordered)
                    .tint(.indigo)
                    .accessibilityHint("在两个资产账户之间记录转账")
                }
            }
            .task { load() }
            .sheet(isPresented: $showsTransfer) { TransactionEditorView(defaultKind: .transfer) }
        }
    }

    private func institutionExpansionBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedInstitutions.contains(id) },
            set: { expanded in
                if expanded { collapsedInstitutions.remove(id) }
                else { collapsedInstitutions.insert(id) }
            }
        )
    }

    @ViewBuilder
    private func accountRow(_ account: Account) -> some View {
        NavigationLink {
            if account.kind == .credit {
                CreditBillingView(account: account, balanceMinor: balances[account.id, default: 0])
            } else {
                AccountTransactionsView(account: account, balanceMinor: balances[account.id, default: 0])
            }
        } label: {
            HStack {
                AccountBrandBadge(account: account)
                VStack(alignment: .leading) {
                    Text(AccountPresentation.displayName(for: account))
                    if !account.includeInAssets { Text("不计入汇总").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(amount(displayedBalance(account), account.currencyCode)).monospacedDigit()
            }
        }
    }

    private func assetTotal(_ currency: String) -> Int64 {
        visible.filter { $0.includeInAssets && $0.currencyCode == currency && $0.kind != .credit }
            .reduce(0) { $0 + max(0, balances[$1.id, default: 0]) }
    }
    private func liabilityTotal(_ currency: String) -> Int64 {
        visible.filter { $0.includeInAssets && $0.currencyCode == currency && $0.kind == .credit }
            .reduce(0) { $0 + VerifiedCreditAccountTerms.displayedMinor(for: balances[$1.id, default: 0], account: $1) }
    }
    private func displayedBalance(_ account: Account) -> Int64 {
        account.kind == .credit ? VerifiedCreditAccountTerms.displayedMinor(for: balances[account.id, default: 0], account: account) : balances[account.id, default: 0]
    }
    private func amount(_ minor: Int64, _ currency: String) -> String {
        concealsAmounts ? "••••" : (Decimal(minor) / 100).formatted(.currency(code: currency))
    }
    private func load() {
        var next: [UUID: Int64] = [:]
        for account in accounts {
            let id = account.id
            let descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate { $0.accountID == id || $0.destinationAccountID == id })
            let rows = (try? context.fetch(descriptor)) ?? []
            next[id] = VerifiedBalanceAnchors.snapshot(for: account, transactions: rows).currentMinor
        }
        balances = next
    }
}
