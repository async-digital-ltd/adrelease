import AdReleaseKit
import Testing

// Reuses the shared `FakeGitGateway` (GitTestSupport.swift). The remaining seams get purpose-built
// fakes here, file-private to this suite.

private func version(_ string: String) -> VersionFloor { VersionFloor(string)! }

private func seedNode(_ id: PackageID) -> PlanNode {
    PlanNode(
        id: id, classification: .sourceChangedSeed, propagation: .sourceRelease,
        order: 0, upstreamSeeds: [], incomingInternalEdges: [])
}

/// A dependent with one incoming caret edge from `dependency` floored at `oldFloor`.
private func dependentNode(_ id: PackageID, dependsOn dependency: PackageID, floor oldFloor: String) -> PlanNode {
    let lower = version(oldFloor)
    let edge = PlanNode.EdgeSummary(
        dependency: dependency, requirement: .range(lower: lower, upper: lower.caretUpperBound))
    return PlanNode(
        id: id, classification: .dependentOnly, propagation: .caretBump,
        order: 1, upstreamSeeds: [], incomingInternalEdges: [edge])
}

/// Flips the gateway's worktree from clean to dirty, mirroring what real staging writes.
private final class FakeReleaseStaging: ReleaseStaging, @unchecked Sendable {
    private let gateway: FakeGitGateway
    private let dirties: [String]
    init(gateway: FakeGitGateway, dirties: [String] = ["CHANGELOG.md"]) {
        self.gateway = gateway
        self.dirties = dirties
    }
    func stage(
        node: PlanNode, version: VersionFloor, releasedUpstreams: [PackageID: VersionFloor],
        changelogEntries: [String], in worktree: WorktreeHandle
    ) throws {
        gateway.uncommitted = dirties
    }
}

private struct FakeNodeVerifying: NodeVerifying {
    let outcome: NodeVerifyOutcome
    func verify(in worktree: WorktreeHandle) throws -> NodeVerifyOutcome { outcome }
}

private final class FakeNodeRepairing: NodeRepairing, @unchecked Sendable {
    private let result: RepairLoopResult
    private(set) var called = false
    init(_ result: RepairLoopResult) { self.result = result }
    func repair(
        node: PackageID, apiDiff: DependencyAPIDiff, initialFailures: [BuildFailure], in worktree: WorktreeHandle
    ) async -> RepairLoopResult {
        called = true
        return result
    }
}

private final class FakePullRequestOpening: PullRequestOpening, @unchecked Sendable {
    let url: String
    private(set) var openedHead: String?
    private(set) var openedBase: String?
    init(url: String = "https://example/pr/1") { self.url = url }
    func openPullRequest(title: String, body: String, head: String, base: String) throws -> String {
        openedHead = head
        openedBase = base
        return url
    }
}

private func makeSequencer(
    gateway: FakeGitGateway,
    staging: any ReleaseStaging,
    verify: NodeVerifyOutcome = .passed,
    repairing: FakeNodeRepairing = FakeNodeRepairing(.repaired(attemptsUsed: 1)),
    pullRequests: FakePullRequestOpening = FakePullRequestOpening()
) -> NodeReleaseSequencer {
    NodeReleaseSequencer(
        gateway: gateway, staging: staging, verifier: FakeNodeVerifying(outcome: verify),
        repairing: repairing, pullRequests: pullRequests)
}

@Suite("Node release sequencer")
struct NodeReleaseSequencerTests {
    @Test("Happy path: clean verify → commit the worktree diff, tag, push branch, open PR")
    func happyPath() async throws {
        let gateway = FakeGitGateway()
        let prs = FakePullRequestOpening(url: "https://example/pr/text-kit")
        let sut = makeSequencer(
            gateway: gateway, staging: FakeReleaseStaging(gateway: gateway, dirties: ["CHANGELOG.md"]),
            pullRequests: prs)

        let outcome = try await sut.release(node: seedNode("text-kit"), at: version("2.2.0"), releasedUpstreams: [:])

        #expect(outcome == .released(tag: version("2.2.0"), pullRequestURL: "https://example/pr/text-kit"))
        #expect(gateway.commits.map(\.pathspec) == [["CHANGELOG.md"]])  // exactly the worktree diff
        #expect(gateway.tags == ["2.2.0"])
        #expect(gateway.pushedTags == ["2.2.0"])
        #expect(gateway.pushedBranches == ["release/text-kit-2.2.0"])
        #expect(prs.openedHead == "release/text-kit-2.2.0")
        #expect(prs.openedBase == "main")
        #expect(gateway.removed.count == 1)  // worktree torn down
    }

    @Test("Build artefacts (.build/) are excluded from the commit — a package missing its gitignore still releases")
    func excludesBuildArtefactsFromCommit() async throws {
        let gateway = FakeGitGateway()
        // VERIFY leaves an un-gitignored .build/ in the worktree alongside the real release diff.
        let staging = FakeReleaseStaging(
            gateway: gateway, dirties: [".build/.lock", ".build/debug/foo.pcm", "CHANGELOG.md"])
        let sut = makeSequencer(gateway: gateway, staging: staging)

        let outcome = try await sut.release(node: seedNode("text-kit"), at: version("2.2.0"), releasedUpstreams: [:])

        #expect(gateway.commits.map(\.pathspec) == [["CHANGELOG.md"]])  // .build/* dropped
        if case .released = outcome {} else { Issue.record("expected .released") }
    }

