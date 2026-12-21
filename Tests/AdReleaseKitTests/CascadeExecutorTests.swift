import AdReleaseKit
import Testing

// MARK: - Fakes & builders

private func version(_ string: String) -> VersionFloor { VersionFloor(string)! }

private func node(_ id: PackageID, _ order: Int, seed: Bool = false, blocker: Bool = false) -> PlanNode {
    PlanNode(
        id: id,
        classification: seed ? .sourceChangedSeed : .dependentOnly,
        propagation: blocker ? .structuralRewriteRequired : (seed ? .sourceRelease : .caretBump),
        order: order,
        upstreamSeeds: [],
        incomingInternalEdges: [])
}

private func plan(_ nodes: [PlanNode], seeds: [PackageID]) -> ReleasePlan {
    ReleasePlan(seeds: seeds, nodes: nodes, generatedFromManifestDigest: "digest", schemaVersion: 1)
}

private struct FixedVersionPlanner: VersionPlanner {
    let versions: [PackageID: VersionFloor]
    func version(for node: PlanNode, releasedUpstreams: [PackageID: VersionFloor]) async throws -> VersionFloor {
        versions[node.id] ?? VersionFloor(major: 1, minor: 0, patch: 0)
    }
}

private struct ReleaserError: Error {}

private actor ScriptedReleaser: NodeReleaser {
    private let scripted: [PackageID: NodeReleaseOutcome]
    private let throwOn: Set<PackageID>
    private(set) var releaseCalls: [PackageID] = []
    private(set) var seenUpstreams: [PackageID: [PackageID: VersionFloor]] = [:]

    init(_ scripted: [PackageID: NodeReleaseOutcome] = [:], throwOn: Set<PackageID> = []) {
        self.scripted = scripted
        self.throwOn = throwOn
    }

    func release(
        node: PlanNode,
        at version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> NodeReleaseOutcome {
        releaseCalls.append(node.id)
        seenUpstreams[node.id] = releasedUpstreams
        if throwOn.contains(node.id) { throw ReleaserError() }
        return scripted[node.id] ?? .released(tag: version, pullRequestURL: "https://example/pr/\(node.id)")
    }
}

// MARK: - Tests

@Suite("Cascade executor")
struct CascadeExecutorTests {
    @Test("Acceptance: a 2-node caret chain releases both in topo order; the dependent sees the seed's new version")
    func caretCascade() async throws {
        let releasePlan = plan([node("text-kit", 0, seed: true), node("data-kit", 1)], seeds: ["text-kit"])
        let planner = FixedVersionPlanner(versions: ["text-kit": version("2.2.0"), "data-kit": version("2.1.2")])
        let releaser = ScriptedReleaser()
        let executor = CascadeExecutor(versionPlanner: planner, releaser: releaser)

        let report = try await executor.execute(
            plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["text-kit"]))

        #expect(report.didComplete)
        #expect(report.released.map(\.id) == ["text-kit", "data-kit"])  // topo order, two tags + two PRs
        #expect(report.ledger.isComplete("text-kit"))
        #expect(report.ledger.isComplete("data-kit"))
        // The dependent's release saw the seed's freshly-released version.
        #expect(await releaser.seenUpstreams["data-kit"]?["text-kit"] == version("2.2.0"))
    }

    @Test("A plan with a structural blocker is refused before any release")
    func structuralBlockerRefused() async throws {
        let releasePlan = plan(
            [node("files-kit", 0, seed: true), node("files-trace", 1, blocker: true)],
            seeds: ["files-kit"])
        let releaser = ScriptedReleaser()
        let executor = CascadeExecutor(versionPlanner: FixedVersionPlanner(versions: [:]), releaser: releaser)

        await #expect(throws: AdReleaseError.self) {
            try await executor.execute(
                plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["files-kit"]))
        }
        #expect(await releaser.releaseCalls.isEmpty)  // nothing was attempted
    }

    @Test("Resume skips a completed node and only releases what's pending")
    func resumeSkipsCompleted() async throws {
        let releasePlan = plan([node("text-kit", 0, seed: true), node("data-kit", 1)], seeds: ["text-kit"])
        var ledger = ResumeLedger(planDigest: "digest", seeds: ["text-kit"])
        ledger.recordTag("text-kit", version: version("2.2.0"))
        ledger.recordPullRequest("text-kit", url: "https://example/pr/text-kit")

        let releaser = ScriptedReleaser()
        let executor = CascadeExecutor(
            versionPlanner: FixedVersionPlanner(versions: ["data-kit": version("2.1.2")]), releaser: releaser)

        let report = try await executor.execute(plan: releasePlan, ledger: ledger)

        #expect(report.released.map(\.id) == ["data-kit"])  // only the pending node
        #expect(await releaser.releaseCalls == ["data-kit"])  // text-kit was NOT re-released
        // The already-released seed is still visible to the dependent.
        #expect(await releaser.seenUpstreams["data-kit"]?["text-kit"] == version("2.2.0"))
    }

    @Test("A halt stops the cascade: nothing downstream is released, the report names the abandoned nodes")
    func haltStopsDownstream() async throws {
        let releasePlan = plan(
            [node("a", 0, seed: true), node("b", 1), node("c", 2)], seeds: ["a"])
        let haltReport = RepairHaltReport(
            node: "b", dependency: "a", fromVersion: version("1.0.0"), toVersion: version("2.0.0"),
            reason: .conceded, attemptsUsed: 1, finalFailures: [], lastRationale: "unfixable",
            abandonedDownstream: ["c"])
        let releaser = ScriptedReleaser(["b": .halted(haltReport)])
        let executor = CascadeExecutor(versionPlanner: FixedVersionPlanner(versions: [:]), releaser: releaser)

        let report = try await executor.execute(
            plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["a"]))

        #expect(!report.didComplete)
        #expect(report.halt?.node == "b")
        #expect(report.released.map(\.id) == ["a"])  // only the node before the halt
        #expect(report.abandoned == ["c"])  // c was never attempted
        #expect(await releaser.releaseCalls == ["a", "b"])  // c not reached
        #expect(!report.ledger.isComplete("b"))  // the halted node is not tagged
    }

    @Test("A partially-done node (tagged, no PR) is re-released — the seam is all-or-nothing, not PR-only")
    func partialNodeReReleased() async throws {
        let releasePlan = plan([node("text-kit", 0, seed: true), node("data-kit", 1)], seeds: ["text-kit"])
        var ledger = ResumeLedger(planDigest: "digest", seeds: ["text-kit"])
        ledger.recordTag("text-kit", version: version("2.2.0"))  // tagged, but no PR → not complete

        let releaser = ScriptedReleaser()
        let planner = FixedVersionPlanner(
            versions: ["text-kit": version("2.2.0"), "data-kit": version("2.1.2")])
        let executor = CascadeExecutor(versionPlanner: planner, releaser: releaser)

        let report = try await executor.execute(plan: releasePlan, ledger: ledger)

        #expect(await releaser.releaseCalls == ["text-kit", "data-kit"])  // the partial node is re-released
        #expect(report.ledger.isComplete("text-kit"))
    }

    @Test("An unexpected seam throw propagates and aborts the cascade after the nodes already done")
    func seamThrowAborts() async throws {
        let releasePlan = plan([node("a", 0, seed: true), node("b", 1), node("c", 2)], seeds: ["a"])
        let releaser = ScriptedReleaser(throwOn: ["b"])
        let executor = CascadeExecutor(versionPlanner: FixedVersionPlanner(versions: [:]), releaser: releaser)

        await #expect(throws: ReleaserError.self) {
            try await executor.execute(
                plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["a"]))
        }
        #expect(await releaser.releaseCalls == ["a", "b"])  // aborted at b; c never reached
    }

    @Test("An empty plan completes with nothing released")
    func emptyPlanCompletes() async throws {
        let releaser = ScriptedReleaser()
        let executor = CascadeExecutor(versionPlanner: FixedVersionPlanner(versions: [:]), releaser: releaser)

        let report = try await executor.execute(
            plan: plan([], seeds: []), ledger: ResumeLedger(planDigest: "digest", seeds: []))

        #expect(report.didComplete)
        #expect(report.released.isEmpty)
        #expect(report.abandoned.isEmpty)
        #expect(await releaser.releaseCalls.isEmpty)
    }

    @Test("A halt on the last node yields an empty abandoned list (no out-of-bounds)")
    func haltOnLastNode() async throws {
        let releasePlan = plan([node("a", 0, seed: true), node("b", 1)], seeds: ["a"])
        let haltReport = RepairHaltReport(
            node: "b", dependency: "a", fromVersion: version("1.0.0"), toVersion: version("2.0.0"),
            reason: .conceded, attemptsUsed: 1, finalFailures: [], lastRationale: "x", abandonedDownstream: [])
        let releaser = ScriptedReleaser(["b": .halted(haltReport)])
        let executor = CascadeExecutor(versionPlanner: FixedVersionPlanner(versions: [:]), releaser: releaser)

        let report = try await executor.execute(
            plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["a"]))

        #expect(report.halt?.node == "b")
        #expect(report.released.map(\.id) == ["a"])
        #expect(report.abandoned.isEmpty)
    }

    @Test("Resume uses the RECORDED planned version, not a re-derived one — no double-release at a higher tag")
    func resumeUsesRecordedVersionNotRederived() async throws {
        let releasePlan = plan([node("text-kit", 0, seed: true)], seeds: ["text-kit"])
        // A prior run decided 2.0.0 and persisted it before cutting the tag.
        var ledger = ResumeLedger(planDigest: "digest", seeds: ["text-kit"])
        ledger.recordPlannedVersion("text-kit", version: version("2.0.0"))
        // The planner would now RE-DERIVE 3.0.0 (origin baseline moved to include the pushed 2.0.0 tag).
        let planner = FixedVersionPlanner(versions: ["text-kit": version("3.0.0")])
        let releaser = ScriptedReleaser()
        let report = try await CascadeExecutor(versionPlanner: planner, releaser: releaser).execute(
            plan: releasePlan, ledger: ledger)

        #expect(report.released.first?.version == version("2.0.0"))  // stable: the recorded version, not 3.0.0
        #expect(await releaser.seenUpstreams["text-kit"] != nil)
    }

    @Test("onLedgerUpdate persists twice per node — after the planned-version record, then on completion")
    func onLedgerUpdateFiresPerPhase() async throws {
        let releasePlan = plan([node("text-kit", 0, seed: true)], seeds: ["text-kit"])
        let executor = CascadeExecutor(
            versionPlanner: FixedVersionPlanner(versions: ["text-kit": version("2.2.0")]),
            releaser: ScriptedReleaser())
        final class Box: @unchecked Sendable { var planned: [Int] = []; var complete: [Int] = [] }
        let box = Box()

        _ = try await executor.execute(
            plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["text-kit"])
        ) { ledger in
            box.planned.append(ledger.outcomes.filter { $0.plannedVersion != nil }.count)
            box.complete.append(ledger.outcomes.filter(\.isComplete).count)
        }

        #expect(box.planned == [1, 1])   // planned recorded on the first call, still present on the second
        #expect(box.complete == [0, 1])  // not complete after plan-record; complete after release
    }

    @Test("A throw from onLedgerUpdate aborts the cascade (a non-durable ledger must not be ignored)")
    func onLedgerUpdateThrowAborts() async throws {
        struct PersistError: Error {}
        let releasePlan = plan([node("text-kit", 0, seed: true)], seeds: ["text-kit"])
        let executor = CascadeExecutor(
            versionPlanner: FixedVersionPlanner(versions: ["text-kit": version("2.2.0")]),
            releaser: ScriptedReleaser())

        await #expect(throws: PersistError.self) {
            try await executor.execute(
                plan: releasePlan, ledger: ResumeLedger(planDigest: "digest", seeds: ["text-kit"])
            ) { _ in throw PersistError() }
        }
    }
}
