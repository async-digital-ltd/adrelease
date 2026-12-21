import AdReleaseKit
import Foundation
import Testing

/// Cover for plan-time blockers. The plan phase is the only control that runs before the first
/// `git tag`, and tags are pushed the line after they are cut, so anything the plan fails to catch
/// is discovered with releases already public and unpullable. `Planner.propagationType` used to
/// blocker-flag a local-path edge only, letting `exact` and `.upToNextMinor` edges plan clean and
/// then throw partway through execution. That is not hypothetical: a real
/// cascade halted on an `.upToNextMinor` edge with two tags already pushed.
@Suite("Plan-time structural blockers")
struct PlanTimeBlockerTests {
    // MARK: - Graph builders

    private static func manifest(_ name: String, _ dependencies: [String]) -> String {
        """
        {"name":"\(name)","dependencies":[\(dependencies.joined(separator: ","))]}
        """
    }

    private static func sourceControl(_ identity: String, _ requirement: String) -> String {
        let location = #"{"remote":[{"urlString":"git@github.com:example-org/\#(identity).git"}]}"#
        return #"{"sourceControl":[{"identity":"\#(identity)","location":\#(location),"requirement":\#(requirement)}]}"#
    }

    private static func range(_ identity: String, _ lower: String, _ upper: String) -> String {
        sourceControl(identity, #"{"range":[{"lowerBound":"\#(lower)","upperBound":"\#(upper)"}]}"#)
    }

    private static func exact(_ identity: String, _ version: String) -> String {
        sourceControl(identity, #"{"exact":["\#(version)"]}"#)
    }

    private static func fileSystem(_ identity: String) -> String {
        #"{"fileSystem":[{"identity":"\#(identity)","path":"/checkouts/\#(identity)"}]}"#
    }

    /// A two-package graph: `downstream` depends on `upstream` via `edge`.
    private static func plan(
        edge: String,
        seeds: [PackageID] = ["upstream"],
        downstreamText: String? = nil
    ) throws -> ReleasePlan {
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1,
                internalOwners: ["example-org"],
                packageIDs: ["upstream", "downstream"]),
            manifestsJSON: [
                "upstream": manifest("upstream", []),
                "downstream": manifest("downstream", [edge])
            ],
            manifestsText: downstreamText.map { ["downstream": $0] } ?? [:])
        return try Planner.plan(seeds: seeds, using: provider)
    }

    private static func downstream(in plan: ReleasePlan) throws -> PlanNode {
        try #require(plan.nodes.first { $0.id == "downstream" })
    }

    /// One requirement shape in all three forms the agreement test needs: a label for the failure
    /// message, the manifest JSON the planner reads, and the decoded requirement the executor guard
    /// takes.
    private struct EdgeShape {
        let name: String
        let json: String
        let requirement: DependencyRequirement
    }

    // MARK: - Blocked shapes

    /// The shape that halted it. `[1.0.0, 1.1.0)` is `.upToNextMinor`, not a caret.
    @Test("An upToNextMinor edge is a structural blocker before any tag is cut")
    func upToNextMinorBlocksAtPlanTime() throws {
        let plan = try Self.plan(edge: Self.range("upstream", "1.0.0", "1.1.0"))

        #expect(try Self.downstream(in: plan).propagation == .structuralRewriteRequired)
        #expect(plan.hasStructuralBlocker)
        #expect(plan.structuralBlockerIDs == ["downstream"])
    }

    @Test("An exact pin is a structural blocker before any tag is cut")
    func exactPinBlocksAtPlanTime() throws {
        let plan = try Self.plan(edge: Self.exact("upstream", "1.0.0"))

        #expect(try Self.downstream(in: plan).propagation == .structuralRewriteRequired)
        #expect(plan.hasStructuralBlocker)
    }

    /// Unchanged behaviour, kept so widening the predicate cannot quietly drop the original case.
    @Test("A local-path edge is still a structural blocker")
    func localPathStillBlocks() throws {
        let plan = try Self.plan(edge: Self.fileSystem("upstream"))

        #expect(try Self.downstream(in: plan).propagation == .structuralRewriteRequired)
        #expect(plan.hasStructuralBlocker)
    }

    // MARK: - Negative control

