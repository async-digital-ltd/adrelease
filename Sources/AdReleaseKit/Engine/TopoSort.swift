/// Kahn topological sort over the subgraph induced on a set of packages (dependencies before
/// dependents). The zero-in-degree frontier is kept sorted and drained smallest-id-first, so the
/// output is deterministic and the plan is stable across runs.
public enum TopoSort {
    public static func sort(_ affected: Set<PackageID>, in graph: DependencyGraph) throws -> [PackageID] {
        // In-degree counts only edges whose both ends are in `affected`.
        var indegree: [PackageID: Int] = [:]
        for id in affected { indegree[id] = 0 }
        for id in affected {
            for dependency in graph.directDependencies(of: id) where affected.contains(dependency) {
                indegree[id, default: 0] += 1
            }
        }

        var ready = affected.filter { indegree[$0] == 0 }.sorted()
        var ordered: [PackageID] = []
        ordered.reserveCapacity(affected.count)

        while !ready.isEmpty {
            let node = ready.removeFirst()
            ordered.append(node)
            for dependent in graph.directDependents(of: node).sorted() where affected.contains(dependent) {
                indegree[dependent]! -= 1
                if indegree[dependent] == 0 {
                    insertSorted(dependent, into: &ready)
                }
            }
        }

        guard ordered.count == affected.count else {
            throw AdReleaseError.cycleDetected(remaining: affected.subtracting(ordered).sorted())
        }
        return ordered
    }

    private static func insertSorted(_ id: PackageID, into array: inout [PackageID]) {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) / 2
            if array[mid] < id { low = mid + 1 } else { high = mid }
        }
        array.insert(id, at: low)
    }
}
