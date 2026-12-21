import AdReleaseKit
import AdReleaseLive
import Testing

private func v(_ string: String) -> VersionFloor { VersionFloor(string)! }

private struct FixedBaseline: BaselineTagSource {
    let tags: [PackageID: VersionFloor]
    /// These fakes stand in for bare-tagged packages, where the ref name and the rendered version are
    /// the same string. The `v`-prefixed case, where they differ, is covered by `BaselineTagPrefixTests`
    /// against a real repository — an in-memory fake cannot observe whether a ref resolves.
    func latestTag(for package: PackageID) throws -> BaselineTag? {
        tags[package].map { BaselineTag(version: $0, name: $0.description) }
    }
}

private struct FixedInput: SemverInputProvider {
    func input(for seed: PackageID, baselineTag: String) throws -> SemverDecisionInput {
        SemverDecisionInput(
            package: seed, baselineTag: baselineTag, sourceDiff: "", diffWasTruncated: false,
            apiBreakage: APIBreakageReport(
                hasBreakingChanges: false, breakages: [], baselineTag: baselineTag, wasInconclusive: false))
    }
}

private struct ScriptedDecider: SemverDecider {
    let level: SemverLevel
    func decide(_ input: SemverDecisionInput) throws -> SemverDecision {
        SemverDecision(
            level: level, changelog: "", rationale: "", deterministicFloor: .patch, modelProposedLevel: level)
    }
}

private func seed(_ id: PackageID) -> PlanNode {
    PlanNode(
        id: id, classification: .sourceChangedSeed, propagation: .sourceRelease,
        order: 0, upstreamSeeds: [], incomingInternalEdges: [])
}

private func dependent(_ id: PackageID) -> PlanNode {
    PlanNode(
        id: id, classification: .dependentOnly, propagation: .caretBump,
        order: 1, upstreamSeeds: [], incomingInternalEdges: [])
}

private func planner(
    tags: [PackageID: VersionFloor],
    level: SemverLevel,
    dependentBumpLevel: SemverLevel = .patch
) -> LiveVersionPlanner {
    LiveVersionPlanner(
        baselineSource: FixedBaseline(tags: tags), inputProvider: FixedInput(),
        decider: ScriptedDecider(level: level), dependentBumpLevel: dependentBumpLevel)
}

@Suite("Live version planner")
struct LiveVersionPlannerTests {
    @Test("A seed is its baseline bumped by the semver decision's level")
    func seedBumpsByDecision() async throws {
        let version = try await planner(tags: ["text-kit": v("2.1.0")], level: .minor)
            .version(for: seed("text-kit"), releasedUpstreams: [:])
        #expect(version == v("2.2.0"))
    }

    @Test("A seed with a major decision bumps the major component")
    func seedMajor() async throws {
        let version = try await planner(tags: ["text-kit": v("2.1.0")], level: .major)
            .version(for: seed("text-kit"), releasedUpstreams: [:])
        #expect(version == v("3.0.0"))
    }

    @Test("A seed never tagged is a first release")
    func seedFirstRelease() async throws {
        let plan = LiveVersionPlanner(
            baselineSource: FixedBaseline(tags: [:]), inputProvider: FixedInput(),
            decider: ScriptedDecider(level: .minor), firstReleaseVersion: v("1.0.0"))
        #expect(try await plan.version(for: seed("new"), releasedUpstreams: [:]) == v("1.0.0"))
    }

    @Test("A dependent bumps its OWN baseline by the engine default (patch), ignoring the seed decider")
    func dependentPatch() async throws {
        let version = try await planner(tags: ["data-kit": v("2.1.1")], level: .major)
            .version(for: dependent("data-kit"), releasedUpstreams: ["text-kit": v("2.2.0")])
        #expect(version == v("2.1.2"))
    }

    @Test("A dependent never tagged is a first release")
    func dependentFirstRelease() async throws {
        let plan = LiveVersionPlanner(
            baselineSource: FixedBaseline(tags: [:]), inputProvider: FixedInput(),
            decider: ScriptedDecider(level: .patch), firstReleaseVersion: v("1.0.0"))
        #expect(try await plan.version(for: dependent("new"), releasedUpstreams: [:]) == v("1.0.0"))
    }
}
