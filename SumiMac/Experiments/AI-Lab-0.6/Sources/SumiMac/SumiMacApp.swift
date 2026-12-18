import SwiftUI
import SumiMacCore

@main
struct SumiMacApp: App {
    private let snapshot = FixtureLedger.make()

    var body: some Scene {
        WindowGroup("Sumi Mac") {
            DesktopLedgerView(snapshot: snapshot)
                .frame(minWidth: 1080, minHeight: 680)
        }
        .defaultSize(width: 1380, height: 860)
        .windowResizability(.contentMinSize)
    }
}
