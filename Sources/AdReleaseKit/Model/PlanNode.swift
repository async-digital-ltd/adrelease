/// One node of the approve-able plan, in topological position.
public struct PlanNode: Sendable, Codable, Identifiable {
    public let id: PackageID
    public let classification: Classification
    public let propagation: PropagationType
    /// 0-based topological position. Stable across runs (deterministic tie-break), so it
    /// doubles as the resume ledger cursor.
    public let order: Int
    /// Which requested seed(s) reach this node, sorted.
    public let upstreamSeeds: [PackageID]
    /// The incoming internal edges from upstreams that are themselves releasing — the exact
    /// edges propagation will act on, sorted by dependency id.
    public let incomingInternalEdges: [EdgeSummary]

    public init(
        id: PackageID,
        classification: Classification,
        propagation: PropagationType,
        order: Int,
        upstreamSeeds: [PackageID],
        incomingInternalEdges: [EdgeSummary]
    ) {
        self.id = id
        self.classification = classification
        self.propagation = propagation
        self.order = order
        self.upstreamSeeds = upstreamSeeds
        self.incomingInternalEdges = incomingInternalEdges
    }

    /// A structured (not stringly-typed) summary of one incoming edge. Propagation consumes the
    /// `requirement` directly; rendering stringifies it, never the reverse.
    public struct EdgeSummary: Sendable, Codable, Equatable {
        public let dependency: PackageID
        public let requirement: DependencyRequirement
        /// Set only when this edge is numerically a `from:` caret (`isCaret == true`) but the plan
        /// phase found its declaration in the dependent's manifest *text* is not one
        /// `ManifestFloorRewrite` can safely edit — e.g. an explicit `.upToNextMajor(from:)` spelling,
        /// which `dump-package` reports identically to `from:` sugar. Never set for
        /// a non-caret edge; `isCaret` alone already explains those.
        public let unwritableDetail: String?

        public init(
            dependency: PackageID, requirement: DependencyRequirement, unwritableDetail: String? = nil
        ) {
            self.dependency = dependency
            self.requirement = requirement
            self.unwritableDetail = unwritableDetail
        }

        public var isCaret: Bool { requirement.isCaret }
        public var isVersioned: Bool { requirement.isVersioned }

        /// A copy of this edge marked as found-but-unwritable, carrying why.
        func markingUnwritable(_ detail: String) -> Self {
            EdgeSummary(dependency: dependency, requirement: requirement, unwritableDetail: detail)
        }
    }
}
