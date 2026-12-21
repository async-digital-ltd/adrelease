import AdReleaseKit
import Testing

@Suite("Islands")
struct IslandTests {
    @Test(
        "Each island has no internal dependents and cascades only to itself",
        arguments: VerifiedGraphFixture.islands)
    func islandHasNoCascade(_ island: PackageID) throws {
        let plan = try Planner.plan(seeds: [island], using: VerifiedGraphFixture.inMemoryProvider())
        #expect(plan.affectedIDs == [island])
        #expect(!plan.hasStructuralBlocker)
    }
}
