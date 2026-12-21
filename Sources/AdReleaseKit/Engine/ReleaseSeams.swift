// The seams the pure `NodeReleaseSequencer` drives, plus the pure helpers that derive a node's
// propagation facts and its release naming. Live implementations live in `AdReleaseLive`; tests
// implement the seams in memory, so the per-node release flow is unit-tested without git/swift/gh.

/// Mutate the provisioned worktree into the release diff: apply each releasing upstream's new version
/// (a manifest `from:` floor rewrite on a major bump, `swift package update` + a resolved-pin
/// assertion on a caret bump) and promote the CHANGELOG to `version`. Returns nothing — the sequencer
/// commits whatever the worktree then carries, which (from a freshly provisioned, asserted-clean
/// worktree) is exactly this release's diff.
public protocol ReleaseStaging: Sendable {
    func stage(
        node: PlanNode,
        version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor],
        changelogEntries: [String],
        in worktree: WorktreeHandle
    ) throws
}

/// Build + test (and, when enabled, lint) the worktree. A *value* outcome carries the stage, the
/// parsed `[BuildFailure]` the repair seam consumes, and the raw log for diagnostics. A *throw* is the
/// build infrastructure failing (toolchain/spawn), which aborts the cascade — never a compile error.
public protocol NodeVerifying: Sendable {
    func verify(in worktree: WorktreeHandle) throws -> NodeVerifyOutcome
}

/// The richer cousin of `VerifyOutcome` (which the repair loop uses): it additionally carries the
/// failing stage and the raw log, so a non-repairable failure aborts with a useful message.
public enum NodeVerifyOutcome: Sendable, Equatable {
    case passed
    case failed(stage: VerificationResult.Stage, failures: [BuildFailure], log: String)
}

/// Run the bounded repair loop for a node whose post-major-bump VERIFY failed. The live impl wraps
/// `CompileRepairLoop` bound to this worktree and the injected model repairer; tests script it. The
/// authoritative `abandonedDownstream` is the executor's to compute, so this always passes `[]`.
public protocol NodeRepairing: Sendable {
    func repair(
        node: PackageID,
        apiDiff: DependencyAPIDiff,
        initialFailures: [BuildFailure],
        in worktree: WorktreeHandle
    ) async -> RepairLoopResult
}

/// Open a pull request for the already-pushed release branch and return its URL. A thin `gh` wrapper
/// bound to the node's repository; the branch push is the sequencer's job (via the `GitGateway`), so
/// this only creates the PR.
public protocol PullRequestOpening: Sendable {
    func openPullRequest(title: String, body: String, head: String, base: String) throws -> String
}

/// Pure derivation of a node's propagation facts — the single source both the sequencer (for the
/// major/repair decision and the changelog/PR text) and the live staging (to apply the edits) consult,
/// so the two can never disagree about what a node's incoming edges imply.
public enum PropagationAnalysis {
    /// The validated propagation decisions for the upstreams that have already released this run.
    /// `localPath` edges (which carry no floor) are skipped — a plan containing one is a structural
    /// blocker the executor refuses before any node is released.
    public static func releasedDecisions(
        node: PlanNode,
        releasedUpstreams: [PackageID: VersionFloor]
    ) throws -> [PropagationDecision] {
        try node.incomingInternalEdges.compactMap { edge in
            guard let released = releasedUpstreams[edge.dependency], let oldFloor = edge.requirement.floor
            else { return nil }
            return try PropagationDecision(
                dependency: edge.dependency, requirement: edge.requirement,
                oldFloor: oldFloor, releasedVersion: released
            ).validated(dependent: node.id)
        }
    }

    /// The engine-authored changelog lines recording this node's dependency bumps (empty for a seed).
    public static func changelogEntries(
        node: PlanNode,
        releasedUpstreams: [PackageID: VersionFloor]
    ) -> [String] {
        node.incomingInternalEdges.compactMap { edge in
            guard let released = releasedUpstreams[edge.dependency] else { return nil }
            return "Updated \(edge.dependency) to \(released)."
        }
    }

    /// The API delta for the first major bump among this node's released upstreams, or `nil` if none —
    /// the signal that VERIFY should fail-route to repair rather than abort. Blind by construction (no
    /// symbol-graph diff yet); the repairer works off the build errors.
    public static func firstMajorDiff(
        node: PlanNode,
        releasedUpstreams: [PackageID: VersionFloor]
    ) throws -> DependencyAPIDiff? {
        for decision in try releasedDecisions(node: node, releasedUpstreams: releasedUpstreams)
        where decision.bump == .major {
            return DependencyAPIDiff(
                dependency: decision.dependency,
                fromVersion: decision.oldFloor,
                toVersion: decision.releasedVersion)
        }
        return nil
    }
}

/// Pure naming for a release: the branch, the commit subject, and the PR title/body. Display strings
/// are derived here, never baked into the model.
public enum ReleaseNaming {
    public static func branchName(node: PlanNode, version: VersionFloor) -> String {
        "release/\(node.id)-\(version)"
    }

    public static func commitMessage(
        node: PlanNode,
        version: VersionFloor,
        propagationEntries: [String]
    ) -> String {
        guard !propagationEntries.isEmpty else { return "Release \(version)" }
        return "Release \(version)\n\n" + propagationEntries.map { "- \($0)" }.joined(separator: "\n")
    }

    public static func pullRequestTitle(node: PlanNode, version: VersionFloor) -> String {
        "Release \(node.id) \(version)"
    }

    public static func pullRequestBody(
        node: PlanNode,
        version: VersionFloor,
        propagationEntries: [String]
    ) -> String {
        var lines = ["Automated release cut by `adrelease`.", "", "- Version: `\(version)`"]
        if !propagationEntries.isEmpty {
            lines.append("- Propagation:")
            lines.append(contentsOf: propagationEntries.map { "  - \($0)" })
        }
        return lines.joined(separator: "\n")
    }
}
