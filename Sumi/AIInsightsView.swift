import Security
import SwiftData
import SwiftUI

struct AIInsightsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var startDate = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
    @State private var endDate = Date()
    @State private var question = "这段时间我的支出主要花在哪里？"
    @State private var apiKey = ""
    @State private var answer = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @AppStorage("aiInsightsModel") private var model = "gpt-5-mini"

    var body: some View {
        Form {
            Section {
                Label("Beta", systemImage: "testtube.2").foregroundStyle(.orange)
                Text("金额和分类先由本机数据库精确汇总，AI 只负责解释。不会发送逐笔商家、备注或账户余额。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("查询范围") {
                DatePicker("开始", selection: $startDate, displayedComponents: .date)
                DatePicker("结束", selection: $endDate, in: startDate..., displayedComponents: .date)
                TextField("想问什么", text: $question, axis: .vertical).lineLimit(2...5)
            }
            Section("OpenAI 接口") {
                SecureField("API 密钥", text: $apiKey)
                TextField("模型", text: $model)
                Text("API 密钥只保存在本机钥匙串。ChatGPT 订阅与 API 额度相互独立。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button {
                    Task { await analyze() }
                } label: {
                    if isLoading { ProgressView().frame(maxWidth: .infinity) }
                    else { Label("生成分析", systemImage: "sparkles").frame(maxWidth: .infinity) }
                }
                .disabled(apiKey.isEmpty || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
            }
            if !answer.isEmpty {
                Section("分析结果") { Text(answer).textSelection(.enabled) }
            }
        }
        .navigationTitle("AI 账单分析 Beta")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { apiKey = APIKeyStore.load() ?? "" }
        .alert("分析失败", isPresented: .constant(errorMessage != nil)) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "未知错误") }
    }

    @MainActor
    private func makeSummary() throws -> String {
        let expense = TransactionKind.expense.rawValue
        let start = Calendar.current.startOfDay(for: startDate)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: endDate)) ?? endDate
        let descriptor = FetchDescriptor<SumiTransaction>(predicate: #Predicate {
            $0.kindRawValue == expense && $0.occurredAt >= start && $0.occurredAt < end
        })
        let rows = try modelContext.fetch(descriptor)
        let categories = try modelContext.fetch(FetchDescriptor<LedgerCategory>())
        let categoryNames = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let currencies = Dictionary(grouping: rows, by: \.currencyCode)
        var lines = ["统计期间：\(startDate.formatted(date: .numeric, time: .omitted)) 至 \(endDate.formatted(date: .numeric, time: .omitted))"]
        for currency in currencies.keys.sorted() {
            let items = currencies[currency] ?? []
            let total = items.reduce(Int64(0)) { $0 + $1.amountMinor }
            lines.append("\(currency)：\(items.count) 笔，合计 \(Decimal(total) / 100)")
            let grouped = Dictionary(grouping: items) { categoryNames[$0.categoryID ?? UUID()] ?? "未分类" }
            for (name, categoryRows) in grouped.sorted(by: { left, right in
                left.value.reduce(Int64(0)) { $0 + $1.amountMinor } > right.value.reduce(Int64(0)) { $0 + $1.amountMinor }
            }) {
                let amount = categoryRows.reduce(Int64(0)) { $0 + $1.amountMinor }
                lines.append("- \(name)：\(categoryRows.count) 笔，\(Decimal(amount) / 100) \(currency)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func analyze() async {
        isLoading = true
        defer { isLoading = false }
        do {
            APIKeyStore.save(apiKey)
            let summary = try await MainActor.run { try makeSummary() }
            var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let prompt = """
            你是私人记账分析助手。只依据下面的本地精确汇总回答，不要猜测，不要把账户互转当作消费。回答使用简洁中文，金额保留原币种。

            用户问题：\(question)

            本地汇总：
            \(summary)
            """
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "input": prompt, "store": false])
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
                throw AIInsightsError.requestFailed(message?["message"] as? String ?? "API 请求未成功")
            }
            let decoded = try JSONDecoder().decode(OpenAIResponse.self, from: data)
            guard let text = decoded.output.flatMap(\.content).first(where: { $0.type == "output_text" })?.text else {
                throw AIInsightsError.requestFailed("API 没有返回文字结果")
            }
            answer = text
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct OpenAIResponse: Decodable {
    struct Output: Decodable { let content: [Content] }
    struct Content: Decodable { let type: String; let text: String? }
    let output: [Output]
}

private enum AIInsightsError: LocalizedError {
    case requestFailed(String)
    var errorDescription: String? { if case .requestFailed(let message) = self { message } else { nil } }
}

private enum APIKeyStore {
    private static let service = "com.henry.Sumi"
    private static let account = "OpenAIAPIKey"

    static func save(_ value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard let data = value.data(using: .utf8), !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
