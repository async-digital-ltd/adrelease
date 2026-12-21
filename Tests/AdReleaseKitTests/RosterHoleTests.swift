import AdReleaseKit
import Foundation
import Testing

/// Cover for holes in the package list. Edges are classified as internal by URL **owner**, but the graph's
/// node set is the roster, so the two can disagree. When they did, `AffectedSet.reachable` walked
/// nodes only and everything transitively downstream of the unlisted package vanished from the
/// plan, which still printed its all-clear footer and exited 0.
///
/// The roster is hand-maintained and moves often, so this is a live hazard rather than a
/// theoretical one.
@Suite("Roster holes")
struct RosterHoleTests {
    private static func manifest(_ name: String, _ dependencies: [String]) -> String {
        """
        {"name":"\(name)","dependencies":[\(dependencies.joined(separator: ","))]}
        """
    }

    /// A caret edge on an internal-owner URL.
    private static func internalEdge(_ identity: String) -> String {
        let location = #"{"remote":[{"urlString":"git@github.com:example-org/\#(identity).git"}]}"#
        let requirement = #"{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]}"#
        return #"{"sourceControl":[{"identity":"\#(identity)","location":\#(location),"requirement":\#(requirement)}]}"#
    }

    /// A caret edge on a third-party URL, which must never be mistaken for a roster hole.
    private static func externalEdge(_ identity: String) -> String {
        let location = #"{"remote":[{"urlString":"https://github.com/pointfreeco/\#(identity)"}]}"#
        let requirement = #"{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]}"#
        return #"{"sourceControl":[{"identity":"\#(identity)","location":\#(location),"requirement":\#(requirement)}]}"#
    }

    /// A scratch fleet: top -> mid -> leaf, and side -> {leaf, mid}.
    private static func provider(roster: [PackageID]) -> InMemoryManifestProvider {
        InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1,
                internalOwners: ["example-org"],
                packageIDs: roster),
            manifestsJSON: [
                "leaf": manifest("leaf", []),
                "mid": manifest("mid", [internalEdge("leaf")]),
                "top": manifest("top", [internalEdge("mid")]),
                "side": manifest("side", [internalEdge("leaf"), internalEdge("mid")])
            ])
    }

    /// The control, and the exact plan expected before `mid` is removed.
    @Test("A complete roster plans the whole affected set")
    func completeRosterPlansEverything() throws {
        let plan = try Planner.plan(
            seeds: ["leaf"], using: Self.provider(roster: ["leaf", "mid", "top", "side"]))

        #expect(Set(plan.affectedIDs) == Set<PackageID>(["leaf", "mid", "top", "side"]))
    }

    /// Removing only `mid` used to drop `top` from the plan and still report no blockers. Planning
    /// must now refuse instead: a truncated affected set that calls itself complete is worse than
    /// no plan, because it is the operator's only control before tags are pushed.
    @Test("A package missing from the roster aborts planning instead of truncating it")
    func rosterHoleAbortsPlanning() throws {
        let provider = Self.provider(roster: ["leaf", "top", "side"])

        var thrown: AdReleaseError?
        do {
            _ = try Planner.plan(seeds: ["leaf"], using: provider)
        } catch let error as AdReleaseError {
            thrown = error
        }

        let error = try #require(thrown, "planning succeeded despite a roster hole")
        guard case let .offRosterDependencies(edges) = error else {
            Issue.record("expected offRosterDependencies, got \(error)")
            return
        }
        // Names the missing package and every managed dependent of it, so the operator can fix the
        // roster without re-deriving the graph by hand.
        #expect(edges.allSatisfy { $0.dependency == "mid" })
        #expect(Set(edges.map(\.dependent)) == Set<PackageID>(["top", "side"]))
        #expect(error.description.contains("mid"))
    }

    /// Without this, "throw whenever a dependency is not a node" would fire on every third-party
    /// dependency in the fleet and make the tool unusable.
    @Test("A third-party dependency is not a roster hole")
    func externalDependencyIsNotAHole() throws {
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1,
                internalOwners: ["example-org"],
                packageIDs: ["leaf", "mid"]),
            manifestsJSON: [
                "leaf": Self.manifest("leaf", [Self.externalEdge("swift-nonempty")]),
                "mid": Self.manifest(
                    "mid", [Self.internalEdge("leaf"), Self.externalEdge("swift-dependencies")])
            ])

        let plan = try Planner.plan(seeds: ["leaf"], using: provider)

        #expect(Set(plan.affectedIDs) == Set<PackageID>(["leaf", "mid"]))
    }

    /// The fixture graph must not itself be holed, so this fails loudly if an edit to it lands that
    /// the engine cannot plan against.
    @Test("The fixture roster plans its own graph without holes")
    func shippedRosterHasNoHoles() throws {
        let plan = try Planner.plan(
            seeds: ["telemetry-kit"], using: VerifiedGraphFixture.inMemoryProvider())

        #expect(!plan.affectedIDs.isEmpty)
    }
}
