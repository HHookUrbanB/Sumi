import Foundation

/// Review metadata for fabricated cases. It contains no ledger fields.
public struct DemoReviewProgress: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case kept, skipped }
    public let version: Int
    public private(set) var decisions: [String: Decision]

    public init() {
        version = 1
        decisions = [:]
    }

    public func firstPending(in cases: [String]) -> String? {
        cases.first { decisions[$0] == nil }
    }

    public mutating func decide(_ decision: Decision, for id: String, in cases: [String]) throws {
        guard cases.contains(id) else { throw StoreError.unknownCase }
        decisions[id] = decision
    }

    public enum StoreError: Error { case unknownCase, invalidDocument, changedOnDisk }

    public static func load(from url: URL, cases: [String]) throws -> Self {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.version == 1, Set(value.decisions.keys).isSubset(of: Set(cases)) else {
            throw StoreError.invalidDocument
        }
        return value
    }

    public func save(replacing previous: Self, to url: URL, cases: [String]) throws {
        guard Set(decisions.keys).isSubset(of: Set(cases)) else { throw StoreError.invalidDocument }
        guard try Self.load(from: url, cases: cases) == previous else { throw StoreError.changedOnDisk }
        let data = try JSONEncoder().encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
