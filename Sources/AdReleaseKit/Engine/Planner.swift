/// Phase 1: produce the read-only, approve-able `ReleasePlan` for one or more seeds.
///
/// Pure orchestration over the provider — builds the graph, computes the affected set, orders it,
/// and classifies each node. Emits no mutations and runs no subprocess; all I/O is the provider's.
public enum Planner {
    public static func plan(seeds requestedSeeds: [PackageID], using provider: any ManifestProvider) throws
        -> ReleasePlan {
        let managed = try provider.managedPackages()
        let graph = try GraphBuilder.build(from: provider, managed: managed)
        let seeds = Array(Set(requestedSeeds)).sorted()

        for seed in seeds where !graph.nodes.contains(seed) {
            throw AdReleaseError.unknownSeed(seed, known: graph.nodes.sorted())
        }

        // Per-seed reachability (used both for the union affected set and per-node `upstreamSeeds`).
        var reachableBySeed: [PackageID: Set<PackageID>] = [:]
        for seed in seeds {
            reachableBySeed[seed] = AffectedSet.reachable(from: [seed], in: graph)
        }
        let affected = seeds.reduce(into: Set<PackageID>()) { result, seed in
            result.formUnion(reachableBySeed[seed] ?? [])
        }

        let order = try TopoSort.sort(affected, in: graph)
        let seedSet = Set(seeds)

        let nodes = try order.enumerated().map { index, id -> PlanNode in
            let isSeed = seedSet.contains(id)
            let classification: Classification = isSeed ? .sourceChangedSeed : .dependentOnly

            // Incoming edges from upstreams that are themselves releasing (i.e. in the affected set).
            let incoming =
                graph.incomingEdges(to: id)
                .filter { affected.contains($0.dependency) }
                .sorted { $0.dependency < $1.dependency }

            var propagation = propagationType(isSeed: isSeed, incoming: incoming)
            let upstreamSeeds = seeds.filter { reachableBySeed[$0]?.contains(id) ?? false }
            var summaries = incoming.map {
                PlanNode.EdgeSummary(dependency: $0.dependency, requirement: $0.requirement)
            }

            // Every incoming edge here is numerically a `from:` caret, but `dump-package` reports
            // only the resolved requirement and discards the declaration's shape — an explicit
            // `.upToNextMajor(from:)` spelling dumps identically to `from:` sugar, yet
            // `ManifestFloorRewrite` only edits the sugar form. Validate the declaration text now,
            // before any tag is public, rather than let the cascade discover it mid-execution.
            // Seeds also propagate incoming edges from releasing upstreams,
            // so their declarations need the same check.
            if !incoming.isEmpty && propagation != .structuralRewriteRequired {
                summaries = try validateDeclarations(dependent: id, summaries: summaries, using: provider)
                if summaries.contains(where: { $0.unwritableDetail != nil }) {
                    propagation = .structuralRewriteRequired
                }
            }

            return PlanNode(
                id: id,
                classification: classification,
                propagation: propagation,
                order: index,
                upstreamSeeds: upstreamSeeds,
                incomingInternalEdges: summaries)
        }

        return ReleasePlan(
            seeds: seeds,
            nodes: nodes,
            generatedFromManifestDigest: Digest.canonical(of: graph),
            schemaVersion: 1)
    }

    /// Phase-1 only ever yields `sourceRelease`, `caretBump`, or `structuralRewriteRequired`.
    /// `manifestFloorBump` needs the target version (a semver decision) and is computed at propagation.
    ///
    /// A node, including a seed, is blocked when ANY incoming edge is not a `from:` caret, reading the
    /// same `isCaret` the executor guards on (`PropagationDecision.validated`) rather than
    /// restating the rule. Anything narrower makes the plan promise a cascade the executor will
    /// refuse partway through, and by then tags are public and unpullable:
    /// a real cascade once halted on an `upToNextMinor` edge with two tags already pushed.
    /// `localPath` is covered by the same predicate, since it is not a caret.
    private static func propagationType(isSeed: Bool, incoming: [InternalEdge]) -> PropagationType {
        let hasUncascadableEdge = incoming.contains { !$0.requirement.isCaret }
        if hasUncascadableEdge { return .structuralRewriteRequired }
        return isSeed ? .sourceRelease : .caretBump
    }

    /// For a node whose incoming edges are all numerically carets, confirms each one is a declaration
    /// `ManifestFloorRewrite` could actually edit, marking any that is not. A local-origin edge (no
    /// resolvable remote `url:` — the `file://` scratch-chain shape) is left unmarked: the manifest-edit
    /// seam has never supported that origin either, so this check cannot judge it any more strictly
    /// than execution already does, and marking it would block a rehearsal chain `file://` support exists
    /// to make possible.
    private static func validateDeclarations(
        dependent: PackageID,
        summaries: [PlanNode.EdgeSummary],
        using provider: any ManifestProvider
    ) throws -> [PlanNode.EdgeSummary] {
        let manifest = try provider.manifest(for: dependent)
        let text = try provider.manifestText(for: dependent)
        return summaries.map { summary in
            guard let url = ManifestParser.dependencyURL(for: summary.dependency, in: manifest) else {
                return summary
            }
            do {
                _ = try ManifestFloorRewrite.locateEditableVersion(
                    in: text, dependencyURL: url, dependent: dependent, dependency: summary.dependency)
                return summary
            } catch let error as AdReleaseError {
                return summary.markingUnwritable(error.description)
            } catch {
                return summary.markingUnwritable("\(error)")
            }
        }
    }
}
