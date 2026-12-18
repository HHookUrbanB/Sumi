import SwiftUI
import SumiMacCore

struct DemoReviewQueue: View {
    let snapshot: DesktopLedgerSnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var progress = DemoReviewProgress()
    @State private var ready = false
    @State private var failed = false
    private let url = URL.applicationSupportDirectory
        .appending(path: "SumiMacAILab06", directoryHint: .isDirectory)
        .appending(path: "synthetic-review-progress.json")

    private var keys: [String] { FixtureLedger.reviewCases.map(\.key) }
    private var pending: DesktopTransaction? {
        guard let key = progress.firstPending(in: keys),
              let target = FixtureLedger.reviewCases.first(where: { $0.key == key }) else { return nil }
        return snapshot.transactions.first { $0.id == target.rowID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("演示核账队列").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("只记核对进度，不改流水、不保存分类建议。").foregroundStyle(.secondary)
            if failed {
                Label("无法读取或保存进度。原文件未覆盖。", systemImage: "exclamationmark.triangle")
                Button("重新读取") { reload() }
            } else if ready {
                let kept = progress.decisions.values.filter { $0 == .kept }.count
                let skipped = progress.decisions.values.filter { $0 == .skipped }.count
                Text("已核对 \(kept + skipped) / \(keys.count) · 保留 \(kept) · 跳过 \(skipped)")
                    .monospacedDigit().foregroundStyle(.secondary)
                if let row = pending {
                    detail(row)
                } else if progress.firstPending(in: keys) == nil {
                    Label("这批已核对完", systemImage: "checkmark.circle").font(.headline)
                } else {
                    Label("未找到对应的演示案例，未更改进度。", systemImage: "exclamationmark.triangle")
                }
            } else {
                ProgressView("读取核对进度")
            }
        }
        .padding(24)
        .frame(width: 520, alignment: .leading)
        .onAppear(perform: reload)
    }

    private func detail(_ row: DesktopTransaction) -> some View {
        let advice = ReconciliationAdvice.evaluate(row, hint: .unknown, in: snapshot.transactions)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("流水", value: row.counterparty)
                LabeledContent("金额", value: money(row))
                LabeledContent("原分类", value: row.kind.title)
                LabeledContent("备注", value: row.note)
                if let kind = advice.proposedKind {
                    LabeledContent("待核对建议", value: kind.title)
                }
                Text(advice.reason).foregroundStyle(.secondary)
                if let evidence = advice.evidence, !evidence.candidates.isEmpty || !evidence.competingRefunds.isEmpty {
                    Text("关联线索").font(.caption.bold())
                    ForEach(evidence.candidates) { candidate in
                        Text("\(candidate.counterparty) · \(money(candidate)) · \(candidate.note)").font(.caption)
                    }
                    ForEach(evidence.competingRefunds) { candidate in
                        Text("可能重复 · \(candidate.counterparty) · \(money(candidate)) · \(candidate.note)").font(.caption)
                    }
                }
                HStack {
                    Button("保留原分类") { decide(.kept) }
                    Button("跳过，不作判断") { decide(.skipped) }
                }.buttonStyle(.bordered)
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func money(_ row: DesktopTransaction) -> String {
        let amount = Decimal(row.amountMinor) / 100
        return amount.formatted(.currency(code: row.currencyCode))
    }

    private func reload() {
        do {
            progress = try DemoReviewProgress.load(from: url, cases: keys)
            failed = false
            ready = true
        } catch { failed = true }
    }

    private func decide(_ decision: DemoReviewProgress.Decision) {
        guard ready, !failed, pending != nil, let key = progress.firstPending(in: keys) else { return }
        do {
            var next = progress
            try next.decide(decision, for: key, in: keys)
            try next.save(replacing: progress, to: url, cases: keys)
            progress = next
        } catch { failed = true }
    }
}
