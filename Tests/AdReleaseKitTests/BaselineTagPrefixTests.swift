import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Cover for mixed tag prefixes. `LiveBaselineTagSource` read `git ls-remote --tags origin` and
/// discarded every ref `VersionFloor.init?` could not parse, which silently excluded `v`-prefixed
/// tags. On a package carrying *both* conventions it therefore picked the newest tag of the
/// abandoned scheme as "the last release" and the cascade cut a version below what was already
/// published — exit 0, no warning. For example, on a package tagged `1.0.0`…`1.8.0` and
/// then `v1.8.1`…`v1.17.0`, the engine read `1.8.0` and would have cut `1.9.0`.
///
/// Every fixture here is deliberately **mixed**. A suite where each fixture used one convention
/// would pass against the unfixed engine: a bare-only repo was always read correctly, and a
/// `v`-only repo already refused loudly with "has no released tag". Only the combination is silent,
/// so only the combination is evidence.
///
/// The fixtures are hermetic: fixture git runs through `FixtureGit`, which ignores the machine's
/// global and system git config (hooks included) and supplies its own identity, every repository is
/// created with an explicit `-b main`, and `origin` is a bare repository beside the checkout. So
/// nothing here reads or writes the machine's git configuration.
@Suite("Baseline tag prefixes")
struct BaselineTagPrefixTests {
    @discardableResult
    private func git(_ arguments: [String], in directory: String) throws -> String {
        try FixtureGit.run(arguments, in: directory)
    }

    private func write(_ contents: String, to path: String) throws {
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func source(methods: String) -> String {
        """
        public struct Demo {
            public init() {}
        \(methods)
        }
        """
    }

    /// Builds a throwaway package at `<root>/demo` with three commits — the first two tagged as the
    /// caller asks, the third left untagged so there is always unreleased work to diff — and pushes
    /// it to a bare `origin` at `<root>/origin.git`. Returns the checkout root, which is also the
    /// single directory the caller has to remove.
    ///
    /// Two tagged commits is the minimum that can express the bug: the stale baseline the engine used
    /// to pick has to be a *different commit* from the real one, or picking the wrong tag would be
    /// undetectable.
    private func makeRepository(tagsOnFirst: [String], tagsOnSecond: [String]) throws -> String {
        let root = NSTemporaryDirectory() + "adrelease-baseline-prefix-" + UUID().uuidString
        let package = root + "/demo"
        let sources = package + "/Sources/Demo"
        try FileManager.default.createDirectory(atPath: sources, withIntermediateDirectories: true)

        try write(
            """
            // swift-tools-version:6.0
            import PackageDescription

            let package = Package(
                name: "Demo",
                products: [.library(name: "Demo", targets: ["Demo"])],
                targets: [.target(name: "Demo")]
            )
            """,
            to: package + "/Package.swift")

        try write(source(methods: ""), to: sources + "/Demo.swift")
        try git(["init", "-q", "-b", "main"], in: package)
        try git(["add", "-A"], in: package)
        try git(["commit", "-q", "-m", "first release"], in: package)
        for tag in tagsOnFirst { try git(["tag", tag], in: package) }

        try write(
            source(methods: "    public func greet() -> String { \"hi\" }"),
            to: sources + "/Demo.swift")
        try git(["add", "-A"], in: package)
        try git(["commit", "-q", "-m", "second release"], in: package)
        for tag in tagsOnSecond { try git(["tag", tag], in: package) }

        // Untagged work on top, so `<baseline>..HEAD` is non-empty for whichever baseline is chosen.
        try write(
            source(
                methods: """
                        public func greet() -> String { "hi" }
                        public func farewell() -> String { "bye" }
                    """),
            to: sources + "/Demo.swift")
        try git(["add", "-A"], in: package)
        try git(["commit", "-q", "-m", "unreleased work"], in: package)

        let origin = root + "/origin.git"
        try git(["init", "-q", "--bare", "-b", "main", origin], in: root)
        try git(["remote", "add", "origin", origin], in: package)
        try git(["push", "-q", "origin", "main", "--tags"], in: package)
        return root
    }

    @Test("A package tagged 1.0.0 then v1.1.0 reports v1.1.0 as its baseline, not the stale 1.0.0")
    func mixedPrefixesDoNotFallBackToTheAbandonedScheme() throws {
        let root = try makeRepository(tagsOnFirst: ["1.0.0"], tagsOnSecond: ["v1.1.0"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        let baseline = try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: "demo")

        #expect(baseline?.version == VersionFloor(major: 1, minor: 1, patch: 0))
        #expect(
            baseline?.version != VersionFloor(major: 1, minor: 0, patch: 0),
            "1.0.0 is the newest tag of the abandoned bare scheme; returning it is the mixed-prefix defect")
        #expect(
            baseline?.name == "v1.1.0",
            "the ref name must be the tag as spelled, or git cannot resolve it")
    }