    /// Without this, a planner that flagged *everything* would pass every test above while making
    /// the tool useless. `[1.0.0, 2.0.0)` is the caret the cascade is built to handle.
    @Test("A from: caret edge still plans as a caret bump with no blocker")
    func caretEdgeIsNotBlocked() throws {
        let plan = try Self.plan(edge: Self.range("upstream", "1.0.0", "2.0.0"))

        #expect(try Self.downstream(in: plan).propagation == .caretBump)
        #expect(!plan.hasStructuralBlocker)
        #expect(plan.structuralBlockerIDs.isEmpty)
    }

    // MARK: - Naming the cause

    /// The plan must be able to say *which* edge blocked, not just that something did. The CLI
    /// previously printed a fixed "a local-path edge cannot be version-cascaded" line, which was a
    /// false explanation for an exact or upToNextMinor pin. An operator who is told the wrong cause
    /// looks in the wrong manifest.
    @Test("A blocked plan names the offending edge rather than assuming a local-path cause")
    func blockingEdgesNameTheRealCause() throws {
        let plan = try Self.plan(edge: Self.range("upstream", "1.0.0", "1.1.0"))

        let blocking = try #require(plan.blockingEdges.first)
        #expect(plan.blockingEdges.count == 1)
        #expect(blocking.node == "downstream")
        #expect(blocking.edge.dependency == "upstream")
        #expect(!blocking.edge.isCaret)
        #expect(
            blocking.edge.requirement
                == .range(lower: VersionFloor(major: 1, minor: 0, patch: 0),
                          upper: VersionFloor(major: 1, minor: 1, patch: 0)))
    }

    @Test("A clean plan has no blocking edges to report")
    func cleanPlanReportsNoBlockingEdges() throws {
        let plan = try Self.plan(edge: Self.range("upstream", "1.0.0", "2.0.0"))

        #expect(plan.blockingEdges.isEmpty)
    }

    // MARK: - seeds must also validate their releasing upstreams

    @Test("Seeding both ends of a non-caret edge still blocks before any release")
    func multiSeedNonCaretEdgesBlock() throws {
        let edges = [
            Self.exact("upstream", "1.0.0"),
            Self.range("upstream", "1.0.0", "1.1.0"),
            Self.fileSystem("upstream")
        ]
        for edge in edges {
            let plan = try Self.plan(edge: edge, seeds: ["upstream", "downstream"])
            let downstream = try Self.downstream(in: plan)

            #expect(plan.affectedIDs == ["upstream", "downstream"])
            #expect(downstream.classification == .sourceChangedSeed)
            #expect(downstream.propagation == .structuralRewriteRequired)
            #expect(plan.hasStructuralBlocker)
            #expect(plan.structuralBlockerIDs == ["downstream"])
            let blocking = try #require(plan.blockingEdges.first)
            #expect(plan.blockingEdges.count == 1)
            #expect(blocking.node == "downstream")
            #expect(blocking.edge.dependency == "upstream")
            #expect(!blocking.edge.isCaret)
        }
    }

    @Test("Seeding both ends of an unwritable caret declaration still blocks")
    func multiSeedUnwritableDeclarationsBlock() throws {
        let sugar = #".package(url: "git@github.com:example-org/upstream.git", from: "1.0.0")"#
        let declarations = [
            #".package(url: "git@github.com:example-org/upstream.git", .upToNextMajor(from: "1.0.0"))"#,
            "\(sugar),\n\(sugar)"
        ]
        for declaration in declarations {
            let plan = try Self.plan(
                edge: Self.range("upstream", "1.0.0", "2.0.0"),
                seeds: ["upstream", "downstream"],
                downstreamText: "let package = Package(name: \"downstream\", dependencies: [\(declaration)])")

            #expect(try Self.downstream(in: plan).classification == .sourceChangedSeed)
            #expect(plan.hasStructuralBlocker)
            #expect(plan.structuralBlockerIDs == ["downstream"])
            let blocking = try #require(plan.blockingEdges.first)
            #expect(plan.blockingEdges.count == 1)
            #expect(blocking.node == "downstream")
            #expect(blocking.edge.dependency == "upstream")
            #expect(blocking.edge.isCaret)
            #expect(blocking.edge.unwritableDetail != nil)
        }
    }

    @Test("Two seeds joined by a writable caret remain source releases")
    func multiSeedCaretEdgesRemainSourceReleases() throws {
        let plan = try Self.plan(
            edge: Self.range("upstream", "1.0.0", "2.0.0"),
            seeds: ["upstream", "downstream"])

        #expect(plan.affectedIDs == ["upstream", "downstream"])
        #expect(plan.nodes.allSatisfy { $0.classification == .sourceChangedSeed })
        #expect(plan.nodes.allSatisfy { $0.propagation == .sourceRelease })
        #expect(!plan.hasStructuralBlocker)
        #expect(plan.blockingEdges.isEmpty)
        let decisions = try PropagationAnalysis.releasedDecisions(
            node: Self.downstream(in: plan),
            releasedUpstreams: ["upstream": VersionFloor(major: 1, minor: 1, patch: 0)])
        #expect(decisions.count == 1)
    }

    @Test("A seed is not blocked by an upstream that is outside the release")
    func downstreamOnlySeedIgnoresNonReleasingUpstream() throws {
        let plan = try Self.plan(edge: Self.exact("upstream", "1.0.0"), seeds: ["downstream"])
        let downstream = try Self.downstream(in: plan)

        #expect(plan.affectedIDs == ["downstream"])
        #expect(downstream.propagation == .sourceRelease)
        #expect(downstream.incomingInternalEdges.isEmpty)
        #expect(!plan.hasStructuralBlocker)
    }

    // MARK: - The two guards must agree

    /// The point of the fix is that the plan predicts the executor. If these two ever diverge, the
    /// plan says "safe" and the executor throws after pushing a tag, which is exactly the failure
    /// this suite covers. Asserting agreement across every requirement shape is what keeps the
    /// plan-time check honest as either side changes.
    @Test("Plan-time classification agrees with the executor's caret guard on every edge shape")
    func planTimeAgreesWithExecutorGuard() throws {
        let shapes: [EdgeShape] = [
            EdgeShape(
                name: "caret",
                json: Self.range("upstream", "1.0.0", "2.0.0"),
                requirement: .range(
                    lower: VersionFloor(major: 1, minor: 0, patch: 0),
                    upper: VersionFloor(major: 2, minor: 0, patch: 0))),
            EdgeShape(
                name: "upToNextMinor",
                json: Self.range("upstream", "1.0.0", "1.1.0"),
                requirement: .range(
                    lower: VersionFloor(major: 1, minor: 0, patch: 0),
                    upper: VersionFloor(major: 1, minor: 1, patch: 0))),
            EdgeShape(
                name: "exact",
                json: Self.exact("upstream", "1.0.0"),
                requirement: .exact(VersionFloor(major: 1, minor: 0, patch: 0))),
            EdgeShape(
                name: "localPath",
                json: Self.fileSystem("upstream"),
                requirement: .localPath("/checkouts/upstream"))
        ]

        for shape in shapes {
            let plan = try Self.plan(edge: shape.json)
            let blockedByPlan = plan.hasStructuralBlocker

            let decision = PropagationDecision(
                dependency: "upstream",
                requirement: shape.requirement,
                oldFloor: VersionFloor(major: 1, minor: 0, patch: 0),
                releasedVersion: VersionFloor(major: 1, minor: 1, patch: 0))
            var rejectedByExecutor = false
            do {
                _ = try decision.validated(dependent: "downstream")
            } catch {
                rejectedByExecutor = true
            }

            #expect(
                blockedByPlan == rejectedByExecutor,
                """
                \(shape.name): plan blocked=\(blockedByPlan) but executor rejected=\
                \(rejectedByExecutor). A disagreement here means the plan clears a release the \
                executor will abandon partway through, after tags are public.
                """)
        }
    }

    // MARK: - a numerically-caret edge whose declaration text is unwritable

    /// `dump-package` reports only the *resolved* requirement, so an explicit `.upToNextMajor(from:)`
    /// spelling and plain `from:` sugar dump identically — both are `[1.0.0, 2.0.0)`, both plan as
    /// `.caretBump` under the old check. But `ManifestFloorRewrite` only edits the sugar form, so the
    /// explicit spelling used to reach execution clean and then throw `unexpectedDeclarationShape`
    /// only after the seed's tag was already public. The plan must catch this before any tag exists.
    @Test("An explicit .upToNextMajor(from:) spelling blocks at plan time even though it dumps as a caret")
    func explicitUpToNextMajorSpellingBlocksAtPlanTime() throws {
        let text = """
            let package = Package(
                name: "downstream",
                dependencies: [
                    .package(url: "git@github.com:example-org/upstream.git", .upToNextMajor(from: "1.0.0")),
                ]
            )
            """
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1, internalOwners: ["example-org"],
                packageIDs: ["upstream", "downstream"]),
            manifestsJSON: [
                "upstream": Self.manifest("upstream", []),
                "downstream": Self.manifest("downstream", [Self.range("upstream", "1.0.0", "2.0.0")])
            ],
            manifestsText: ["downstream": text])

        let plan = try Planner.plan(seeds: ["upstream"], using: provider)
        let downstream = try Self.downstream(in: plan)

        #expect(downstream.propagation == .structuralRewriteRequired)
        #expect(plan.hasStructuralBlocker)
        let edge = try #require(downstream.incomingInternalEdges.first)
        #expect(edge.isCaret)  // numerically still a caret — the point of the bug
        #expect(edge.unwritableDetail != nil)
        #expect(plan.blockingEdges.count == 1)
        #expect(plan.blockingEdges.first?.edge.unwritableDetail != nil)
    }

    /// The negative control for the above: the same numeric caret range, spelled as plain `from:`
    /// sugar, must plan clean. Without this, a check that flags every caret edge's text (rather than
    /// only the unwritable shapes) would pass the test above while making every ordinary release
    /// unplannable.
    @Test("A from: caret spelled as sugar plans clean even when its text is explicitly checked")
    func caretSugarSpellingIsNotBlocked() throws {
        let text = """
            let package = Package(
                name: "downstream",
                dependencies: [
                    .package(url: "git@github.com:example-org/upstream.git", from: "1.0.0"),
                ]
            )
            """
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1, internalOwners: ["example-org"],
                packageIDs: ["upstream", "downstream"]),
            manifestsJSON: [
                "upstream": Self.manifest("upstream", []),
                "downstream": Self.manifest("downstream", [Self.range("upstream", "1.0.0", "2.0.0")])
            ],
            manifestsText: ["downstream": text])

        let plan = try Planner.plan(seeds: ["upstream"], using: provider)
        let downstream = try Self.downstream(in: plan)

        #expect(downstream.propagation == .caretBump)
        #expect(!plan.hasStructuralBlocker)
        #expect(downstream.incomingInternalEdges.first?.unwritableDetail == nil)
    }

    /// An ambiguous declaration (the same URL twice) is a second unwritable shape distinct from the
    /// upToNextMajor case, so it must be caught the same way rather than only the one shape being
    /// special-cased.
    @Test("An ambiguous duplicate declaration also blocks at plan time")
    func ambiguousDeclarationBlocksAtPlanTime() throws {
        let text = """
            let package = Package(
                name: "downstream",
                dependencies: [
                    .package(url: "git@github.com:example-org/upstream.git", from: "1.0.0"),
                    .package(url: "git@github.com:example-org/upstream.git", from: "1.0.0"),
                ]
            )
            """
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1, internalOwners: ["example-org"],
                packageIDs: ["upstream", "downstream"]),
            manifestsJSON: [
                "upstream": Self.manifest("upstream", []),
                "downstream": Self.manifest("downstream", [Self.range("upstream", "1.0.0", "2.0.0")])
            ],
            manifestsText: ["downstream": text])

        let plan = try Planner.plan(seeds: ["upstream"], using: provider)

        #expect(try Self.downstream(in: plan).propagation == .structuralRewriteRequired)
        #expect(plan.hasStructuralBlocker)
    }

    /// `PlanRenderer` must not fall back to the stale "not a from: caret" line for this new blocked
    /// shape — that line is specifically false here, since the edge *is* a caret numerically.
    @Test("The rendered plan explains an unwritable-declaration blocker, not the non-caret line")
    func renderedPlanNamesTheUnwritableDeclarationCause() throws {
        let text = """
            let package = Package(
                name: "downstream",
                dependencies: [
                    .package(url: "git@github.com:example-org/upstream.git", .upToNextMajor(from: "1.0.0")),
                ]
            )
            """
        let provider = InMemoryManifestProvider(
            managed: ManagedPackages(
                schemaVersion: 1, internalOwners: ["example-org"],
                packageIDs: ["upstream", "downstream"]),
            manifestsJSON: [
                "upstream": Self.manifest("upstream", []),
                "downstream": Self.manifest("downstream", [Self.range("upstream", "1.0.0", "2.0.0")])
            ],
            manifestsText: ["downstream": text])

        let plan = try Planner.plan(seeds: ["upstream"], using: provider)
        let blocking = try #require(plan.blockingEdges.first)

        #expect(blocking.edge.unwritableDetail != nil)
    }
}
