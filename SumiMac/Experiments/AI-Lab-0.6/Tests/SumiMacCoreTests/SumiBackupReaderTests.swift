import CryptoKit
import Foundation
import Testing
@testable import SumiMacCore

@Test func validV7BackupDecodesWithoutMutatingInput() throws {
    let data = validBackupData()
    let before = SHA256.hash(data: data)
    let snapshot = try SumiBackupReader.decode(data, sourceLabel: "anonymous.json")
    #expect(snapshot.transactions.count == 2)
    #expect(snapshot.transactions[0].account == "测试账户")
    #expect(snapshot.transactions[0].category == "餐饮")
    #expect(snapshot.transactions[1].kind == .investmentIncome)
    #expect(before == SHA256.hash(data: data))
}

@Test func transferDestinationSemanticsArePreserved() throws {
    var object = try #require(JSONSerialization.jsonObject(with: validBackupData(transactions: [])) as? [String: Any])
    object["accounts"] = [
        ["id": "00000000-0000-4000-8000-000000000011", "name": "测试账户"],
        ["id": "00000000-0000-4000-8000-000000000012", "name": "目标账户"]
    ]
    var transfer = transactionObject(id: "00000000-0000-4000-8000-000000000099", kind: "transfer", amount: 700, currency: "CNY")
    transfer["destinationAccountID"] = "00000000-0000-4000-8000-000000000012"
    transfer["destinationAmountMinor"] = 100
    transfer["destinationCurrencyCode"] = "USD"
    object["transactions"] = [transfer]
    let snapshot = try SumiBackupReader.decode(try JSONSerialization.data(withJSONObject: object), sourceLabel: "transfer.json")
    #expect(snapshot.transactions[0].accountDisplay == "测试账户 → 目标账户")
    #expect(snapshot.transactions[0].destinationAmountMinor == 100)
    #expect(snapshot.transactions[0].destinationCurrencyCode == "USD")
}

@Test func emptyV7BackupIsValid() throws {
    let data = validBackupData(transactions: [])
    #expect(try SumiBackupReader.decode(data, sourceLabel: "empty.json").transactions.isEmpty)
}

@Test func allCurrentSumiTransactionKindsRemainCompatible() throws {
    let rawKinds = ["expense", "income", "transfer", "refund", "reimbursement",
                    "investmentIncome", "openingBalance", "sharedContribution", "sharedYield"]
    let rows = rawKinds.enumerated().map { index, kind in
        transactionObject(id: String(format: "00000000-0000-4000-8000-%012d", index + 100), kind: kind)
    }
    let snapshot = try SumiBackupReader.decode(validBackupData(transactions: rows), sourceLabel: "all-kinds.json")
    #expect(snapshot.transactions.map(\.kind.rawValue) == rawKinds)
}

@Test func malformedAndUnsupportedBackupsAreRejected() throws {
    #expect(throws: (any Error).self) { try SumiBackupReader.decode(Data("not-json".utf8), sourceLabel: "bad.json") }
    var object = try #require(JSONSerialization.jsonObject(with: validBackupData()) as? [String: Any])
    object["version"] = 8
    let unsupported = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: SumiBackupReaderError.unsupportedVersion(8)) {
        try SumiBackupReader.decode(unsupported, sourceLabel: "future.json")
    }
}

@Test func duplicateAndDanglingRowsAreRejected() throws {
    let transaction = transactionObject(id: "00000000-0000-4000-8000-000000000031")
    let duplicate = validBackupData(transactions: [transaction, transaction])
    #expect(throws: (any Error).self) { try SumiBackupReader.decode(duplicate, sourceLabel: "duplicate.json") }

    var dangling = transaction
    dangling["accountID"] = "00000000-0000-4000-8000-000000009999"
    #expect(throws: (any Error).self) {
        try SumiBackupReader.decode(validBackupData(transactions: [dangling]), sourceLabel: "dangling.json")
    }
}

@Test func readOnlyFileLoadAndRepeatOpenLeaveOriginalUnchanged() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "Sumi-Backup-anonymous.json")
    let data = validBackupData()
    try data.write(to: url, options: .atomic)
    let attributesBefore = try FileManager.default.attributesOfItem(atPath: url.path)
    let first = try SumiBackupReader.loadReadOnly(from: url)
    let second = try SumiBackupReader.loadReadOnly(from: url)
    let attributesAfter = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect(first.transactions == second.transactions)
    #expect(try Data(contentsOf: url) == data)
    #expect(attributesBefore[.size] as? NSNumber == attributesAfter[.size] as? NSNumber)
    #expect(attributesBefore[.modificationDate] as? Date == attributesAfter[.modificationDate] as? Date)
}

private func validBackupData(transactions: [[String: Any]]? = nil) -> Data {
    let rows = transactions ?? [
        transactionObject(id: "00000000-0000-4000-8000-000000000031"),
        transactionObject(id: "00000000-0000-4000-8000-000000000032", kind: "investmentIncome", amount: 250, currency: "USD")
    ]
    let object: [String: Any] = [
        "version": 7, "createdAt": "2026-10-08T05:10:21Z",
        "ledgers": [["id": "00000000-0000-4000-8000-000000000001", "name": "测试账本"]],
        "accounts": [["id": "00000000-0000-4000-8000-000000000011", "name": "测试账户"]],
        "categories": [["id": "00000000-0000-4000-8000-000000000021", "name": "餐饮"]],
        "transactions": rows
    ]
    return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func transactionObject(id: String, kind: String = "expense", amount: Int = 1_250, currency: String = "CNY") -> [String: Any] {
    [
        "id": id, "kind": kind, "occurredAt": "2025-01-02T10:30:00Z", "amountMinor": amount,
        "currencyCode": currency, "ledgerID": "00000000-0000-4000-8000-000000000001",
        "accountID": "00000000-0000-4000-8000-000000000011",
        "categoryID": "00000000-0000-4000-8000-000000000021",
        "counterparty": "匿名商户", "note": "匿名订单"
    ]
}
