/// Decides the version each node is released at: a seed's level comes from the semver decision over its
/// baseline; a dependent's bump is derived from its own change once its upstreams have moved. Injected
/// so the executor's orchestration is unit-tested without a model or git.
public protocol VersionPlanner: Sendable {
    func version(for node: PlanNode, releasedUpstreams: [PackageID: VersionFloor]) async throws -> VersionFloor
}

/// Releases ONE node at a chosen version: isolate a fresh worktree, propagate the upstreams' new
/// versions, resolve + verify, repair on a major-bump break, then commit/tag/PR.
/// Returns either a published outcome or a clean halt. A *thrown* error is an unexpected IO failure
/// that aborts the cascade; the expected "couldn't repair" path is `.halted`, not a throw.
public protocol NodeReleaser: Sendable {
    func release(
        node: PlanNode,
        at version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> NodeReleaseOutcome
}

public enum NodeReleaseOutcome: Sendable, Equatable {
    case released(tag: VersionFloor, pullRequestURL: String)
    case halted(RepairHaltReport)
}

/// One node successfully released this run.
public struct ReleasedNode: Sendable, Equatable {
    public let id: PackageID
    public let version: VersionFloor
    public let pullRequestURL: String

    public init(id: PackageID, version: VersionFloor, pullRequestURL: String) {
        self.id = id
        self.version = version
        self.pullRequestURL = pullRequestURL
    }
}

/// The result of a cascade run: what was released, whether it halted, and what was therefore not
/// attempted. The updated `ledger` is the durable resume record (already persisted by the releaser
/// after each node, but returned for the caller's report).
public struct CascadeReport: Sendable {
    public let released: [ReleasedNode]
    public let halt: RepairHaltReport?
    public let abandoned: [PackageID]
    public let ledger: ResumeLedger

    public init(released: [ReleasedNode], halt: RepairHaltReport?, abandoned: [PackageID], ledger: ResumeLedger) {
        self.released = released
        self.halt = halt
        self.abandoned = abandoned
        self.ledger = ledger
    }

    public var didComplete: Bool { halt == nil }
}

/// Phase 2: walk the approved plan in topological order and release each node, resuming from the
/// ledger and stopping cleanly at the first halt. Pure orchestration over injected seams — the engine
/// owns the order and the must-not-tag-downstream guarantee; the seams own git, the model, and IO.
public struct CascadeExecutor: Sendable {
    private let versionPlanner: any VersionPlanner
    private let releaser: any NodeReleaser

    public init(versionPlanner: any VersionPlanner, releaser: any NodeReleaser) {
        self.versionPlanner = versionPlanner
        self.releaser = releaser
    }

    /// Releases the plan's affected set in topo order, skipping nodes the ledger marks complete.
    /// Refuses a plan with a structural blocker. On a node halt, stops: nothing downstream is
    /// attempted, and `CascadeReport.abandoned` names what this run skipped (the authoritative,
    /// resume-aware value — it supersedes a halt report's `abandonedDownstream`).
    ///
    /// Not safe for concurrent invocation against overlapping plans on the same repo — the pure core
    /// makes no locking guarantee; serialising cascades is the caller's responsibility.
    /// `onLedgerUpdate` is invoked with the ledger after **every** node completes, so a caller can
    /// persist it durably between nodes — the per-node RECORD the resume story depends on (the pure
    /// executor can do no IO itself). It defaults to a no-op so unit tests need not supply it; a throw
    /// from it aborts the cascade, since continuing on a non-durable ledger would make a later resume
    /// re-cut a tag.
    public func execute(
        plan: ReleasePlan,
        ledger startingLedger: ResumeLedger,
        onLedgerUpdate: @Sendable (ResumeLedger) throws -> Void = { _ in }
    ) async throws -> CascadeReport {
        let structural = plan.structuralBlockerIDs
        guard structural.isEmpty else {
            throw AdReleaseError.cascadeHasStructuralBlocker(nodes: structural)
        }

        var ledger = startingLedger
        var releasedUpstreams = alreadyReleased(in: ledger)
        var released: [ReleasedNode] = []

        let pending = ledger.pendingNodes(inTopoOrder: plan.affectedIDs)
        let planNodesByID = Dictionary(uniqueKeysWithValues: plan.nodes.map { ($0.id, $0) })

        for (index, id) in pending.enumerated() {
            // Unreachable for a well-formed plan (pending ⊆ affectedIDs == node ids), but the ledger
            // and plan disagreeing is exactly the "confidently wrong" state to abort on, not skip.
            guard let node = planNodesByID[id] else {
                throw AdReleaseError.pendingNodeNotInPlan(id)
            }
            // Resume safety: if a prior run already decided this node's version, reuse it verbatim.
            // Re-deriving would read the just-pushed tag from origin and bump again — double-cutting a
            // higher version. Otherwise decide now and persist the intent BEFORE any tag is cut.
            let version: VersionFloor
            if let planned = ledger.outcome(for: id)?.plannedVersion {
                version = planned
            } else {
                version = try await versionPlanner.version(for: node, releasedUpstreams: releasedUpstreams)
                ledger.recordPlannedVersion(id, version: version)
                try onLedgerUpdate(ledger)
            }

            switch try await releaser.release(node: node, at: version, releasedUpstreams: releasedUpstreams) {
            case let .released(tag, pullRequestURL):
                ledger.recordTag(id, version: tag)
                ledger.recordPullRequest(id, url: pullRequestURL)
                try onLedgerUpdate(ledger)  // persist before advancing, so a kill resumes accurately
                releasedUpstreams[id] = tag
                released.append(ReleasedNode(id: id, version: tag, pullRequestURL: pullRequestURL))
            case let .halted(report):
                let abandoned = Array(pending[(index + 1)...])
                return CascadeReport(released: released, halt: report, abandoned: abandoned, ledger: ledger)
            }
        }

        return CascadeReport(released: released, halt: nil, abandoned: [], ledger: ledger)
    }

    private func alreadyReleased(in ledger: ResumeLedger) -> [PackageID: VersionFloor] {
        var result: [PackageID: VersionFloor] = [:]
        for outcome in ledger.outcomes {
            if let version = outcome.taggedVersion {
                result[outcome.id] = version
            }
        }
        return result
    }
}
