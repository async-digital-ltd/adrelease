/// Builds the internal DAG from a provider. Reads *every* managed package's manifest — the full
/// universe is required to invert edges and prove islands. Any provider failure propagates: a
/// missing manifest could hide an edge, so the build aborts rather than emit a partial graph.
public enum GraphBuilder {
    public static func build(
        from provider: any ManifestProvider,
        managed: ManagedPackages
    ) throws -> DependencyGraph {
        let internalIDs = Set(managed.packageIDs)
        var edges: [InternalEdge] = []
        var seen: [EdgeKey: DependencyRequirement] = [:]
        // Edges whose dependency is internal by URL owner but absent from the roster. The parser
        // classifies internal-ness by owner while the node set is the roster, so these two can
        // disagree; when they do, `AffectedSet.reachable` walks nodes only and everything
        // transitively downstream of the missing package disappears from the plan with no warning.
        var offRoster: Set<OffRosterEdge> = []

        for id in managed.packageIDs {
            let manifest = try provider.manifest(for: id)
            let parsed = try ManifestParser.internalEdges(
                in: manifest,
                consumedBy: id,
                internalIDs: internalIDs,
                internalOwners: managed.internalOwners)
            for edge in parsed {
                guard internalIDs.contains(edge.dependency) else {
                    offRoster.insert(
                        OffRosterEdge(dependency: edge.dependency, dependent: edge.dependent))
                    continue
                }
                let key = EdgeKey(dependency: edge.dependency, dependent: edge.dependent)
                if let existing = seen[key] {
                    // Identical duplicates are harmless; a conflicting requirement is an error.
                    if existing != edge.requirement {
                        throw AdReleaseError.conflictingRequirement(
                            dependency: edge.dependency, dependent: edge.dependent)
                    }
                    continue
                }
                seen[key] = edge.requirement
                edges.append(edge)
            }
        }
        // Fail rather than plan around the hole. The roster is hand-maintained and moves often, and
        // the plan is the operator's only control before tags are pushed, so a quietly truncated
        // affected set is the one outcome that must not be reachable.
        guard offRoster.isEmpty else {
            throw AdReleaseError.offRosterDependencies(offRoster.sorted())
        }
        return DependencyGraph(nodes: internalIDs, edges: edges)
    }

    private struct EdgeKey: Hashable {
        let dependency: PackageID
        let dependent: PackageID
    }
}
