import AdReleaseKit
import Foundation

/// Persists and loads the `SemverDecisions` a skill records before `execute` — the file form of the
/// model-seam bridge. Loading a missing file yields an empty set (no decisions recorded yet).
public struct SemverDecisionStore {
    public init() {}

    public func load(path: String) throws -> SemverDecisions {
        guard FileManager.default.fileExists(atPath: path) else { return SemverDecisions() }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode(SemverDecisions.self, from: data)
    }

    public func save(_ decisions: SemverDecisions, path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(decisions).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
