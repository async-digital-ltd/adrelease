/// One node's recorded outcome in a cascade. A node is *complete* once it has both been tagged and
/// had its PR opened; a partially-done node (tagged but no PR) resumes at the PR step.
public struct NodeOutcome: Codable, Sendable, Equatable {
    public let id: PackageID
    /// The version the cascade DECIDED to release this node at, recorded *before* the release is
    /// attempted. On resume this is used verbatim rather than re-deriving from the baseline — a
    /// re-derivation after a kill would read the just-pushed tag from origin and bump *again*,
    /// double-cutting a higher (irreversible) version. The recorded value makes the version stable
    /// across a resume; the sequencer's `remoteTagExists` check then makes the actual tagging idempotent.
    public var plannedVersion: VersionFloor?
    public var taggedVersion: VersionFloor?
    public var pullRequestURL: String?

    public init(
        id: PackageID,
        plannedVersion: VersionFloor? = nil,
        taggedVersion: VersionFloor? = nil,
        pullRequestURL: String? = nil
    ) {
        self.id = id
        self.plannedVersion = plannedVersion
        self.taggedVersion = taggedVersion
        self.pullRequestURL = pullRequestURL
    }

    public var isComplete: Bool { taggedVersion != nil && pullRequestURL != nil }
}

/// The resume record for one cascade run. Persisted between runs so a cascade killed partway through
/// resumes where it left off — never re-tagging a node that already published a (irreversible) tag.
///
/// The `planDigest` ties the ledger to the graph it was started from (the
/// `ReleasePlan.generatedFromManifestDigest`); the caller must also compare the seed sets before
/// resuming. A completed run's ledger must be retired before starting a later release.
public struct ResumeLedger: Codable, Sendable {
    public let planDigest: String
    /// The seed set the cascade was started from — the resume *entrypoint*, so a re-run can re-derive
    /// the same plan from the same `--seed` arguments. (Consumed by the release driver, not here.)
    public let seeds: [PackageID]
    /// Per-node outcomes, kept sorted by id so a ledger serialises deterministically regardless of the
    /// order the driver happened to process nodes.
    public private(set) var outcomes: [NodeOutcome]

    public init(planDigest: String, seeds: [PackageID], outcomes: [NodeOutcome] = []) {
        self.planDigest = planDigest
        self.seeds = seeds
        self.outcomes = outcomes
    }

    public func outcome(for id: PackageID) -> NodeOutcome? {
        outcomes.first { $0.id == id }
    }

    public func isComplete(_ id: PackageID) -> Bool {
        outcome(for: id)?.isComplete ?? false
    }

    /// True if this ledger was started from the same graph. Seeds must be checked separately.
    public func matches(planDigest digest: String) -> Bool {
        planDigest == digest
    }

    /// The nodes still to do, preserving the supplied topological order. Resume processes exactly
    /// these; completed nodes are skipped, so already-published tags are never re-cut.
    public func pendingNodes(inTopoOrder order: [PackageID]) -> [PackageID] {
        order.filter { !isComplete($0) }
    }

    /// Records the version a node will be released at, *before* the release runs — the durable intent
    /// a resume reads back instead of re-deriving (see `NodeOutcome.plannedVersion`). Idempotent.
    public mutating func recordPlannedVersion(_ id: PackageID, version: VersionFloor) {
        update(id) { $0.plannedVersion = version }
    }

    /// Records a node's tag. Idempotent: re-recording the same node updates in place.
    public mutating func recordTag(_ id: PackageID, version: VersionFloor) {
        update(id) { $0.taggedVersion = version }
    }

    /// Records a node's opened PR. Idempotent.
    public mutating func recordPullRequest(_ id: PackageID, url: String) {
        update(id) { $0.pullRequestURL = url }
    }

    /// Recovers a ledger write lost to a mid-run kill. A node may have had its tag pushed to origin
    /// *before* the ledger recorded it; on resume the ledger shows it pending and a naive re-run would
    /// try to re-tag (and fail, since the tag exists). Given the versions already published on origin
    /// (the caller queries `GitGateway.remoteTagExists` per node's expected tag), this marks those
    /// nodes as tagged — so the cascade resumes at their PR step rather than re-cutting the tag.
    public mutating func reconcile(publishedVersions: [PackageID: VersionFloor]) {
        for (id, version) in publishedVersions where outcome(for: id)?.taggedVersion == nil {
            recordTag(id, version: version)
        }
    }

    private mutating func update(_ id: PackageID, _ change: (inout NodeOutcome) -> Void) {
        if let index = outcomes.firstIndex(where: { $0.id == id }) {
            change(&outcomes[index])
        } else {
            var outcome = NodeOutcome(id: id)
            change(&outcome)
            outcomes.append(outcome)
            outcomes.sort { $0.id < $1.id }
        }
    }
}
