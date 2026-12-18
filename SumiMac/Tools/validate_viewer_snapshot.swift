import Foundation
import SumiMacCore

guard CommandLine.arguments.count == 2 else {
    fatalError("usage: validate_viewer_snapshot PATH")
}

let snapshot = try SumiBackupReader.loadReadOnly(from: URL(filePath: CommandLine.arguments[1]))
let dates = snapshot.transactions.map(\.occurredAt)
let byKind = Dictionary(grouping: snapshot.transactions, by: { $0.kind.rawValue })
    .mapValues(\.count)
let grouped = Dictionary(grouping: snapshot.transactions, by: { "\($0.currencyCode)|\($0.kind.rawValue)" })
let currencyKind = grouped.mapValues { rows in
    ["count": Int64(rows.count), "amountMinor": rows.reduce(Int64(0)) { $0 + $1.amountMinor }]
}
let output: [String: Any] = [
    "label": snapshot.label,
    "transactionCount": snapshot.transactions.count,
    "minimumOccurredAt": dates.min()?.timeIntervalSince1970 as Any,
    "maximumOccurredAt": dates.max()?.timeIntervalSince1970 as Any,
    "byKind": byKind,
    "byCurrencyAndKind": currencyKind,
]
let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))
