import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

@Suite("Cascade IO")
struct CascadeIOTests {
    @Test("LedgerStore round-trips a ledger to disk (and reports none before first save)")
    func ledgerRoundTrip() throws {
        var ledger = ResumeLedger(planDigest: "digest", seeds: ["telemetry-kit"])
        ledger.recordTag("telemetry-kit", version: try #require(VersionFloor("1.1.0")))
        ledger.recordPullRequest("telemetry-kit", url: "https://example/pr")

        let dir = NSTemporaryDirectory() + "adrelease-ledger-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/ledger.json"
        let store = LedgerStore()

        #expect(try store.load(path: path) == nil)  // nothing persisted yet
        try store.save(ledger, path: path)

        let loaded = try #require(try store.load(path: path))
        #expect(loaded.planDigest == "digest")
        #expect(loaded.isComplete("telemetry-kit"))
        #expect(loaded.outcome(for: "telemetry-kit")?.pullRequestURL == "https://example/pr")
        #expect(loaded.outcome(for: "telemetry-kit")?.taggedVersion == (try #require(VersionFloor("1.1.0"))))
    }

    @Test("The git gateway records pushBranch + tag + pushTag")
    func tagMechanismThroughGateway() throws {
        let gateway = FakeGitGateway()
        let handle = try gateway.provisionCleanWorktree(for: "network-kit", fromRef: "origin/main")
        try gateway.pushBranch("adrelease/network-kit-1.3.0", in: handle)
        try gateway.tag("1.3.0", in: handle)
        try gateway.pushTag("1.3.0", in: handle)
        #expect(gateway.pushedBranches == ["adrelease/network-kit-1.3.0"])
        #expect(gateway.tags == ["1.3.0"])
        #expect(gateway.pushedTags == ["1.3.0"])
    }

    @Test("remoteTagExists reflects tags already published on origin")
    func remoteTagExistsThroughGateway() throws {
        let gateway = FakeGitGateway(existingRemoteTags: ["1.3.0"])
        let handle = try gateway.provisionCleanWorktree(for: "network-kit", fromRef: "origin/main")
        #expect(try gateway.remoteTagExists("1.3.0", in: handle))
        #expect(!(try gateway.remoteTagExists("2.0.0", in: handle)))
    }

    @Test("LedgerStore round-trips a partially-done node (tagged, no PR) — the resume-critical state")
    func partialNodeRoundTrip() throws {
        var ledger = ResumeLedger(planDigest: "d", seeds: ["network-kit"])
        ledger.recordTag("network-kit", version: try #require(VersionFloor("1.3.0")))  // no PR yet

        let dir = NSTemporaryDirectory() + "adrelease-ledger-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/ledger.json"
        let store = LedgerStore()
        try store.save(ledger, path: path)

        let loaded = try #require(try store.load(path: path))
        #expect(loaded.outcome(for: "network-kit")?.taggedVersion == (try #require(VersionFloor("1.3.0"))))
        #expect(loaded.outcome(for: "network-kit")?.pullRequestURL == nil)
        #expect(!loaded.isComplete("network-kit"))
    }
}
