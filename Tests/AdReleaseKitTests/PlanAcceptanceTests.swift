import AdReleaseKit
import Foundation
import Testing

@Suite("Plan acceptance")
struct PlanAcceptanceTests {
    @Test("plan --seed telemetry-kit yields the verified affected set in valid, stable topo order")
    func telemetrySeedMatchesAcceptance() throws {
        let provider = RecordingManifestProvider(VerifiedGraphFixture.inMemoryProvider())
        let plan = try Planner.plan(seeds: ["telemetry-kit"], using: provider)

        #expect(
            Set(plan.affectedIDs)
                == Set<PackageID>(["telemetry-kit", "network-kit", "account-kit", "profile-kit"]))
        assertValidTopologicalOrder(plan)
        // Pinned stable sequence (the deterministic tie-break picks account-kit before profile-kit).
        #expect(plan.affectedIDs == ["telemetry-kit", "network-kit", "account-kit", "profile-kit"])

        // Read-only & complete: only reads happened (no write API exists) and the whole universe was read.
        #expect(provider.managedCallCount >= 1)
        #expect(Set(provider.manifestRequests) == Set(VerifiedGraphFixture.packageIDs))
        #expect(!plan.hasStructuralBlocker)
        #expect(plan.schemaVersion == 1)
    }

    @Test("Phase 1 never emits manifestFloorBump (it needs a version decision)")
    func phaseOnePropagationTypesAreBounded() throws {
        let provider = VerifiedGraphFixture.inMemoryProvider()
        for seed in VerifiedGraphFixture.packageIDs {
            let plan = try Planner.plan(seeds: [seed], using: provider)
            for node in plan.nodes {
                #expect(node.propagation != .manifestFloorBump)
                #expect(
                    [.sourceRelease, .caretBump, .structuralRewriteRequired].contains(node.propagation))
            }
        }
    }

    @Test("An unknown seed throws rather than planning")
    func unknownSeedThrows() {
        let provider = VerifiedGraphFixture.inMemoryProvider()
        #expect(throws: AdReleaseError.self) {
            try Planner.plan(seeds: ["not-a-package"], using: provider)
        }
    }

    @Test("A single manifest failure aborts planning — no partial plan")
    func manifestFailureAbortsPlan() {
        let provider = VerifiedGraphFixture.inMemoryProvider(failing: ["profile-kit"])
        #expect(throws: AdReleaseError.self) {
            try Planner.plan(seeds: ["telemetry-kit"], using: provider)
        }
    }

    @Test("Plan round-trips through Codable unchanged")
    func planCodableRoundTrip() throws {
        let provider = VerifiedGraphFixture.inMemoryProvider()
        let plan = try Planner.plan(seeds: ["telemetry-kit"], using: provider)
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(ReleasePlan.self, from: data)
        #expect(decoded.affectedIDs == plan.affectedIDs)
        #expect(decoded.generatedFromManifestDigest == plan.generatedFromManifestDigest)
    }
}
