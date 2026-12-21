/// Releases ONE node end-to-end, in a provisioned worktree, over injected seams. This is the live
/// `NodeReleaser` the cascade drives, factored as pure orchestration (the same shape as
/// `CascadeExecutor` and `CompileRepairLoop`) so its safety invariants are unit-tested with fakes:
///
/// 1. **Clean before edits** — `assertClean` runs at ISOLATE, before staging touches a byte.
/// 2. **Never tag a broken node** — a failed VERIFY either routes to repair (major bump) or aborts
///    (anything else); a repair halt returns `.halted` *before* any tag.
/// 3. **Tag idempotency** — a tag already on origin (a prior killed run pushed it) is not re-cut; the
///    node still advances to push-branch + PR, so a resume completes it rather than failing.
/// 4. **No empty release** — a release that changes no bytes aborts rather than tagging an unchanged
///    tree / opening a content-free PR.
/// 5. **Worktree always torn down** — success or halt, the worktree is removed.
///
/// The ordering COMMIT → TAG → PUSH-TAG → PUSH-BRANCH → PR is fixed and atomic within this one call,
/// so a kill cannot interleave them across process boundaries (the reason the driver runs a whole node in
/// one engine invocation rather than step-by-step from the skill).
public struct NodeReleaseSequencer: Sendable {
    private let gateway: any GitGateway
    private let committer: SafeCommitter
    private let staging: any ReleaseStaging
    private let verifier: any NodeVerifying
    private let repairing: any NodeRepairing
    private let pullRequests: any PullRequestOpening
    /// The ref a worktree is provisioned from (e.g. `origin/main`).
    private let baseRef: String
    /// The branch a PR targets (e.g. `main`).
    private let pullRequestBase: String

    public init(
        gateway: any GitGateway,
        staging: any ReleaseStaging,
        verifier: any NodeVerifying,
        repairing: any NodeRepairing,
        pullRequests: any PullRequestOpening,
        baseRef: String = "origin/main",
        pullRequestBase: String = "main"
    ) {
        self.gateway = gateway
        self.committer = SafeCommitter(gateway: gateway)
        self.staging = staging
        self.verifier = verifier
        self.repairing = repairing
        self.pullRequests = pullRequests
        self.baseRef = baseRef
        self.pullRequestBase = pullRequestBase
    }

    public func release(
        node: PlanNode,
        at version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> NodeReleaseOutcome {
        let worktree = try gateway.provisionCleanWorktree(for: node.id, fromRef: baseRef)
        defer { try? gateway.removeWorktree(worktree) }
        try committer.assertClean(worktree, for: node.id)

        let entries = PropagationAnalysis.changelogEntries(node: node, releasedUpstreams: releasedUpstreams)
        try staging.stage(
            node: node, version: version, releasedUpstreams: releasedUpstreams,
            changelogEntries: entries, in: worktree)

        switch try verifier.verify(in: worktree) {
        case .passed:
            break
        case let .failed(stage, failures, log):
            // A major bump can legitimately break downstream source — route to the bounded repair
            // loop. Anything else (a caret/test/lint failure) is unexpected: abort loudly, don't tag.
            guard
                let majorDiff = try PropagationAnalysis.firstMajorDiff(
                    node: node, releasedUpstreams: releasedUpstreams)
            else {
                throw AdReleaseError.nodeVerificationFailed(node.id, stage: stage, log: log)
            }
            switch await repairing.repair(
                node: node.id, apiDiff: majorDiff, initialFailures: failures, in: worktree) {
            case .repaired:
                break  // the worktree keeps the repair edits; they commit with the rest of the diff
            case let .halted(report):
                return .halted(report)
            }
        }

        // A fresh, asserted-clean worktree means the uncommitted set IS exactly this release's diff
        // (propagation + CHANGELOG, plus any repair edits) — including newly created files like a first
        // CHANGELOG.md, which `status --porcelain` reports as untracked. Defensively drop `.build/`: the
        // VERIFY step builds in the worktree, and a package that fails to gitignore its build directory
        // would otherwise sweep hundreds of artefacts into the commit (the guard then refuses with an
        // opaque error). Real packages gitignore it; this makes a mis-configured one degrade gracefully.
        let changedPaths = try gateway.uncommittedPaths(in: worktree)
            .filter { $0 != ".build" && !$0.hasPrefix(".build/") }
        guard !changedPaths.isEmpty else {
            throw AdReleaseError.nodeProducedNoChanges(node.id)
        }
        try committer.commit(
            paths: changedPaths,
            message: ReleaseNaming.commitMessage(node: node, version: version, propagationEntries: entries),
            in: worktree, for: node.id)

        let tagName = version.description
        // Idempotent: if a prior killed run already pushed this tag, don't re-cut it (that would fail);
        // fall through to push-branch + PR so the resume still completes the node.
        if try gateway.remoteTagExists(tagName, in: worktree) == false {
            try gateway.tag(tagName, in: worktree)
            try gateway.pushTag(tagName, in: worktree)
        }

        let branch = ReleaseNaming.branchName(node: node, version: version)
        try gateway.pushBranch(branch, in: worktree)
        let url = try pullRequests.openPullRequest(
            title: ReleaseNaming.pullRequestTitle(node: node, version: version),
            body: ReleaseNaming.pullRequestBody(node: node, version: version, propagationEntries: entries),
            head: branch, base: pullRequestBase)
        return .released(tag: version, pullRequestURL: url)
    }
}
