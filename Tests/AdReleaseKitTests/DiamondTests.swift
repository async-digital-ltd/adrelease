import AdReleaseKit
import Testing

@Suite("Diamond ordering")
struct DiamondTests {
    @Test("account-kit orders strictly after BOTH network-kit and telemetry-kit")
    func diamondOrder() throws {
        let plan = try Planner.plan(
            seeds: ["telemetry-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        let position = Dictionary(uniqueKeysWithValues: plan.nodes.map { ($0.id, $0.order) })
        let account = try #require(position["account-kit"])
        let networkKit = try #require(position["network-kit"])
        let telemetry = try #require(position["telemetry-kit"])
        #expect(account > networkKit)
        #expect(account > telemetry)
    }

    @Test("The diamond's two direct edges are both retained on account-kit")
    func diamondEdgesNotCollapsed() throws {
        let plan = try Planner.plan(
            seeds: ["telemetry-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        let account = try #require(plan.nodes.first { $0.id == "account-kit" })
        let dependencies = Set(account.incomingInternalEdges.map(\.dependency))
        #expect(dependencies == Set<PackageID>(["network-kit", "telemetry-kit"]))
    }
}
