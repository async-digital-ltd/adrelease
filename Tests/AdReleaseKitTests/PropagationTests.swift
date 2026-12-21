import AdReleaseKit
import Foundation
import Testing

@Suite("Propagation decision")
struct PropagationDecisionTests {
    private func floor(_ string: String) throws -> VersionFloor {
        try #require(VersionFloor(string))
    }

    private func decision(old: String, released: String) throws -> PropagationDecision {
        PropagationDecision(
            dependency: "telemetry-kit",
            requirement: .range(lower: try floor(old), upper: try floor(old).caretUpperBound),
            oldFloor: try floor(old),
            releasedVersion: try floor(released))
    }

    @Test("A minor bump within the caret needs no manifest edit")
    func minorBumpNoEdit() throws {
        let decision = try decision(old: "1.0.0", released: "1.1.0")
        #expect(decision.bump == .minor)
        #expect(decision.requiresManifestEdit == false)
        #expect(decision.resultingFloor == (try floor("1.0.0")))  // floor unchanged
    }

    @Test("A patch bump needs no manifest edit")
    func patchBumpNoEdit() throws {
        let decision = try decision(old: "1.0.0", released: "1.0.1")
        #expect(decision.bump == .patch)
        #expect(decision.requiresManifestEdit == false)
    }

    @Test("A major bump requires a from: edit to the new floor")
    func majorBumpEdits() throws {
        let decision = try decision(old: "1.3.0", released: "2.0.0")
        #expect(decision.bump == .major)
        #expect(decision.requiresManifestEdit)
        #expect(decision.resultingFloor == (try floor("2.0.0")))
    }

    @Test("A non-caret edge is rejected before propagation")
    func nonCaretRejected() throws {
        let exactDecision = PropagationDecision(
            dependency: "x",
            requirement: .exact(try floor("1.0.0")),
            oldFloor: try floor("1.0.0"),
            releasedVersion: try floor("1.1.0"))
        #expect(throws: AdReleaseError.self) {
            _ = try exactDecision.validated(dependent: "consumer")
        }
    }

    @Test("A caret edge validates")
    func caretValidates() throws {
        let decision = try decision(old: "1.0.0", released: "1.1.0")
        #expect(throws: Never.self) {
            _ = try decision.validated(dependent: "consumer")
        }
    }
}

@Suite("Resolved assertion")
struct ResolvedAssertionTests {
    private func floor(_ string: String) throws -> VersionFloor {
        try #require(VersionFloor(string))
    }

    private func resolved(identity: String, version: String?) throws -> ResolvedManifest {
        let versionField = version.map { "\"\($0)\"" } ?? "null"
        let json = """
            {
              "originHash": "abc123",
              "pins": [
                {
                  "identity": "\(identity)",
                  "kind": "remoteSourceControl",
                  "location": "git@github.com:example-org/\(identity).git",
                  "state": { "revision": "deadbeef", "version": \(versionField) }
                }
              ],
              "version": 3
            }
            """
        return try JSONDecoder().decode(ResolvedManifest.self, from: Data(json.utf8))
    }

    @Test("A caret that resolves to a HIGHER tag than the released floor passes (>= not ==)")
    func resolvesToHigherTag() throws {
        // Released 2.0.0, but the caret pulled the highest tag 2.4.1 — must NOT be a mismatch.
        let resolved = try resolved(identity: "telemetry-kit", version: "2.4.1")
        #expect(throws: Never.self) {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: "telemetry-kit",
                released: try floor("2.0.0"), withinCaretFloor: try floor("2.0.0"))
        }
    }

    @Test("A pin that did not reach the released tag is rejected (update did nothing)")
    func didNotAdvance() throws {
        let resolved = try resolved(identity: "telemetry-kit", version: "1.0.0")
        #expect(throws: AdReleaseError.self) {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: "telemetry-kit",
                released: try floor("1.1.0"), withinCaretFloor: try floor("1.0.0"))
        }
    }

    @Test("A pin outside the caret range is rejected")
    func outOfRange() throws {
        let resolved = try resolved(identity: "telemetry-kit", version: "3.0.0")
        #expect(throws: AdReleaseError.self) {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: "telemetry-kit",
                released: try floor("2.0.0"), withinCaretFloor: try floor("2.0.0"))
        }
    }

    @Test("A branch/revision pin with no version is rejected")
    func notVersioned() throws {
        let resolved = try resolved(identity: "telemetry-kit", version: nil)
        #expect(throws: AdReleaseError.self) {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: "telemetry-kit",
                released: try floor("2.0.0"), withinCaretFloor: try floor("2.0.0"))
        }
    }

    @Test("A missing pin is rejected")
    func missingPin() throws {
        let resolved = try resolved(identity: "something-else", version: "2.0.0")
        #expect(throws: AdReleaseError.self) {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: "telemetry-kit",
                released: try floor("2.0.0"), withinCaretFloor: try floor("2.0.0"))
        }
    }

    @Test("Pin lookup is identity-cased")
    func pinLookup() throws {
        let resolved = try resolved(identity: "telemetry-kit", version: "2.0.0")
        #expect(resolved.pin(for: "telemetry-kit") != nil)
        #expect(resolved.version == 3)
    }
}
