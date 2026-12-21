/// The read-only output of Phase 1: the affected set in topological order, with each node's
/// classification and propagation type. This single `Codable` artefact is what the resume ledger
/// and the skill's approval gate both consume — the human-readable rendering is a pure projection of it.
public struct ReleasePlan: Sendable, Codable {
    /// The seeds as requested, sorted.
    public let seeds: [PackageID]
    /// The affected set (seeds ∪ transitive internal dependents), in topological order.
    public let nodes: [PlanNode]
    /// A stable, machine-independent digest of the derived graph. The ledger compares it to detect
    /// "the graph moved under me, replan" without trusting raw manifest text.
    public let generatedFromManifestDigest: String
    /// Format version, so the ledger and the skill can detect plan-schema drift. Currently 1.
    public let schemaVersion: Int

    public init(
        seeds: [PackageID],
        nodes: [PlanNode],
        generatedFromManifestDigest: String,
        schemaVersion: Int
    ) {
        self.seeds = seeds
        self.nodes = nodes
        self.generatedFromManifestDigest = generatedFromManifestDigest
        self.schemaVersion = schemaVersion
    }

    /// The affected package ids in topological order. A convenience projection of `nodes`,
    /// which remains the canonical source.
    public var affectedIDs: [PackageID] { nodes.map(\.id) }

    /// The nodes that need a structural rewrite (a local-path edge that cannot be version-cascaded).
    /// The single definition of "what counts as a structural blocker" — both the skill's approval gate and
    /// the executor consume this so the predicate can't drift.
    public var structuralBlockerIDs: [PackageID] {
        nodes.filter { $0.propagation == .structuralRewriteRequired }.map(\.id)
    }

    /// True if any node needs a structural rewrite — the skill refuses to auto-approve when this is set.
    public var hasStructuralBlocker: Bool {
        !structuralBlockerIDs.isEmpty
    }

    /// One blocked node paired with the specific edge that blocked it.
    public struct BlockingEdge: Sendable, Equatable {
        public let node: PackageID
        public let edge: PlanNode.EdgeSummary

        public init(node: PackageID, edge: PlanNode.EdgeSummary) {
            self.node = node
            self.edge = edge
        }
    }

    /// The exact edges behind `structuralBlockerIDs`, so a caller can say *why* a run is blocked
    /// instead of asserting a cause. It lives here beside the predicate rather than in the renderer
    /// because a second copy of "what blocks" is the drift this type exists to prevent: the CLI
    /// used to print "a local-path edge cannot be version-cascaded" unconditionally, which silently
    /// became false once a non-caret versioned pin could block too.
    ///
    /// A numerically-caret edge whose declaration text turned out to be unwritable
    /// (`unwritableDetail != nil`) blocks its node too, so it must be named here alongside the
    /// non-caret case rather than only showing up as an opaque `structuralRewriteRequired` with no
    /// edge to point at.
    public var blockingEdges: [BlockingEdge] {
        nodes
            .filter { $0.propagation == .structuralRewriteRequired }
            .flatMap { node in
                node.incomingInternalEdges
                    .filter { !$0.isCaret || $0.unwritableDetail != nil }
                    .map { BlockingEdge(node: node.id, edge: $0) }
            }
    }
}
