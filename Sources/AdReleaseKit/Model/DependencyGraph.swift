/// The internal dependency DAG over the managed package set.
///
/// `nodes` is the full managed universe (so an island is a real node that simply never
/// appears as anyone's dependency, rather than an absence). Forward (`dependents`) and
/// inverted (`dependencies`) adjacency are both precomputed: the affected-set walk reads
/// `dependents`, the topological sort reads `dependencies`.
public struct DependencyGraph: Sendable {
    public let nodes: Set<PackageID>
    public let edges: [InternalEdge]
    /// `dependents[x]` = packages that consume `x`.
    public let dependents: [PackageID: Set<PackageID>]
    /// `dependencies[x]` = packages that `x` consumes.
    public let dependencies: [PackageID: Set<PackageID>]

    public init(nodes: Set<PackageID>, edges: [InternalEdge]) {
        self.nodes = nodes
        self.edges = edges
        var dependents: [PackageID: Set<PackageID>] = [:]
        var dependencies: [PackageID: Set<PackageID>] = [:]
        for edge in edges {
            dependents[edge.dependency, default: []].insert(edge.dependent)
            dependencies[edge.dependent, default: []].insert(edge.dependency)
        }
        self.dependents = dependents
        self.dependencies = dependencies
    }

    public func directDependents(of id: PackageID) -> Set<PackageID> {
        dependents[id] ?? []
    }

    public func directDependencies(of id: PackageID) -> Set<PackageID> {
        dependencies[id] ?? []
    }

    /// The internal edges declared *by* `id` (i.e. where `id` is the dependent).
    public func incomingEdges(to id: PackageID) -> [InternalEdge] {
        edges.filter { $0.dependent == id }
    }
}