    @Test("A non-major VERIFY failure aborts with nodeVerificationFailed and tags nothing")
    func nonMajorVerifyFailureAborts() async throws {
        let gateway = FakeGitGateway()
        let sut = makeSequencer(
            gateway: gateway, staging: FakeReleaseStaging(gateway: gateway),
            verify: .failed(stage: .test, failures: [], log: "a test failed"))

        do {
            _ = try await sut.release(node: seedNode("text-kit"), at: version("2.2.0"), releasedUpstreams: [:])
            Issue.record("expected a throw")
        } catch let error as AdReleaseError {
            guard case .nodeVerificationFailed(_, .test, _) = error else {
                Issue.record("expected .nodeVerificationFailed(.test), got \(error)")
                return
            }
        }
        #expect(gateway.commits.isEmpty)
        #expect(gateway.tags.isEmpty)
        #expect(gateway.removed.count == 1)  // still torn down
    }

    @Test("A dependent whose NON-major (caret) bump fails VERIFY aborts — repair is for majors only")
    func nonMajorDependentDoesNotRepair() async throws {
        let gateway = FakeGitGateway()
        let repairing = FakeNodeRepairing(.repaired(attemptsUsed: 1))  // would 'fix' it if wrongly called
        let node = dependentNode("data-kit", dependsOn: "text-kit", floor: "1.0.0")
        let sut = makeSequencer(
            gateway: gateway, staging: FakeReleaseStaging(gateway: gateway),
            verify: .failed(stage: .build, failures: [], log: "broke"), repairing: repairing)

        // text-kit released at 1.1.0 → a MINOR bump over the 1.0.0 floor (not major) → must NOT repair.
        do {
            _ = try await sut.release(
                node: node, at: version("1.1.0"), releasedUpstreams: ["text-kit": version("1.1.0")])
            Issue.record("expected a throw")
        } catch is AdReleaseError {}
        #expect(!repairing.called)  // the repair seam is reserved for major bumps
        #expect(gateway.tags.isEmpty)
        #expect(gateway.removed.count == 1)
    }

    @Test("A major-bump VERIFY failure routes to repair; on repair it commits + tags")
    func majorVerifyFailureRepairs() async throws {
        let gateway = FakeGitGateway()
        let repairing = FakeNodeRepairing(.repaired(attemptsUsed: 2))
        let node = dependentNode("data-kit", dependsOn: "text-kit", floor: "1.0.0")
        let staging = FakeReleaseStaging(
            gateway: gateway, dirties: ["Package.swift", "Package.resolved", "CHANGELOG.md"])
        let failure = NodeVerifyOutcome.failed(
            stage: .build, failures: [BuildFailure(file: "A.swift", line: 1, message: "x")], log: "boom")
        let sut = makeSequencer(gateway: gateway, staging: staging, verify: failure, repairing: repairing)

        // text-kit released at 2.0.0 → a major bump over the 1.0.0 floor → repair path.
        let outcome = try await sut.release(
            node: node, at: version("2.0.0"), releasedUpstreams: ["text-kit": version("2.0.0")])

        #expect(repairing.called)
        #expect(outcome == .released(tag: version("2.0.0"), pullRequestURL: "https://example/pr/1"))
        #expect(gateway.tags == ["2.0.0"])
    }

    @Test("A major-bump VERIFY failure that repair halts on tags nothing and returns the halt")
    func majorVerifyFailureHalts() async throws {
        let gateway = FakeGitGateway()
        let halt = RepairHaltReport(
            node: "data-kit", dependency: "text-kit", fromVersion: version("1.0.0"), toVersion: version("2.0.0"),
            reason: .conceded, attemptsUsed: 1, finalFailures: [], lastRationale: "unfixable", abandonedDownstream: [])
        let node = dependentNode("data-kit", dependsOn: "text-kit", floor: "1.0.0")
        let sut = makeSequencer(
            gateway: gateway,
            staging: FakeReleaseStaging(gateway: gateway, dirties: ["Package.swift", "CHANGELOG.md"]),
            verify: .failed(stage: .build, failures: [], log: "boom"),
            repairing: FakeNodeRepairing(.halted(halt)))

        let outcome = try await sut.release(
            node: node, at: version("2.0.0"), releasedUpstreams: ["text-kit": version("2.0.0")])

        #expect(outcome == .halted(halt))
        #expect(gateway.commits.isEmpty)
        #expect(gateway.tags.isEmpty)
        #expect(gateway.removed.count == 1)
    }

    @Test("Tag idempotency: a tag already on origin is not re-cut, but the node still PRs (resume)")
    func tagIdempotency() async throws {
        let gateway = FakeGitGateway(existingRemoteTags: ["2.2.0"])
        let sut = makeSequencer(gateway: gateway, staging: FakeReleaseStaging(gateway: gateway))

        let outcome = try await sut.release(node: seedNode("text-kit"), at: version("2.2.0"), releasedUpstreams: [:])

        #expect(gateway.tags.isEmpty)  // not re-cut
        #expect(gateway.pushedTags.isEmpty)
        #expect(gateway.pushedBranches == ["release/text-kit-2.2.0"])  // still advances to PR
        if case .released = outcome {} else { Issue.record("expected .released") }
    }

    @Test("A release that changes nothing aborts rather than tagging an unchanged tree")
    func noChangesAborts() async throws {
        let gateway = FakeGitGateway()
        let sut = makeSequencer(gateway: gateway, staging: FakeReleaseStaging(gateway: gateway, dirties: []))

        do {
            _ = try await sut.release(node: seedNode("text-kit"), at: version("2.2.0"), releasedUpstreams: [:])
            Issue.record("expected a throw")
        } catch let error as AdReleaseError {
            guard case .nodeProducedNoChanges = error else {
                Issue.record("expected .nodeProducedNoChanges, got \(error)")
                return
            }
        }
        #expect(gateway.commits.isEmpty)
        #expect(gateway.tags.isEmpty)
        #expect(gateway.removed.count == 1)
    }
}
