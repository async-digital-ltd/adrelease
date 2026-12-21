import AdReleaseKit
import Testing

@Suite("Resume ledger")
struct ResumeLedgerTests {
    private func floor(_ string: String) throws -> VersionFloor {
        try #require(VersionFloor(string))
    }

    private let order: [PackageID] = ["telemetry-kit", "network-kit", "account-kit", "profile-kit"]

    @Test("Acceptance: a cascade killed after network-kit resumes at account-kit, never re-tagging done nodes")
    func resumesAfterKill() throws {
        var ledger = ResumeLedger(planDigest: "digest-1", seeds: ["telemetry-kit"])
        // telemetry-kit and network-kit completed before the kill.
        ledger.recordTag("telemetry-kit", version: try floor("1.1.0"))
        ledger.recordPullRequest("telemetry-kit", url: "https://example/pr/1")
        ledger.recordTag("network-kit", version: try floor("1.3.0"))
        ledger.recordPullRequest("network-kit", url: "https://example/pr/2")

        #expect(ledger.pendingNodes(inTopoOrder: order) == ["account-kit", "profile-kit"])
        #expect(ledger.isComplete("telemetry-kit"))
        #expect(ledger.isComplete("network-kit"))
        #expect(!ledger.isComplete("account-kit"))
    }

    @Test("A partially-done node (tagged, no PR) is not complete and resumes at the PR step")
    func partialNodeResumes() throws {
        var ledger = ResumeLedger(planDigest: "d", seeds: ["network-kit"])
        ledger.recordTag("network-kit", version: try floor("1.3.0"))  // tagged, PR not yet opened
        #expect(!ledger.isComplete("network-kit"))
        #expect(ledger.pendingNodes(inTopoOrder: ["network-kit", "account-kit"]) == ["network-kit", "account-kit"])
        #expect(ledger.outcome(for: "network-kit")?.taggedVersion == (try floor("1.3.0")))
        #expect(ledger.outcome(for: "network-kit")?.pullRequestURL == nil)
    }

    @Test("Recording is idempotent — re-recording updates in place, no duplicate outcomes")
    func recordingIdempotent() throws {
        var ledger = ResumeLedger(planDigest: "d", seeds: ["network-kit"])
        ledger.recordTag("network-kit", version: try floor("1.3.0"))
        ledger.recordTag("network-kit", version: try floor("1.3.0"))  // again
        ledger.recordPullRequest("network-kit", url: "u")
        #expect(ledger.outcomes.count == 1)
        #expect(ledger.isComplete("network-kit"))
    }

    @Test("planDigest gates resume against a stale plan")
    func planDigestGuard() {
        let ledger = ResumeLedger(planDigest: "old", seeds: ["x"])
        #expect(ledger.matches(planDigest: "old"))
        #expect(!ledger.matches(planDigest: "new"))
    }

    @Test("A fresh ledger has every node pending, in order")
    func freshLedgerAllPending() {
        let ledger = ResumeLedger(planDigest: "d", seeds: ["telemetry-kit"])
        #expect(ledger.pendingNodes(inTopoOrder: order) == order)
    }

    @Test("reconcile recovers a tag published to origin before a lost ledger write")
    func reconcileRecoversLostWrite() throws {
        var ledger = ResumeLedger(planDigest: "d", seeds: ["telemetry-kit"])
        // network-kit's tag reached origin, but the process died before the ledger recorded it.
        ledger.reconcile(publishedVersions: ["network-kit": try floor("1.3.0")])
        #expect(ledger.outcome(for: "network-kit")?.taggedVersion == (try floor("1.3.0")))
        // Tagged but PR still pending → resumes at the PR step, never re-cutting the tag.
        #expect(!ledger.isComplete("network-kit"))
        #expect(ledger.pendingNodes(inTopoOrder: order).contains("network-kit"))
    }

    @Test("reconcile does not overwrite a node that already recorded its tag")
    func reconcileDoesNotClobber() throws {
        var ledger = ResumeLedger(planDigest: "d", seeds: ["network-kit"])
        ledger.recordTag("network-kit", version: try floor("1.3.0"))
        ledger.reconcile(publishedVersions: ["network-kit": try floor("9.9.9")])
        #expect(ledger.outcome(for: "network-kit")?.taggedVersion == (try floor("1.3.0")))  // unchanged
    }
}
