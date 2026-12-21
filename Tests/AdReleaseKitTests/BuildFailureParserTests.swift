import AdReleaseKit
import Testing

@Suite("Build-failure parser")
struct BuildFailureParserTests {
    @Test("A file:line:col error parses into a structured failure")
    func fullDiagnostic() throws {
        let log = "Sources/DataKit/Splitter.swift:42:17: error: cannot find 'oldName' in scope"
        let failures = BuildFailureParser.parse(log)
        let failure = try #require(failures.first)
        #expect(failures.count == 1)
        #expect(failure.file == "Sources/DataKit/Splitter.swift")
        #expect(failure.line == 42)
        #expect(failure.column == 17)
        #expect(failure.message == "cannot find 'oldName' in scope")
    }

    @Test("A diagnostic without a column parses with a nil column")
    func noColumn() throws {
        let failure = try #require(BuildFailureParser.parse("a/B.swift:9: error: bad").first)
        #expect(failure.line == 9)
        #expect(failure.column == nil)
        #expect(failure.message == "bad")
    }

    @Test("warning: and note: lines are not failures")
    func ignoresNonErrors() {
        let log = """
            Sources/A.swift:1:1: warning: deprecated
            Sources/A.swift:2:1: note: did you mean
            """
        #expect(BuildFailureParser.parse(log).isEmpty)
    }

    @Test("An error with no file location is skipped (linker/driver noise the repairer can't act on)")
    func ignoresLocationlessErrors() {
        #expect(BuildFailureParser.parse("error: link command failed with exit code 1").isEmpty)
    }

    @Test("Absolute paths are made repo-relative against the package path")
    func relativizesAbsolutePaths() throws {
        let log = "/home/ci/checkouts/data-kit/Sources/DataKit/Splitter.swift:42:17: error: nope"
        let failure = try #require(
            BuildFailureParser.parse(log, relativeTo: "/home/ci/checkouts/data-kit").first)
        #expect(failure.file == "Sources/DataKit/Splitter.swift")
    }

    @Test("The same break reported by several importing files collapses to one failure")
    func dedupesIdenticalDiagnostics() {
        let log = """
            Sources/A.swift:10:5: error: cannot find 'X'
            Sources/A.swift:10:5: error: cannot find 'X'
            """
        #expect(BuildFailureParser.parse(log).count == 1)
    }

    @Test("A path component ending in a number is not mistaken for a line:col pair")
    func pathEndingInNumberIsNotColumn() throws {
        // "lib/v2" is the path, "10" is the line, there is no column.
        let failure = try #require(BuildFailureParser.parse("lib/v2:10: error: boom").first)
        #expect(failure.file == "lib/v2")
        #expect(failure.line == 10)
        #expect(failure.column == nil)
    }
}
