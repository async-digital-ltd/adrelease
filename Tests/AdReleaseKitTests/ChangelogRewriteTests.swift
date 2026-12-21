import AdReleaseKit
import Foundation
import Testing

private func v(_ string: String) -> VersionFloor { VersionFloor(string)! }

@Suite("Changelog promotion")
struct ChangelogRewriteTests {
    @Test("No existing changelog → a Keep-a-Changelog skeleton seeded with the release")
    func createsSkeleton() {
        let out = ChangelogRewrite.promote(existing: nil, version: v("2.2.0"), date: "2026-06-03")
        #expect(out.contains("# Changelog"))
        #expect(out.contains("## [Unreleased]"))
        #expect(out.contains("## [2.2.0] - 2026-06-03"))
    }

    @Test("An [Unreleased] section is promoted, leaving a fresh empty Unreleased above it")
    func promotesUnreleased() throws {
        let existing = """
            # Changelog

            ## [Unreleased]
            ### Added
            - A new thing.

            ## [2.1.0] - 2026-01-01
            ### Added
            - Old thing.
            """
        let out = ChangelogRewrite.promote(existing: existing, version: v("2.2.0"), date: "2026-06-03")
        #expect(out.contains("## [2.2.0] - 2026-06-03"))
        #expect(out.contains("- A new thing."))
        #expect(out.contains("## [2.1.0] - 2026-01-01"))  // older release preserved
        #expect(out.contains("- Old thing."))

        let unreleased = try #require(out.range(of: "## [Unreleased]"))
        let newRelease = try #require(out.range(of: "## [2.2.0]"))
        let oldRelease = try #require(out.range(of: "## [2.1.0]"))
        #expect(unreleased.lowerBound < newRelease.lowerBound)  // fresh Unreleased on top
        #expect(newRelease.lowerBound < oldRelease.lowerBound)  // new release above old
    }

    @Test("Engine entries (a dependency bump) are recorded under the released version")
    func recordsExtraEntries() {
        let out = ChangelogRewrite.promote(
            existing: "# Changelog\n\n## [Unreleased]\n", version: v("2.1.2"), date: "2026-06-03",
            extraEntries: ["Updated text-kit to 2.2.0."])
        #expect(out.contains("## [2.1.2] - 2026-06-03"))
        #expect(out.contains("- Updated text-kit to 2.2.0."))
    }

    @Test("A changelog with no Unreleased section gets a new dated section above the latest release")
    func insertsWhenNoUnreleased() throws {
        let existing = "# Changelog\n\n## [1.0.0] - 2026-01-01\n### Added\n- First.\n"
        let out = ChangelogRewrite.promote(existing: existing, version: v("1.1.0"), date: "2026-06-03")
        let new = try #require(out.range(of: "## [1.1.0] - 2026-06-03"))
        let old = try #require(out.range(of: "## [1.0.0] - 2026-01-01"))
        #expect(new.lowerBound < old.lowerBound)
    }

    @Test("An empty Unreleased with no entries still yields a non-empty release body")
    func emptyUnreleasedGetsDefaultBody() {
        let out = ChangelogRewrite.promote(existing: "## [Unreleased]\n", version: v("1.0.0"), date: "2026-06-03")
        #expect(out.contains("## [1.0.0] - 2026-06-03"))
        #expect(out.contains("Release cut by adrelease."))
    }

    // MARK: - merge engine entries into an existing same-named section

    @Test("An engine entry merges into an existing ### Changed instead of duplicating the header")
    func mergesEngineEntryIntoExistingChangedSection() throws {
        // A shape seen in practice: data-kit's [Unreleased] already held a ### Changed (lint) entry when
        // the cascade promoted it with a propagation entry — 2.1.2 came out with two ### Changed
        // blocks. On promote, the propagation entry must land inside the existing section.
        let existing = """
            # Changelog

            ## [Unreleased]
            ### Changed
            - Adopted the canonical SwiftLint rule block.

            ## [2.1.1] - 2026-05-20
            ### Fixed
            - Old fix.
            """
        let out = ChangelogRewrite.promote(
            existing: existing, version: v("2.1.2"), date: "2026-06-04",
            extraEntries: ["Updated text-kit to 2.1.1."])

        let section = try releaseSection(of: out, header: "## [2.1.2] - 2026-06-04")
        let changedHeaders = section.components(separatedBy: "### Changed").count - 1
        #expect(changedHeaders == 1)
        #expect(section.contains("- Adopted the canonical SwiftLint rule block."))
        #expect(section.contains("- Updated text-kit to 2.1.1."))

        // The engine's mechanical entry reads after the human-authored one, inside the same section.
        let human = try #require(section.range(of: "- Adopted the canonical SwiftLint rule block."))
        let engine = try #require(section.range(of: "- Updated text-kit to 2.1.1."))
        #expect(human.lowerBound < engine.lowerBound)

        // The older release's own sections are untouched.
        #expect(out.contains("## [2.1.1] - 2026-05-20"))
        #expect(out.contains("- Old fix."))
    }

    @Test("Merged engine entries land inside ### Changed, not in a later subsection")
    func mergesBeforeFollowingSubsection() throws {
        let existing = """
            ## [Unreleased]
            ### Changed
            - Human change.

            ### Fixed
            - Human fix.
            """
        let out = ChangelogRewrite.promote(
            existing: existing, version: v("1.1.0"), date: "2026-06-04",
            extraEntries: ["Updated text-kit to 1.0.1."])

        let section = try releaseSection(of: out, header: "## [1.1.0] - 2026-06-04")
        let engine = try #require(section.range(of: "- Updated text-kit to 1.0.1."))
        let fixed = try #require(section.range(of: "### Fixed"))
        #expect(engine.lowerBound < fixed.lowerBound)
        #expect(section.components(separatedBy: "### Changed").count - 1 == 1)
    }

    @Test("With no existing ### Changed, the engine still emits its own header above the human body")
    func emitsOwnHeaderWhenNoChangedSectionExists() throws {
        let existing = """
            ## [Unreleased]
            ### Added
            - A new thing.
            """
        let out = ChangelogRewrite.promote(
            existing: existing, version: v("1.1.0"), date: "2026-06-04",
            extraEntries: ["Updated text-kit to 1.0.1."])

        let section = try releaseSection(of: out, header: "## [1.1.0] - 2026-06-04")
        #expect(section.contains("### Changed"))
        #expect(section.contains("- Updated text-kit to 1.0.1."))
        #expect(section.contains("### Added"))
        #expect(section.contains("- A new thing."))
    }

    /// The slice of `output` from `header` up to the next `## [` release header (or EOF) — so header
    /// counting can't be polluted by older releases' same-named sections.
    private func releaseSection(of output: String, header: String) throws -> String {
        let start = try #require(output.range(of: header))
        let rest = output[start.upperBound...]
        let end = rest.range(of: "\n## [")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }
}
