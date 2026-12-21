import AdReleaseKit
import Foundation

/// The production `NodeReleaser` the cascade drives. Per node it assembles the worktree-scoped live
/// seams — a `LiveGitGateway` over the node's own checkout, the staging/verify/repair/PR seams, and the
/// node's resolved `owner/repo` — and runs the pure `NodeReleaseSequencer`. Keeping the live wiring
/// here (and the orchestration in the pure sequencer) is what lets the per-node flow be unit-tested.
///
/// Each node lives in its own repository, so the gateway is built per call against the node's
/// resolved checkout directory (`PackageCheckoutResolver`, so nested layouts work); worktrees land
/// under a shared `worktreeContainer` (`<container>/<id>`).
public struct LiveNodeReleaser: NodeReleaser {
    private let checkoutRoot: String
    private let worktreeContainer: String
    private let configPath: String
    private let repairer: any CompileRepairer
    private let maxRepairAttempts: Int
    private let runLint: Bool
    private let baseRef: String
    private let pullRequestBase: String
    /// The PR opener to use, or `nil` to build the live `gh`-backed one bound to the node's resolved
    /// `owner/repo`. Injected only by the hermetic integration test, so the real cascade keeps its
    /// `gh` default while the test drives the genuine release path with no GitHub round-trip.
    private let pullRequestOpening: (any PullRequestOpening)?

    public init(
        checkoutRoot: String,
        worktreeContainer: String,
        configPath: String,
        repairer: any CompileRepairer = StubCompileRepairer(),
        maxRepairAttempts: Int = 3,
        runLint: Bool = false,
        baseRef: String = "origin/main",
        pullRequestBase: String = "main",
        pullRequestOpening: (any PullRequestOpening)? = nil
    ) {
        self.checkoutRoot = checkoutRoot
        self.worktreeContainer = worktreeContainer
        self.configPath = configPath
        self.repairer = repairer
        self.maxRepairAttempts = maxRepairAttempts
        self.runLint = runLint
        self.baseRef = baseRef
        self.pullRequestBase = pullRequestBase
        self.pullRequestOpening = pullRequestOpening
    }

    public func release(
        node: PlanNode,
        at version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> NodeReleaseOutcome {
        let repositoryPath = try PackageCheckoutResolver(checkoutRoot: checkoutRoot).directory(for: node.id)
        let gateway = LiveGitGateway(repositoryPath: repositoryPath, worktreeContainer: worktreeContainer)
        let provider = LiveManifestProvider(configPath: configPath, checkoutRoot: checkoutRoot)
        // An injected opener (the integration test) bypasses GitHub-slug resolution entirely; the
        // default path resolves the checkout's `owner/repo` to bind the live `gh` opener.
        let pullRequests = try pullRequestOpening
            ?? LivePullRequestOpener(repository: GitRemoteSlug.resolve(checkoutPath: repositoryPath))

        let sequencer = NodeReleaseSequencer(
            gateway: gateway,
            staging: LiveReleaseStaging(manifestProvider: provider),
            verifier: LiveNodeVerifying(runLint: runLint),
            repairing: LiveNodeRepairing(repairer: repairer, maxAttempts: maxRepairAttempts),
            pullRequests: pullRequests,
            baseRef: baseRef,
            pullRequestBase: pullRequestBase)

        return try await sequencer.release(node: node, at: version, releasedUpstreams: releasedUpstreams)
    }
}
