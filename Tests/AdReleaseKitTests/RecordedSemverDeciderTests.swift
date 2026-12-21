import AdReleaseKit
import Foundation
import Testing

private func input(_ id: PackageID, breaking: Bool) -> SemverDecisionInput {
    SemverDecisionInput(
        package: id, baselineTag: "1.0.0", sourceDiff: "", diffWasTruncated: false,
        apiBreakage: APIBreakageReport(
            hasBreakingChanges: breaking, breakages: breaking ? ["removed foo()"] : [],
            baselineTag: "1.0.0", wasInconclusive: false))
}

private func decision(_ level: SemverLevel) -> SemverDecision {
    // Deliberately decouples the stored floor from the live input's floor, so `refusesBelowFloor`
    // tests the LIVE re-derivation rather than the stored value. Do not "simplify" the two apart.
    SemverDecision(
        level: level, changelog: "c", rationale: "r",
        deterministicFloor: level == .major ? .major : .patch, modelProposedLevel: level)
}

private let minorDecisionJSON =
    #"{"level":"minor","changelog":"c","rationale":"r","deterministicFloor":"patch","modelProposedLevel":"minor"}"#

@Suite("Recorded semver decider")
struct RecordedSemverDeciderTests {
    @Test("Returns the recorded decision for a seed")
    func returnsRecorded() throws {
        var decisions = SemverDecisions()
        decisions.record("text-kit", decision(.minor))
        let result = try RecordedSemverDecider(decisions).decide(input("text-kit", breaking: false))
        #expect(result.level == .minor)
    }

    @Test("Throws when no decision was recorded for the seed")
    func throwsWhenMissing() {
        #expect(throws: AdReleaseError.self) {
            try RecordedSemverDecider(SemverDecisions()).decide(input("text-kit", breaking: false))
        }
    }

    @Test("Refuses a recorded level below the current digester floor (a break landed after recording)")
    func refusesBelowFloor() {
        var decisions = SemverDecisions()
        decisions.record("text-kit", decision(.minor))  // recorded as minor…
        // …but the live input now reports a breaking change → floor is major. The stale minor is refused.
        #expect(throws: AdReleaseError.self) {
            try RecordedSemverDecider(decisions).decide(input("text-kit", breaking: true))
        }
    }

    @Test("A decisions set round-trips through Codable as a package-keyed object")
    func codableRoundTrip() throws {
        var decisions = SemverDecisions()
        decisions.record("text-kit", decision(.major))
        decisions.record("data-kit", decision(.patch))
        let data = try JSONEncoder().encode(decisions)
        let decoded = try JSONDecoder().decode(SemverDecisions.self, from: data)
        #expect(decoded == decisions)
        #expect(decoded.decision(for: "text-kit")?.level == .major)
        // Confirm the JSON is a plain object keyed by package id (not an array-encoded dict).
        let json = String(data: data, encoding: .utf8) ?? ""
        #expect(json.contains("\"text-kit\""))
    }

    @Test("A case-variant key in a hand-edited file still resolves (keys normalise through PackageID)")
    func normalisesDecodedKeys() throws {
        let json = "{\"Text-Kit\": \(minorDecisionJSON)}"
        let decoded = try JSONDecoder().decode(SemverDecisions.self, from: Data(json.utf8))
        #expect(decoded.decision(for: "text-kit")?.level == .minor)
    }

    @Test("A case-collision in a decisions file is refused, not silently merged")
    func refusesCaseCollision() {
        let json = "{\"text-kit\": \(minorDecisionJSON), \"Text-Kit\": \(minorDecisionJSON)}"
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SemverDecisions.self, from: Data(json.utf8))
        }
    }
}
