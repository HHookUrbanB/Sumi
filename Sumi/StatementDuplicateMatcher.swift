import Foundation
import SwiftData

/// What a recorded or previewed transaction does to one account. Two records
/// of the same movement share at least one leg, whichever statement or
/// side of a transfer they come from.
struct StatementLeg: Hashable {
    let accountID: UUID
    let isInflow: Bool
    let amountMinor: Int64
    let currencyCode: String
}

/// A transaction already in the ledger, reduced to what matching needs.
struct StatementLedgerEntry: Equatable {
    /// Nil for transactions entered by hand.
    let fingerprint: String?
    let occurredAt: Date
    let isTransfer: Bool
    let legs: Set<StatementLeg>
    let title: String
    var sourceID: String? { fingerprint?.split(separator: "|").first.map(String.init) }
}

struct StatementDuplicateMatch: Equatable {
    enum Kind: Equatable { case sameTransaction, otherTransferSide }
    let kind: Kind
    let occurredAt: Date
    let sourceID: String?
    let title: String
}

/// Finds rows that probably describe a movement already recorded from another
/// source, or from the other account of a transfer. It only suggests: nothing
/// is changed or removed, and the user decides about every row.
enum StatementDuplicateMatcher {
    static let defaultWindowDays = 2
    static let windowChoices = [0, 1, 2, 3, 5, 7]

    /// Matches by row ID. Each recorded transaction explains at most one
    /// movement (a row, or both sides of a transfer), closest in time first,
    /// so two equal purchases need two records.
    static func matches(for preview: StatementPreview, accountByMethod: [String: UUID],
                        transferRoutes: [String: StatementTransferRoute], entries: [StatementLedgerEntry],
                        windowDays: Int = defaultWindowDays, calendar: Calendar = .current) -> [Int: StatementDuplicateMatch] {
        var rows: [(item: StatementPreviewRow, legs: Set<StatementLeg>, isTransfer: Bool)] = []
        for item in preview.newRows {
            let route = item.transferTypeKey.flatMap { transferRoutes[$0] }
            let legs = legs(of: item, accountByMethod: accountByMethod, route: route)
            if !legs.isEmpty { rows.append((item, legs, route.map { !$0.isIncome } ?? false)) }
        }
        // Already-imported rows of this statement: their records are accounted
        // for, except as the other side of a transfer.
        let knownMethods = Dictionary(preview.duplicateRows.map { ($0.row.fingerprint, $0.methodKey) }) { first, _ in first }
        let entrySources = entries.map(\.sourceID)
        var entriesByLeg: [StatementLeg: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            for leg in entry.legs { entriesByLeg[leg, default: []].append(index) }
        }
        var rowsByLeg: [StatementLeg: [Int]] = [:]
        for (index, row) in rows.enumerated() where row.isTransfer {
            for leg in row.legs { rowsByLeg[leg, default: []].append(index) }
        }

        // Pair the two sides of a transfer inside this statement first, so a
        // recorded transfer explains both of them.
        var sidePairs: [(first: Int, second: Int, distance: TimeInterval)] = []
        for (index, row) in rows.enumerated() where row.isTransfer {
            for other in Set(row.legs.flatMap { rowsByLeg[$0] ?? [] }) where other < index {
                guard rows[other].legs == row.legs, rows[other].item.transferTypeKey != row.item.transferTypeKey,
                      rows[other].item.methodKey != row.item.methodKey,
                      isWithin(windowDays, row.item.row.occurredAt, rows[other].item.row.occurredAt, calendar) else { continue }
                sidePairs.append((other, index, abs(row.item.row.occurredAt.timeIntervalSince(rows[other].item.row.occurredAt))))
            }
        }
        sidePairs.sort { ($0.distance, $0.second, $0.first) < ($1.distance, $1.second, $1.first) }
        /// Rows that describe one movement: a single row or a pair, in statement order.
        var movements: [[Int]] = []
        var pairedRows = Set<Int>()
        for pair in sidePairs where !pairedRows.contains(pair.first) && !pairedRows.contains(pair.second) {
            pairedRows.formUnion([pair.first, pair.second])
            movements.append([pair.first, pair.second])
        }
        movements += rows.indices.filter { !pairedRows.contains($0) }.map { [$0] }

        var candidates: [(movement: Int, entry: Int, distance: TimeInterval)] = []
        for (index, movement) in movements.enumerated() {
            let row = rows[movement[0]]
            for other in Set(row.legs.flatMap { entriesByLeg[$0] ?? [] }) {
                let entry = entries[other]
                // One statement source lists a movement twice only as the two
                // sides of a transfer between its own accounts.
                if entrySources[other] == preview.sourceID {
                    guard row.isTransfer, entry.isTransfer, entry.legs == row.legs else { continue }
                    if let known = entry.fingerprint.flatMap({ knownMethods[$0] }) {
                        // Its own row is here, so it can only explain a lone other side.
                        guard movement.count == 1, known != row.item.methodKey else { continue }
                    }
                }
                let distances = movement.map { rows[$0].item.row.occurredAt }
                    .filter { isWithin(windowDays, $0, entry.occurredAt, calendar) }
                    .map { abs($0.timeIntervalSince(entry.occurredAt)) }
                if let distance = distances.min() { candidates.append((index, other, distance)) }
            }
        }
        candidates.sort { ($0.distance, $0.movement, $0.entry) < ($1.distance, $1.movement, $1.entry) }

        var result: [Int: StatementDuplicateMatch] = [:]
        var usedEntries = Set<Int>(), usedMovements = Set<Int>()
        for candidate in candidates where !usedMovements.contains(candidate.movement) {
            guard usedEntries.insert(candidate.entry).inserted else { continue }
            usedMovements.insert(candidate.movement)
            let entry = entries[candidate.entry]
            for index in movements[candidate.movement] {
                result[rows[index].item.id] = StatementDuplicateMatch(
                    kind: rows[index].isTransfer && entry.isTransfer ? .otherTransferSide : .sameTransaction,
                    occurredAt: entry.occurredAt, sourceID: entry.sourceID, title: entry.title)
            }
        }
        // A pair the ledger does not have yet: its first side is imported.
        for (index, movement) in movements.enumerated() where movement.count == 2 && !usedMovements.contains(index) {
            let first = rows[movement[0]].item.row
            result[rows[movement[1]].item.id] = StatementDuplicateMatch(kind: .otherTransferSide, occurredAt: first.occurredAt,
                                                                       sourceID: preview.sourceID, title: title(of: first))
        }
        return result
    }

