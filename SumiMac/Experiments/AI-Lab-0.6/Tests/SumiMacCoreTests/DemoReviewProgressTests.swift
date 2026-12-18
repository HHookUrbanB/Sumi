import Foundation
import XCTest
import SumiMacCore

final class DemoReviewProgressTests: XCTestCase {
    private let cases = ["book", "flower", "wallet"]
    private func file() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "progress.json")
    }

    func testReadingFreshQueueDoesNotWriteAndReloadResumes() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let initial = try DemoReviewProgress.load(from: url, cases: cases)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        var next = initial
        try next.decide(.kept, for: "book", in: cases)
        try next.decide(.skipped, for: "flower", in: cases)
        try next.save(replacing: initial, to: url, cases: cases)
        let reopened = try DemoReviewProgress.load(from: url, cases: cases)
        XCTAssertEqual(reopened.firstPending(in: cases), "wallet")
        XCTAssertEqual(reopened.decisions, ["book": .kept, "flower": .skipped])
        XCTAssertThrowsError(try next.decide(.kept, for: "real-ledger", in: cases))
    }

    func testStaleViewAndDamagedFileCannotOverwrite() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let initial = DemoReviewProgress()
        var next = initial
        try next.decide(.kept, for: "book", in: cases)
        try next.save(replacing: initial, to: url, cases: cases)
        XCTAssertThrowsError(try initial.save(replacing: initial, to: url, cases: cases))
        XCTAssertEqual(try DemoReviewProgress.load(from: url, cases: cases), next)
        let damaged = Data("not a progress file".utf8)
        try damaged.write(to: url)
        XCTAssertThrowsError(try next.save(replacing: initial, to: url, cases: cases))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }
}
