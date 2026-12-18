import Foundation
import SwiftData

@Model final class CategoryAssignmentBackup {
    @Attribute(.unique) var transactionID: UUID
    var categoryID: UUID
    var capturedAt: Date
    init(transactionID: UUID, categoryID: UUID, capturedAt: Date = .now) {
        self.transactionID = transactionID
        self.categoryID = categoryID
        self.capturedAt = capturedAt
    }
}

enum CategoryAssignmentReset {
    static let batchName = "All-ledger category assignment reset v1"
    struct Result { let cleared: Int; let backedUp: Int }

    @MainActor
    static func runIfNeeded(into context: ModelContext, failureAfterMutations: Int? = nil) throws -> Result? {
        if try context.fetchCount(FetchDescriptor<ImportBatch>(predicate: #Predicate { $0.sourceName == batchName })) > 0 { return nil }
        let transactions = try context.fetch(FetchDescriptor<SumiTransaction>())
        let categorized = transactions.compactMap { transaction -> (SumiTransaction, UUID)? in
            transaction.categoryID.map { (transaction, $0) }
        }
        guard try context.fetchCount(FetchDescriptor<CategoryAssignmentBackup>()) == 0 else { throw ResetError.backupConflict }
        var mutations = 0
        func changed() throws {
            mutations += 1
            if failureAfterMutations == mutations { throw ResetError.injectedFailure }
        }
        do {
            for (transaction, categoryID) in categorized {
                context.insert(CategoryAssignmentBackup(transactionID: transaction.id, categoryID: categoryID)); try changed()
                transaction.categoryID = nil; try changed()
            }
            context.insert(ImportBatch(sourceName: batchName, totalRows: categorized.count,
                                       acceptedRows: categorized.count, duplicateRows: 0, reviewRows: 0))
            try context.save()
            guard categorized.allSatisfy({ $0.0.categoryID == nil }),
                  try context.fetchCount(FetchDescriptor<CategoryAssignmentBackup>()) == categorized.count else {
                throw ResetError.verificationFailed
            }
            return Result(cleared: categorized.count, backedUp: categorized.count)
        } catch {
            context.rollback()
            throw error
        }
    }

    @MainActor
    static func restore(into context: ModelContext) throws -> Int {
        let backups = try context.fetch(FetchDescriptor<CategoryAssignmentBackup>())
        guard !backups.isEmpty else { return 0 }
        let transactions = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<SumiTransaction>()).map { ($0.id, $0) })
        guard backups.allSatisfy({ transactions[$0.transactionID]?.categoryID == nil }) else { throw ResetError.restoreConflict }
        do {
            for backup in backups { transactions[backup.transactionID]?.categoryID = backup.categoryID }
            try context.save()
            return backups.count
        } catch { context.rollback(); throw error }
    }

    /// Once the user has enabled the reset policy, imported category suggestions
    /// are snapshotted and cleared instead of silently reclassifying transactions.
    @MainActor
    static func clearNewAssignmentsIfPolicyEnabled(into context: ModelContext) throws -> Int {
        guard try context.fetchCount(FetchDescriptor<ImportBatch>(predicate: #Predicate { $0.sourceName == batchName })) == 1 else { return 0 }
        let existing = Set(try context.fetch(FetchDescriptor<CategoryAssignmentBackup>()).map(\.transactionID))
        let categorized = try context.fetch(FetchDescriptor<SumiTransaction>()).filter { $0.categoryID != nil }
        guard !categorized.isEmpty else { return 0 }
        do {
            for transaction in categorized {
                if let categoryID = transaction.categoryID, !existing.contains(transaction.id) {
                    context.insert(CategoryAssignmentBackup(transactionID: transaction.id, categoryID: categoryID))
                }
                transaction.categoryID = nil
            }
            try context.save()
            return categorized.count
        } catch { context.rollback(); throw error }
    }
}

private enum ResetError: LocalizedError {
    case backupConflict, injectedFailure, verificationFailed, restoreConflict
    var errorDescription: String? {
        switch self {
        case .backupConflict: "已有分类快照与本次操作冲突。"
        case .injectedFailure: "Injected category reset failure."
        case .verificationFailed: "分类快照核验失败，已回滚。"
        case .restoreConflict: "部分交易已重新分类，为避免覆盖人工结果，恢复已停止。"
        }
    }
}
