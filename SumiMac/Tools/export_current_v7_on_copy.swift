import Foundation
import SwiftData

@main @MainActor struct ExportCurrentV7OnCopy {
    static let schema = Schema([
        Ledger.self, Account.self, LedgerCategory.self, SumiTag.self, SumiTransaction.self,
        ImportBatch.self, CryptoAccount.self, CryptoTransaction.self, YieldConfiguration.self,
        YieldReviewRecord.self, CreditPaymentAllocation.self, ImportEvidenceRecord.self,
        CategoryAssignmentBackup.self, CreditStatementConfirmation.self, OctopusCardProfile.self,
        TransactionReviewRecord.self, CategoryAliasRecord.self, CategoryMergeRecord.self,
        CategoryRenameRecord.self, LoanCase.self, LoanPayment.self, RecoveryLink.self,
        CommuteTemplate.self, CommutePosting.self, TransactionComponent.self,
        LinkedCashAdjustment.self, InstallmentPlan.self, InstallmentPlanRevision.self,
    ])

    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            fatalError("usage: export_current_v7_on_copy STORE_COPY OUTPUT_JSON")
        }
        let storeURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
        let configuration = ModelConfiguration("desktop-export-copy", schema: schema, url: storeURL)
        let container = try ModelContainer(for: schema, configurations: configuration)
        let context = container.mainContext
        let transactionCount = try context.fetchCount(FetchDescriptor<SumiTransaction>())
        let document = try SumiBackupService.makeDocument(context: context)
        try document.data.write(to: outputURL, options: .atomic)
        print("PASS exported v7 from disposable copy: \(transactionCount) transactions, \(document.data.count) bytes")
    }
}
