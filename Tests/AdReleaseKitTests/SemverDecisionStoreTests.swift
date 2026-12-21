import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

@Suite("Semver decision store")
struct SemverDecisionStoreTests {
    @Test("Loading a missing file yields an empty set (the first record-decision writes into a new path)")
    func missingFileIsEmpty() throws {
        let path = NSTemporaryDirectory() + "adrelease-absent-\(UUID().uuidString).json"
        #expect(try SemverDecisionStore().load(path: path).isEmpty)
    }

    @Test("Round-trips a recorded decision through disk")
    func roundTripsThroughDisk() throws {
        let path = NSTemporaryDirectory() + "adrelease-decisions-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }

        var decisions = SemverDecisions()
        decisions.record(
            "text-kit",
            SemverDecision(
                level: .minor, changelog: "c", rationale: "r",
                deterministicFloor: .patch, modelProposedLevel: .minor))
        let store = SemverDecisionStore()
        try store.save(decisions, path: path)

        let loaded = try store.load(path: path)
        #expect(loaded.decision(for: "text-kit")?.level == .minor)
    }
}
