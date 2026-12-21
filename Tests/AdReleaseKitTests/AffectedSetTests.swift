import AdReleaseKit
import Testing

@Suite("Affected set")
struct AffectedSetTests {
    @Test("Seed network-kit does not pull in its upstream telemetry-kit (cascade is downstream-only)")
    func downstreamOnly() throws {
        let plan = try Planner.plan(seeds: ["network-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        #expect(Set(plan.affectedIDs) == Set<PackageID>(["network-kit", "account-kit", "profile-kit"]))
        #expect(!plan.affectedIDs.contains("telemetry-kit"))
    }

    @Test("Chain 4 is reachable only from its own seed")
    func separateChain() throws {
        let plan = try Planner.plan(seeds: ["media-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        #expect(Set(plan.affectedIDs) == Set<PackageID>(["media-kit", "wallet-kit"]))
    }

    @Test("Multiple seeds union their cascades into one valid topo order")
    func multiSeedUnion() throws {
        let plan = try Planner.plan(
            seeds: ["telemetry-kit", "text-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        #expect(
            Set(plan.affectedIDs)
                == Set<PackageID>([
                    "telemetry-kit", "network-kit", "account-kit", "profile-kit", "text-kit", "data-kit"
                ]))
        assertValidTopologicalOrder(plan)
    }
}