    /// The half a version-only fix would still get wrong. Reading `v1.1.0` as version 1.1.0 but then
    /// handing the *rendered* version `"1.1.0"` downstream produces a ref that does not exist in the
    /// repository, and `git diff 1.1.0..HEAD` fails. This drives the real provider to prove the name
    /// the tag source hands back is usable by both subprocesses that consume it.
    @Test("The baseline name a v-prefixed package reports actually resolves for the diff and digester")
    func baselineNameIsAResolvableRef() throws {
        let root = try makeRepository(tagsOnFirst: ["1.0.0"], tagsOnSecond: ["v1.1.0"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        let baseline = try #require(try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: "demo"))
        let input = try LiveSemverInputProvider(packagePath: root + "/demo")
            .input(for: "demo", baselineTag: baseline.name)

        #expect(input.baselineTag == "v1.1.0")
        // Both methods appear in the diff text either way — `greet()` as an unchanged *context* line.
        // What separates a correct baseline from the stale one is which of them is *added*: from
        // v1.1.0 only `farewell()` is new, whereas from 1.0.0 both are.
        #expect(
            input.sourceDiff.contains("+    public func farewell()"),
            "the diff must span v1.1.0..HEAD, which is exactly the unreleased work")
        #expect(
            !input.sourceDiff.contains("+    public func greet()"),
            "greet() shipped in v1.1.0; it is added only in a diff run from the stale 1.0.0 baseline")
        #expect(
            !input.apiBreakage.wasInconclusive,
            "the digester must reach a verdict against v1.1.0; inconclusive is how an unresolvable baseline ref looks")
    }

    /// The one case the engine genuinely cannot settle, so it refuses rather than guess. Same version
    /// under both spellings but at different commits: the version to bump from is clear, the commit to
    /// diff from is not.
    @Test("The same version tagged under both spellings at different commits is refused, naming both")
    func duplicateVersionAcrossPrefixesIsRefused() throws {
        let root = try makeRepository(tagsOnFirst: ["2.0.0"], tagsOnSecond: ["v2.0.0"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        #expect(throws: AdReleaseError.ambiguousBaselineTag(
            "demo", version: VersionFloor(major: 2, minor: 0, patch: 0), refs: ["2.0.0", "v2.0.0"])
        ) {
            try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: "demo")
        }
    }

    /// Guards the widening itself. Accepting `v1.2.3` must not slide into accepting anything that
    /// merely contains digits — a pre-release is not a released baseline, and a `release-` scheme is
    /// not a version. Without this, a stray `release-9.9.9` would become the baseline and the cascade
    /// would cut 9.9.x.
    @Test("Tags in neither released form are still skipped, so a stray tag cannot become the baseline")
    func nonVersionTagsAreStillIgnored() throws {
        let root = try makeRepository(
            tagsOnFirst: ["1.0.0", "release-9.9.9"], tagsOnSecond: ["v1.1.0", "2.0.0-beta"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        let baseline = try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: "demo")

        #expect(baseline?.version == VersionFloor(major: 1, minor: 1, patch: 0))
        #expect(baseline?.name == "v1.1.0")
    }

    /// The control for packages that are bare-tagged. The fix widens what is read,
    /// so this asserts the ordinary case is unchanged — including that the name stays bare, which is
    /// what the cascade continues to write.
    @Test("An all-bare package is unaffected: highest bare tag, reported under its bare name")
    func bareOnlyPackageIsUnchanged() throws {
        let root = try makeRepository(tagsOnFirst: ["1.0.0"], tagsOnSecond: ["1.1.0"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        let baseline = try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: "demo")

        #expect(baseline?.version == VersionFloor(major: 1, minor: 1, patch: 0))
        #expect(baseline?.name == "1.1.0")
    }
}
