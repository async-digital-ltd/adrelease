import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Drives `LiveSemverInputProvider` against a real, throwaway Swift package in a real git repo, so
/// the digester subprocess actually runs. Everything about the semver floor was already unit-tested
/// off captured fixtures and passed, which is exactly why a real digester bug survived: the defect was
/// the *invocation*, and no test ever invoked it. These two do, and both fail on the pre-fix
/// argument order (`--package-path` after the subcommand), which exits 64 with
/// `Unknown option '--package-path'` and is misread as inconclusive.
///
/// Each test builds a tiny package twice via SwiftPM, so it is slower than the pure suites. That
/// cost is the point: it is the only shape of test that can observe a broken command line.
@Suite("Digester floor integration")
struct DigesterFloorIntegrationTests {
    /// Runs through `FixtureGit`, which supplies the identity and ignores the machine's global and
    /// system git config (hooks included), so the fixture never depends on (or mutates) any git
    /// configuration.
    @discardableResult
    private func git(_ arguments: [String], in directory: String) throws -> String {
        try FixtureGit.run(arguments, in: directory)
    }

    private func write(_ contents: String, to path: String) throws {
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// A throwaway package whose baseline is tagged `1.0.0`, with `headSource` committed on top.
    /// Returns the package path; the caller is responsible for removing it.
    private func makeTaggedPackage(headSource: String) throws -> String {
        let base = NSTemporaryDirectory() + "adrelease-digester-" + UUID().uuidString
        let sources = base + "/Sources/Demo"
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
            to: base + "/Package.swift")
        try write(
            """
            public struct Demo {
                public init() {}
                public func greet(name: String) -> String { "hi \\(name)" }
            }
            """,
            to: sources + "/Demo.swift")

        try git(["init", "-q", "-b", "main"], in: base)
        try git(["add", "-A"], in: base)
        try git(["commit", "-q", "-m", "baseline"], in: base)
        try git(["tag", "1.0.0"], in: base)

        try write(headSource, to: sources + "/Demo.swift")
        try git(["add", "-A"], in: base)
        try git(["commit", "-q", "-m", "head"], in: base)
        return base
    }

    @Test("A removed public method floors the level to major")
    func removedPublicMethodFloorsToMajor() throws {
        // Drops `greet(name:)`, which the digester reports as `API breakage: func Demo.greet(name:)
        // has been removed`.
        let package = try makeTaggedPackage(
            headSource: """
                public struct Demo {
                    public init() {}
                }
                """)
        defer { try? FileManager.default.removeItem(atPath: package) }

        let input = try LiveSemverInputProvider(packagePath: package)
            .input(for: "demo", baselineTag: "1.0.0")

        #expect(
            !input.apiBreakage.wasInconclusive,
            "the digester run must reach a verdict; inconclusive is how a broken command line looks")
        #expect(input.apiBreakage.hasBreakingChanges)
        #expect(input.apiBreakage.breakages.contains { $0.contains("greet") })
        #expect(input.deterministicFloor == .major)
    }

    /// The negative control. Without it, the test above would also pass against a digester that
    /// reported a break unconditionally, and `wasInconclusive == false` on a clean run is the
    /// assertion that separates "ran and found nothing" from "never ran".
    @Test("An additive-only change reaches a clean, conclusive verdict and leaves the floor at patch")
    func additiveChangeStaysAtPatch() throws {
        let package = try makeTaggedPackage(
            headSource: """
                public struct Demo {
                    public init() {}
                    public func greet(name: String) -> String { "hi \\(name)" }
                    public func farewell(name: String) -> String { "bye \\(name)" }
                }
                """)
        defer { try? FileManager.default.removeItem(atPath: package) }

        let input = try LiveSemverInputProvider(packagePath: package)
            .input(for: "demo", baselineTag: "1.0.0")

        #expect(!input.apiBreakage.wasInconclusive)
        #expect(!input.apiBreakage.hasBreakingChanges)
        #expect(input.apiBreakage.breakages.isEmpty)
        #expect(input.deterministicFloor == .patch)
    }
}
