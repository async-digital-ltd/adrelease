/// The pure text transform that turns a package's CHANGELOG into a *released* one, following the
/// Keep a Changelog workflow: an `## [Unreleased]` section (filled in
/// by humans as features merge) is **promoted** to a dated `## [version]` section, and a fresh empty
/// `## [Unreleased]` is left at the top. The model never authors prose here — the content is whatever
/// the repo already accumulated; `adrelease` only stamps the version + date and records the cascade's
/// own dependency bumps.
///
/// Stdlib-only (AdReleaseKit imports no Foundation), so the *date* is supplied by the caller (the live
/// layer has the clock) rather than read here — which also keeps the transform deterministic to test.
///
/// Three inputs, three behaviours:
/// - existing file *with* an `## [Unreleased]` section → promote it.
/// - existing file *without* one → insert a new dated section above the latest release.
/// - no file at all → create a Keep-a-Changelog skeleton seeded with this release.
public enum ChangelogRewrite {
    /// Produce the post-release CHANGELOG text. `extraEntries` are engine-authored lines (e.g. a
    /// dependency bump) recorded under this release; they are never invented prose, only mechanical
    /// facts about what the cascade did.
    public static func promote(
        existing: String?,
        version: VersionFloor,
        date: String,
        extraEntries: [String] = []
    ) -> String {
        let releaseHeader = "## [\(version)] - \(date)"
        guard let existing, !existing.trimmingASCIIWhitespace.isEmpty else {
            return skeleton(releaseHeader: releaseHeader, body: releaseBody(humanBody: [], extraEntries: extraEntries))
        }

        var lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let unreleasedIndex = lines.firstIndex(where: { isHeader($0, named: "Unreleased") }) {
            return promoting(
                lines: lines, unreleasedIndex: unreleasedIndex,
                releaseHeader: releaseHeader, extraEntries: extraEntries)
        }

        // A file without an Unreleased section: insert a fresh Unreleased + the dated release above the
        // first existing release header (or at the end if there is none).
        let insertion =
            ["## [Unreleased]", ""]
            + [releaseHeader] + releaseBody(humanBody: [], extraEntries: extraEntries) + [""]
        let insertAt = lines.firstIndex(where: { isVersionHeader($0) }) ?? lines.count
        lines.insert(contentsOf: insertion, at: insertAt)
        return lines.joined(separator: "\n")
    }

    // MARK: - Promotion

    private static func promoting(
        lines: [String],
        unreleasedIndex: Int,
        releaseHeader: String,
        extraEntries: [String]
    ) -> String {
        // The Unreleased body runs from just after its header to the next version header (or EOF).
        let bodyStart = unreleasedIndex + 1
        let bodyEnd = lines[bodyStart...].firstIndex(where: { isVersionHeader($0) }) ?? lines.count
        let humanBody = Array(lines[bodyStart..<bodyEnd])

        var result: [String] = []
        result.append(contentsOf: lines[..<unreleasedIndex])  // preamble
        result.append("## [Unreleased]")
        result.append("")
        result.append(releaseHeader)
        result.append(contentsOf: releaseBody(humanBody: humanBody, extraEntries: extraEntries))
        result.append("")
        result.append(contentsOf: lines[bodyEnd...])  // older releases
        return collapsingBlankRuns(result).joined(separator: "\n")
    }

    /// The body of the new release section: the engine's `extraEntries` (under a `### Changed` block)
    /// alongside whatever humans wrote under Unreleased. If the human body already carries a
    /// `### Changed` section, the engine's entries are merged into it — appended after the existing
    /// entries — rather than emitted under a duplicate header. If both inputs are empty, a
    /// single honest line so a release is never a content-free commit.
    private static func releaseBody(humanBody: [String], extraEntries: [String]) -> [String] {
        let human = trimBlankEdges(humanBody)
        var body: [String] = []
        if !extraEntries.isEmpty {
            if let merged = merging(extraEntries, intoChangedSectionOf: human) {
                return merged
            }
            body.append("### Changed")
            body.append(contentsOf: extraEntries.map { "- \($0)" })
        }
        if !human.isEmpty {
            if !body.isEmpty { body.append("") }
            body.append(contentsOf: human)
        }
        if body.isEmpty {
            body = ["### Changed", "- Release cut by adrelease."]
        }
        return body
    }

    /// If `human` contains a `### Changed` section, returns `human` with `extraEntries` appended to
    /// the end of that section (before the next `###` subsection, skipping back over any blank run);
    /// returns nil when there is no such section, so the caller emits its own header.
    private static func merging(_ extraEntries: [String], intoChangedSectionOf human: [String]) -> [String]? {
        guard let changedIndex = human.firstIndex(where: { $0.trimmingASCIIWhitespace == "### Changed" })
        else { return nil }
        let sectionEnd =
            human[(changedIndex + 1)...].firstIndex(where: { $0.trimmingASCIIWhitespace.hasPrefix("### ") })
            ?? human.count
        var insertAt = sectionEnd
        while insertAt > changedIndex + 1, human[insertAt - 1].trimmingASCIIWhitespace.isEmpty {
            insertAt -= 1
        }
        var merged = human
        merged.insert(contentsOf: extraEntries.map { "- \($0)" }, at: insertAt)
        return merged
    }

    private static func skeleton(releaseHeader: String, body: [String]) -> String {
        ([
            "# Changelog",
            "",
            "All notable changes to this project are documented in this file.",
            "",
            "The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),",
            "and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).",
            "",
            "## [Unreleased]",
            "",
            releaseHeader
        ] + body + [""]).joined(separator: "\n")
    }

    // MARK: - Pure scanners

    /// A line that, trimmed, is `## [<name>]` (the section header form).
    private static func isHeader(_ line: String, named name: String) -> Bool {
        line.trimmingASCIIWhitespace == "## [\(name)]"
    }

    /// A `## [x.y.z] …` release header (any bracketed token that is not `Unreleased`).
    private static func isVersionHeader(_ line: String) -> Bool {
        let trimmed = line.trimmingASCIIWhitespace
        guard trimmed.hasPrefix("## ["), !trimmed.hasPrefix("## [Unreleased]") else { return false }
        return true
    }

    private static func trimBlankEdges(_ lines: [String]) -> [String] {
        var slice = lines[...]
        while let first = slice.first, first.trimmingASCIIWhitespace.isEmpty { slice = slice.dropFirst() }
        while let last = slice.last, last.trimmingASCIIWhitespace.isEmpty { slice = slice.dropLast() }
        return Array(slice)
    }

    /// Collapse runs of 2+ blank lines to a single blank, so promotion never widens the spacing.
    private static func collapsingBlankRuns(_ lines: [String]) -> [String] {
        var result: [String] = []
        var lastWasBlank = false
        for line in lines {
            let blank = line.trimmingASCIIWhitespace.isEmpty
            if blank && lastWasBlank { continue }
            result.append(line)
            lastWasBlank = blank
        }
        return result
    }
}

extension String {
    /// `trimmingCharacters(in: .whitespacesAndNewlines)` without Foundation.
    fileprivate var trimmingASCIIWhitespace: String {
        func isWhitespace(_ character: Character) -> Bool {
            character == " " || character == "\t" || character == "\r" || character == "\n"
        }
        var slice = self[...]
        while let first = slice.first, isWhitespace(first) { slice = slice.dropFirst() }
        while let last = slice.last, isWhitespace(last) { slice = slice.dropLast() }
        return String(slice)
    }
}
