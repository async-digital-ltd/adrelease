import AdReleaseKit
import Foundation
import Testing

@Suite("Semver prompt, schema & parser")
struct SemverPromptTests {
    private func input(breaking: Bool, inconclusive: Bool, truncated: Bool = false) -> SemverDecisionInput {
        SemverDecisionInput(
            package: "telemetry-kit",
            baselineTag: "1.2.0",
            sourceDiff: "+ public func added()",
            diffWasTruncated: truncated,
            apiBreakage: APIBreakageReport(
                hasBreakingChanges: breaking,
                breakages: breaking ? ["API breakage: func gone() has been removed"] : [],
                baselineTag: "1.2.0",
                wasInconclusive: inconclusive))
    }

    @Test("The break branch tells the model the engine floors it, and lists the breakages verbatim")
    func breakBranch() {
        let prompt = SemverPromptTemplate.render(input(breaking: true, inconclusive: false))
        #expect(prompt.contains("BREAKING CHANGES DETECTED"))
        #expect(prompt.contains("the engine floors it"))
        #expect(prompt.contains("API breakage: func gone() has been removed"))
    }

    @Test("The clean branch forbids below-patch and explains minor vs patch")
    func cleanBranch() {
        let prompt = SemverPromptTemplate.render(input(breaking: false, inconclusive: false))
        #expect(prompt.contains("no public-API breaks"))
        #expect(prompt.contains("cannot be below 'patch'"))
    }

    @Test("The inconclusive branch tells the model to judge from the diff alone")
    func inconclusiveBranch() {
        let prompt = SemverPromptTemplate.render(input(breaking: false, inconclusive: true))
        #expect(prompt.contains("inconclusive"))
        #expect(prompt.contains("from the diff ALONE"))
    }

    @Test("The truncation note appears only when the diff was truncated")
    func truncationNote() {
        let truncated = SemverPromptTemplate.render(input(breaking: false, inconclusive: false, truncated: true))
        let whole = SemverPromptTemplate.render(input(breaking: false, inconclusive: false, truncated: false))
        #expect(truncated.contains("TRUNCATED"))
        #expect(!whole.contains("TRUNCATED"))
    }

    @Test("The schema is valid JSON enumerating exactly the three levels")
    func schemaShape() throws {
        let data = Data(SemverDecisionSchema.json.utf8)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let properties = try #require(object?["properties"] as? [String: Any])
        let proposed = try #require(properties["proposedLevel"] as? [String: Any])
        let levels = try #require(proposed["enum"] as? [String])
        #expect(Set(levels) == ["patch", "minor", "major"])
    }

    @Test("A valid model verdict decodes; an out-of-enum level fails")
    func verdictDecode() throws {
        let valid = #"{"proposedLevel":"minor","changelog":"Added X","rationale":"adds public API"}"#
        let decoded = try JSONDecoder().decode(SemverModelVerdict.self, from: Data(valid.utf8))
        #expect(decoded.proposedLevel == .minor)

        let invalid = #"{"proposedLevel":"huge","changelog":"x","rationale":"y"}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SemverModelVerdict.self, from: Data(invalid.utf8))
        }
    }

    @Suite("API breakage parser")
    struct ParserTests {
        @Test("A removal block parses as breaking, capturing the breakage lines")
        func breakage() {
            let stderr = "error: API breakage: func foo() has been removed\nerror: API breakage: var x removed"
            let report = APIBreakageParser.parse(stdout: "", stderr: stderr, exitCode: 1, baselineTag: "1.0.0")
            #expect(report.hasBreakingChanges)
            #expect(report.breakages.count == 2)
            #expect(!report.wasInconclusive)
        }

        @Test("A clean exit with no breakage lines parses as no-breaks, conclusive")
        func clean() {
            let report = APIBreakageParser.parse(stdout: "", stderr: "", exitCode: 0, baselineTag: "1.0.0")
            #expect(!report.hasBreakingChanges)
            #expect(!report.wasInconclusive)
        }

        @Test("A non-zero exit with no breakage lines is inconclusive (tool error / no baseline)")
        func inconclusive() {
            let report = APIBreakageParser.parse(
                stdout: "", stderr: "error: no such tag '1.0.0'", exitCode: 1, baselineTag: "1.0.0")
            #expect(!report.hasBreakingChanges)
            #expect(report.wasInconclusive)
        }

        @Test("Errs toward over-bumping: any line containing the token counts (safe — over-bump, never under)")
        func errsTowardOverBump() {
            // A false positive floors at major (safe); a false negative would ship a break as a patch.
            let report = APIBreakageParser.parse(
                stdout: "note: messages read like 'API breakage: …'", stderr: "", exitCode: 0, baselineTag: "1.0.0")
            #expect(report.hasBreakingChanges)
        }
    }
}
