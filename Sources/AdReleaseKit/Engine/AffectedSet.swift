/// Computes the affected set: the seeds plus every package transitively *downstream* of them
/// (i.e. that would need to re-propagate). This is a breadth-first reverse-reachability walk over
/// the forward `dependents` adjacency.
public enum AffectedSet {
    public static func reachable(from seeds: [PackageID], in graph: DependencyGraph) -> Set<PackageID> {
        var visited = Set(seeds)
        var queue = Array(seeds)
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            for dependent in graph.directDependents(of: node).sorted() where !visited.contains(dependent) {
                visited.insert(dependent)
                queue.append(dependent)
            }
        }
        return visited
    }
}
