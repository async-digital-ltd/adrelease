import AdReleaseKit
import Foundation
import Testing

@Suite("Semver floor")
struct SemverFloorTests {
    private func input(breaking: Bool, inconclusive: Bool = false) -> SemverDecisionInput {
        SemverDecisionInput(
            package: "telemetry-kit",
            baselineTag: "1.0.0",
            sourceDiff: "diff",
            diffWasTruncated: false,
            apiBreakage: APIBreakageReport(
                hasBreakingChanges: breaking,
                breakages: breaking ? ["API breakage: func foo() has been removed"] : [],
                baselineTag: "1.0.0",
                wasInconclusive: inconclusive))
    }

    private func verdict(_ level: SemverLevel) -> SemverModelVerdict {
        SemverModelVerdict(proposedLevel: level, changelog: "c", rationale: "r")
    }

    @Test(
        "Acceptance: a reported API break forces major regardless of the model vote",
        arguments: [SemverLevel.patch, .minor, .major])
    func breakForcesMajor(_ modelVote: SemverLevel) {
        let decision = SemverFloor.compose(verdict: verdict(modelVote), input: input(breaking: true))
        #expect(decision.level == .major)
        #expect(decision.deterministicFloor == .major)
    }

    @Test("On a clean run the model decides patch vs minor and may raise to major")
    func cleanRunModelDecides() {
        #expect(SemverFloor.compose(verdict: verdict(.patch), input: input(breaking: false)).level == .patch)
        #expect(SemverFloor.compose(verdict: verdict(.minor), input: input(breaking: false)).level == .minor)
        #expect(SemverFloor.compose(verdict: verdict(.major), input: input(breaking: false)).level == .major)
    }

    @Test("levelWasForcedByAPIBreakage is true only when the floor overrode a lower model vote")
    func forcedFlag() {
        func forced(_ vote: SemverLevel, breaking: Bool) -> Bool {
            SemverFloor.compose(verdict: verdict(vote), input: input(breaking: breaking)).levelWasForcedByAPIBreakage
        }
        #expect(forced(.patch, breaking: true))
        #expect(forced(.minor, breaking: true))
        #expect(!forced(.major, breaking: true))
        #expect(!forced(.patch, breaking: false))
    }

    @Test("SemverLevel orders patch < minor < major")
    func levelOrdering() {
        #expect(SemverLevel.patch < .minor)
        #expect(SemverLevel.minor < .major)
        #expect(max(SemverLevel.patch, .major) == .major)
    }

    @Test("SemverDecision round-trips, preserving modelProposedLevel in both .some and nil states")
    func decisionCodable() throws {
        let modelOrigin = SemverFloor.compose(verdict: verdict(.minor), input: input(breaking: false))
        let fallbackOrigin = try FallbackSemverDecider(autoPatchOnCleanRun: true).decide(input(breaking: false))
        #expect(modelOrigin.modelProposedLevel == .minor)
        #expect(fallbackOrigin.modelProposedLevel == nil)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for decision in [modelOrigin, fallbackOrigin] {
            let decoded = try decoder.decode(SemverDecision.self, from: encoder.encode(decision))
            #expect(decoded == decision)
            #expect(decoded.modelProposedLevel == decision.modelProposedLevel)
        }
    }

    @Suite("Fallback decider")
    struct FallbackTests {
        private func input(breaking: Bool, inconclusive: Bool = false) -> SemverDecisionInput {
            SemverDecisionInput(
                package: "telemetry-kit", baselineTag: "1.0.0", sourceDiff: "d", diffWasTruncated: false,
                apiBreakage: APIBreakageReport(
                    hasBreakingChanges: breaking,
                    breakages: breaking ? ["API breakage: removed bar()"] : [],
                    baselineTag: "1.0.0", wasInconclusive: inconclusive))
        }

        @Test("A break auto-decides major from the breakages, with no model")
        func breakAutoMajor() throws {
            let decision = try FallbackSemverDecider().decide(input(breaking: true))
            #expect(decision.level == .major)
            #expect(decision.modelProposedLevel == nil)  // no model voted
            #expect(!decision.levelWasForcedByAPIBreakage)  // false for fallback origin
        }

        @Test("A clean+conclusive run halts without autoPatch")
        func cleanHaltsByDefault() {
            #expect(throws: AdReleaseError.self) {
                try FallbackSemverDecider().decide(input(breaking: false))
            }
        }

        @Test("autoPatchOnCleanRun emits patch on a clean+conclusive run")
        func autoPatch() throws {
            let decision = try FallbackSemverDecider(autoPatchOnCleanRun: true).decide(input(breaking: false))
            #expect(decision.level == .patch)
            #expect(decision.modelProposedLevel == nil)
        }

        @Test("An inconclusive run always halts, even with autoPatch")
        func inconclusiveHalts() {
            #expect(throws: AdReleaseError.self) {
                try FallbackSemverDecider(autoPatchOnCleanRun: true)
                    .decide(input(breaking: false, inconclusive: true))
            }
        }
    }
}
