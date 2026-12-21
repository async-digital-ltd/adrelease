import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

private struct FixedCascadeVersion: VersionPlanner {
    let version: VersionFloor

    func version(for node: PlanNode, releasedUpstreams: [PackageID: VersionFloor]) async throws
        -> VersionFloor
    {
        version
    }
}

private struct InterruptedCascade: Error {}

private actor RecordingCascadeReleaser: NodeReleaser {
    enum Failure: Sendable { case none, throwing, halted }
    private let failure: Failure
    private(set) var calls: [PackageID] = []

    init(failure: Failure = .none) { self.failure = failure }

    func release(
        node: PlanNode,
        at version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> NodeReleaseOutcome {
        calls.append(node.id)
        if node.id == "data-kit" {
            switch failure {
            case .none: break
            case .throwing: throw InterruptedCascade()
            case .halted:
                return .halted(
                    RepairHaltReport(
                        node: node.id, dependency: "text-kit",
                        fromVersion: VersionFloor(major: 1, minor: 0, patch: 0), toVersion: version,
                        reason: .conceded, attemptsUsed: 1, finalFailures: [],
                        lastRationale: "halted fixture",
                        abandonedDownstream: []))
            }
        }
        return .released(tag: version, pullRequestURL: "https://example/pr/\(node.id)/\(version)")
    }
}

private struct CascadeLedgerFixture {
    let directory = NSTemporaryDirectory() + "adrelease-runner-" + UUID().uuidString
    var path: String { directory + "/ledger.json" }
    let provider = VerifiedGraphFixture.inMemoryProvider()

    init() throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    func tearDown() { try? FileManager.default.removeItem(atPath: directory) }

    func plan(seeds: [PackageID] = ["text-kit"]) throws -> ReleasePlan {
        try Planner.plan(seeds: seeds, using: provider)
    }

    func runner(version: VersionFloor, releaser: RecordingCascadeReleaser) -> CascadeRunner {
        CascadeRunner(
            executor: CascadeExecutor(
                versionPlanner: FixedCascadeVersion(version: version), releaser: releaser))
    }

    func completedLedger(for plan: ReleasePlan) -> ResumeLedger {
        let version = VersionFloor(major: 2, minor: 1, patch: 1)
        var ledger = ResumeLedger(planDigest: plan.generatedFromManifestDigest, seeds: plan.seeds)
        for id in plan.affectedIDs {
            ledger.recordPlannedVersion(id, version: version)
            ledger.recordTag(id, version: version)
            ledger.recordPullRequest(id, url: "https://example/pr/\(id)")
        }
        return ledger
    }
}

@Suite("Durable cascade lifecycle")
struct CascadeRunnerTests {
    @Test("Repeat releases over an unchanged graph retire the ledger and decide fresh versions")
    func repeatRelease() async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let plan = try fixture.plan()
        let releaser = RecordingCascadeReleaser()

        for patch in [1, 2] {
            let version = VersionFloor(major: 2, minor: 1, patch: patch)
            let report = try await fixture.runner(version: version, releaser: releaser).execute(
                plan: plan, ledgerPath: fixture.path, using: fixture.provider)
            #expect(report.didComplete)
            #expect(report.released.map(\.id) == ["text-kit", "data-kit"])
            #expect(report.released.allSatisfy { $0.version == version })
            #expect(try LedgerStore().load(path: fixture.path) == nil)
        }
        #expect(await releaser.calls == ["text-kit", "data-kit", "text-kit", "data-kit"])
    }

    @Test(
        "A legacy completed ledger or kill before cleanup starts fresh, even with changed seeds",
        arguments: [
            ("text-kit", "text-kit"), ("text-kit", "data-kit"),
            ("text-kit", "fonts-kit"), ("data-kit", "text-kit"),
        ])
    func completedLedgerStartsFresh(originalSeed: String, requestedSeed: String) async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let originalPlan = try fixture.plan(seeds: [PackageID(originalSeed)])
        let plan = try fixture.plan(seeds: [PackageID(requestedSeed)])
        #expect(originalPlan.generatedFromManifestDigest == plan.generatedFromManifestDigest)
        try LedgerStore().save(fixture.completedLedger(for: originalPlan), path: fixture.path)
        let releaser = RecordingCascadeReleaser()
        let version = VersionFloor(major: 2, minor: 1, patch: 2)

        let report = try await fixture.runner(version: version, releaser: releaser).execute(
            plan: plan, ledgerPath: fixture.path, using: fixture.provider)

        #expect(report.didComplete)
        #expect(report.released.map(\.id) == plan.affectedIDs)
        #expect(report.released.allSatisfy { $0.version == version })
        #expect(await releaser.calls == plan.affectedIDs)
        #expect(try LedgerStore().load(path: fixture.path) == nil)
    }

    @Test(
        "Changed seeds refuse an interrupted ledger, even when the requested subset is complete",
        arguments: [[PackageID("data-kit")], [PackageID("fonts-kit")]])
    func changedSeedsRefused(seeds: [PackageID]) async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let originalPlan = try fixture.plan()
        let plan = try fixture.plan(seeds: seeds)
        var ledger = ResumeLedger(
            planDigest: originalPlan.generatedFromManifestDigest, seeds: originalPlan.seeds)
        // The new data-kit-only plan looks complete, but the original text-kit run is interrupted.
        ledger.recordTag("data-kit", version: VersionFloor(major: 2, minor: 1, patch: 1))
        ledger.recordPullRequest("data-kit", url: "https://example/pr/data-kit")
        try LedgerStore().save(ledger, path: fixture.path)
        let originalBytes = try Data(contentsOf: URL(fileURLWithPath: fixture.path))
        let releaser = RecordingCascadeReleaser()
        let runner = fixture.runner(version: VersionFloor(major: 2, minor: 1, patch: 2), releaser: releaser)

        await #expect(
            throws: LedgerResumeError.seedMismatch(
                path: fixture.path, original: originalPlan.seeds, requested: seeds)
        ) {
            try await runner.execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        }
        #expect(await releaser.calls.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.path)) == originalBytes)
    }

    @Test("A changed graph is refused before any release, preserving the ledger", arguments: [false, true])
    func changedGraphRefused(completed: Bool) async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let originalPlan = try fixture.plan()
        let ledger =
            completed
            ? fixture.completedLedger(for: originalPlan)
            : ResumeLedger(planDigest: originalPlan.generatedFromManifestDigest, seeds: originalPlan.seeds)
        try LedgerStore().save(ledger, path: fixture.path)
        let originalBytes = try Data(contentsOf: URL(fileURLWithPath: fixture.path))
        let movedPlan = ReleasePlan(
            seeds: originalPlan.seeds, nodes: originalPlan.nodes,
            generatedFromManifestDigest: "changed-graph", schemaVersion: 1)
        let releaser = RecordingCascadeReleaser()
        let runner = fixture.runner(version: VersionFloor(major: 2, minor: 1, patch: 2), releaser: releaser)

        await #expect(throws: LedgerResumeError.planMismatch(path: fixture.path)) {
            try await runner.execute(plan: movedPlan, ledgerPath: fixture.path, using: fixture.provider)
        }
        #expect(await releaser.calls.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.path)) == originalBytes)
    }

    @Test("Thrown failures keep durable progress and planned versions for recovery")
    func interruptedRunRecovers() async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let plan = try fixture.plan()
        let version = VersionFloor(major: 2, minor: 1, patch: 1)
        let failingRunner = fixture.runner(
            version: version, releaser: RecordingCascadeReleaser(failure: .throwing))

        await #expect(throws: InterruptedCascade.self) {
            try await failingRunner.execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        }
        let saved = try #require(try LedgerStore().load(path: fixture.path))
        #expect(saved.isComplete("text-kit"))
        #expect(!saved.isComplete("data-kit"))
        #expect(saved.outcome(for: "data-kit")?.plannedVersion == version)

        let releaser = RecordingCascadeReleaser()
        let report = try await fixture.runner(
            version: VersionFloor(major: 3, minor: 0, patch: 0), releaser: releaser
        ).execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        #expect(report.didComplete)
        #expect(await releaser.calls == ["data-kit"])
        #expect(report.released.first?.version == version)
        #expect(try LedgerStore().load(path: fixture.path) == nil)
    }

    @Test("A clean halt retains its ledger, and a tagged node without a PR still resumes")
    func haltedRunAndPartialNodeRecover() async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let plan = try fixture.plan()
        let version = VersionFloor(major: 2, minor: 1, patch: 1)
        let halted = try await fixture.runner(
            version: version, releaser: RecordingCascadeReleaser(failure: .halted)
        ).execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        #expect(!halted.didComplete)
        var saved = try #require(try LedgerStore().load(path: fixture.path))
        #expect(saved.isComplete("text-kit"))
        #expect(saved.outcome(for: "data-kit")?.plannedVersion == version)
        // Simulate the tag reaching origin before the PR step completed on a subsequent attempt.
        saved.recordTag("data-kit", version: version)
        try LedgerStore().save(saved, path: fixture.path)

        let releaser = RecordingCascadeReleaser()
        let report = try await fixture.runner(
            version: VersionFloor(major: 3, minor: 0, patch: 0), releaser: releaser
        ).execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        #expect(report.didComplete)
        #expect(await releaser.calls == ["data-kit"])
        #expect(report.released.first?.version == version)
        #expect(try LedgerStore().load(path: fixture.path) == nil)
    }

    @Test("Malformed ledger JSON aborts without releasing or overwriting recovery data")
    func malformedLedgerRefused() async throws {
        let fixture = try CascadeLedgerFixture()
        defer { fixture.tearDown() }
        let original = Data("not ledger JSON".utf8)
        try original.write(to: URL(fileURLWithPath: fixture.path))
        let plan = try fixture.plan()
        let releaser = RecordingCascadeReleaser()
        let runner = fixture.runner(version: VersionFloor(major: 2, minor: 1, patch: 2), releaser: releaser)

        await #expect(throws: DecodingError.self) {
            try await runner.execute(plan: plan, ledgerPath: fixture.path, using: fixture.provider)
        }
        #expect(await releaser.calls.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.path)) == original)
    }
}