    static func legs(of item: StatementPreviewRow, accountByMethod: [String: UUID],
                     route: StatementTransferRoute?) -> Set<StatementLeg> {
        let row = item.row
        func leg(_ account: UUID, _ isInflow: Bool) -> StatementLeg {
            StatementLeg(accountID: account, isInflow: isInflow, amountMinor: row.amountMinor, currencyCode: row.currencyCode)
        }
        if item.transferTypeKey != nil {
            guard let route else { return [] }
            return route.isIncome ? [leg(route.toAccountID, true)] : [leg(route.fromAccountID, false), leg(route.toAccountID, true)]
        }
        guard let kind = item.kind, let account = accountByMethod[item.methodKey] else { return [] }
        return [leg(account, kind != .expense)]
    }

    private static func isWithin(_ days: Int, _ a: Date, _ b: Date, _ calendar: Calendar) -> Bool {
        let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? .max
        return abs(distance) <= days
    }

    private static func title(of row: StatementRow) -> String { row.counterparty.isEmpty ? row.note : row.counterparty }

    /// Reads every ledger: an account can be used by more than one.
    static func entries(in context: ModelContext) throws -> [StatementLedgerEntry] {
        try context.fetch(FetchDescriptor<SumiTransaction>()).compactMap(entry(for:))
    }

    static func entry(for transaction: SumiTransaction) -> StatementLedgerEntry? {
        let t = transaction
        guard t.kind != .openingBalance else { return nil }
        let isOutflow = t.kind == .expense || t.kind == .transfer
        var legs: Set<StatementLeg> = [StatementLeg(accountID: t.accountID, isInflow: !isOutflow,
                                                    amountMinor: t.amountMinor, currencyCode: t.currencyCode)]
        if t.kind == .transfer, let destination = t.destinationAccountID {
            legs.insert(StatementLeg(accountID: destination, isInflow: true, amountMinor: t.destinationAmountMinor ?? t.amountMinor,
                                     currencyCode: t.destinationCurrencyCode ?? t.currencyCode))
        }
        return StatementLedgerEntry(fingerprint: t.sourceFingerprint, occurredAt: t.occurredAt, isTransfer: t.kind == .transfer, legs: legs,
                                    title: t.counterparty.isEmpty ? t.note : t.counterparty)
    }
}
