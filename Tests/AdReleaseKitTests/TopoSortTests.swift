import AdReleaseKit
import Testing

@Suite("Topological sort")
struct TopoSortTests {
    @Test("Output is deterministic across repeated sorts")
    func deterministic() throws {
        let provider = VerifiedGraphFixture.inMemoryProvider()
        let first = try Planner.plan(seeds: ["telemetry-kit"], using: provider).affectedIDs
        let second = try Planner.plan(seeds: ["telemetry-kit"], using: provider).affectedIDs
        #expect(first == second)
    }

    @Test("Independent roots are emitted in lexicographic id order")
    func tieBreakIsLexicographic() throws {
        let nodes: Set<PackageID> = ["zebra", "alpha", "mango"]
        let graph = DependencyGraph(nodes: nodes, edges: [])
        let order = try TopoSort.sort(nodes, in: graph)
        #expect(order == ["alpha", "mango", "zebra"])
    }

    @Test("A cycle is reported, not silently truncated")
    func cycleDetected() {
        let nodes: Set<PackageID> = ["a", "b"]
        let one = VersionFloor(major: 1, minor: 0, patch: 0)
        let edges = [
            InternalEdge(dependency: "a", dependent: "b", requirement: .exact(one)),
            InternalEdge(dependency: "b", dependent: "a", requirement: .exact(one))
        ]
        let graph = DependencyGraph(nodes: nodes, edges: edges)
        #expect(throws: AdReleaseError.self) {
            try TopoSort.sort(nodes, in: graph)
        }
    }
}
