import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

// MARK: - Hermetic process / fixture helpers

private struct FixtureError: Error, CustomStringConvertible {
    let command: String
    let stderr: String
    var description: String { "fixture command failed: \(command)\n\(stderr)" }
}

/// Holds a background reader's captured data. Written by exactly one detached thread and read only
/// after that thread signals completion, so the access is ordered — hence the `@unchecked Sendable`.
private final class DataBox: @unchecked Sendable {
    var data = Data()
}

/// Runs `executable` with `arguments` via `/usr/bin/env`, returning stdout and throwing on a non-zero
/// exit. Used for `swift package resolve` during setup; fixture git goes through `FixtureGit`
/// instead, so it never sees the machine's git config. stderr is drained on a background thread so
/// a chatty command (e.g. `swift package resolve` on a cold cache) cannot fill the stderr pipe
/// buffer and deadlock while we block reading stdout. (The cascade's own `swift build`/`test` go
/// through the engine's `Subprocess`, not this.)
@discardableResult
private func runProcess(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [executable] + arguments
    let output = Pipe()
    let error = Pipe()
    process.standardOutput = output
    process.standardError = error

    let errorBox = DataBox()
    let errorDrained = DispatchSemaphore(value: 0)
    let errorReader = error.fileHandleForReading
    Thread.detachNewThread {
        errorBox.data = errorReader.readDataToEndOfFile()
        errorDrained.signal()
    }

    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    errorDrained.wait()

    guard process.terminationStatus == 0 else {
        throw FixtureError(
            command: executable + " " + arguments.joined(separator: " "),
            stderr: String(data: errorBox.data, encoding: .utf8) ?? "")
    }
    return String(data: data, encoding: .utf8) ?? ""
}

@discardableResult
private func git(_ arguments: [String]) throws -> String { try FixtureGit.run(arguments) }

private func write(_ contents: String, to path: String) throws {
    let directory = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try contents.write(toFile: path, atomically: true, encoding: .utf8)
}

/// `"TextKit"` → `"textKitValue"`: the package's single public function, so a dependent can call
/// it and the cascade's VERIFY actually links the upstream module.
private func valueFunctionName(_ module: String) -> String {
    module.prefix(1).lowercased() + module.dropFirst() + "Value"
}

private func versionFloor(_ string: String) throws -> VersionFloor {
    guard let floor = VersionFloor(string) else {
        throw FixtureError(command: "VersionFloor(\(string))", stderr: "unparseable")
    }
    return floor
}

// MARK: - Injected seams

/// Returns a deterministic stub URL so the cascade can be driven with no GitHub round-trip. Injected
/// into the real `LiveNodeReleaser`, so everything *except* the PR call is the genuine release path.
private struct StubPullRequestOpener: PullRequestOpening {
    func openPullRequest(title: String, body: String, head: String, base: String) throws -> String {
        "https://pr.invalid/\(head)"
    }
}

/// Hands the cascade fixed per-node versions, standing in for the model-backed semver seam.
private struct FixedVersionPlanner: VersionPlanner {
    let versions: [PackageID: VersionFloor]
    func version(for node: PlanNode, releasedUpstreams: [PackageID: VersionFloor]) async throws -> VersionFloor {
        guard let version = versions[node.id] else {
            throw FixtureError(command: "version(for: \(node.id))", stderr: "no fixed version configured")
        }
        return version
    }
}

/// One package's upstream dependency in the fixture chain.
private struct UpstreamDependency {
    let id: String
    let module: String
    let floor: String
}

// MARK: - The hermetic two-package caret chain

/// Builds a throwaway `text-kit → data-kit` caret chain as real git repositories with no GitHub:
/// each package gets a bare `file://` origin under `<root>/remotes/<id>.git` and a **nested** working
/// checkout at `<root>/<id>/<id>` (the `<root>/<id>` wrapper is a non-git folder — a layout
/// seen in practice), and `data-kit` depends on `text-kit` via a `from:` caret pointed at text-kit's bare.
///
/// Driving the cascade over this exercises the genuine live release path — `PackageCheckoutResolver`
/// finding the nested checkout, `LiveReleaseStaging`'s real `swift package update` +
/// resolved-pin assertion, `LiveNodeVerifying`'s build + test, the explicit-pathspec commit that drops
/// `.build/`, and the tag / branch push — with only the PR step faked. It is the automated form of the
/// manual scratch-chain rehearsal that first caught the two bugs (`--package-path` placement and
/// `.build/` swept into the release commit).
private struct ChainFixture {
    static let planDigest = "integration-digest"
    let root: String
    /// When false, the dependent's source references an undefined symbol so its VERIFY build fails —
    /// used by the "never tag a broken node" abort test.
    let dependentCompiles: Bool

    init(dependentCompiles: Bool = true) throws {
        self.dependentCompiles = dependentCompiles
        root = NSTemporaryDirectory() + "adrelease-cascade-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/remotes", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/worktrees", withIntermediateDirectories: true)
        // The chain's own managed-packages config — the engine no longer ships a default, so
        // the fixture supplies one, keeping the test hermetic (no dependence on this repo's CWD).
        try write(
            """
            {
              "schemaVersion": 1,
              "internalOwners": ["adrelease-test"],
              "packages": [
                { "id": "text-kit" },
                { "id": "data-kit" }
              ]
            }

            """, to: root + "/managed-packages.json")
        // text-kit is the leaf others pin, so it ships an initial 1.0.0 tag; data-kit depends on it.
        try buildPackage(id: "text-kit", module: "TextKit", dependsOn: nil, initialTag: "1.0.0")
        try buildPackage(
            id: "data-kit", module: "DataKit",
            dependsOn: UpstreamDependency(id: "text-kit", module: "TextKit", floor: "1.0.0"),
            initialTag: nil)
    }

    func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func bare(_ id: String) -> String { root + "/remotes/" + id + ".git" }
    private func checkout(_ id: String) -> String { root + "/" + id + "/" + id }

    private func buildPackage(
        id: String,
        module: String,
        dependsOn dependency: UpstreamDependency?,
        initialTag: String?
    ) throws {
        let checkout = checkout(id)
        try git(["init", "--bare", "-q", "-b", "main", bare(id)])

        let (manifest, source) = manifestAndSource(id: id, module: module, dependency: dependency)
        try write(manifest + "\n", to: checkout + "/Package.swift")
        try write(source + "\n", to: checkout + "/Sources/\(module)/\(module).swift")
        try write(
            """
            import Testing
            @testable import \(module)

            @Test func \(valueFunctionName(module))Smoke() {
                #expect(\(valueFunctionName(module))() >= 1)
            }

            """, to: checkout + "/Tests/\(module)Tests/\(module)Tests.swift")
        try write(".build/\n", to: checkout + "/.gitignore")

        try git(["init", "-q", "-b", "main", checkout])
        // Persist a committer identity into the checkout's config so the engine's later worktree commit
        // (a bare `git commit`, sharing this config) does not depend on an ambient global git identity —
        // keeping the test hermetic on a clean CI runner.
        try git(["-C", checkout, "config", "user.email", "adrelease@test.invalid"])
        try git(["-C", checkout, "config", "user.name", "adrelease test"])
        try git(["-C", checkout, "remote", "add", "origin", bare(id)])
        // A dependent commits a Package.resolved pinning its upstream's initial tag, mirroring a real
        // checkout; resolving here also fails fast if the fixture manifest is malformed.
        if dependency != nil {
            try runProcess("swift", ["package", "--package-path", checkout, "resolve"])
        }
        try git(["-C", checkout, "add", "-A"])
        try git(["-C", checkout, "commit", "-q", "-m", "Seed \(id)"])
        if let initialTag { try git(["-C", checkout, "tag", initialTag]) }
        try git(["-C", checkout, "push", "-q", "origin", "main"])
        if let initialTag { try git(["-C", checkout, "push", "-q", "origin", initialTag]) }
        try git(["-C", checkout, "fetch", "-q", "origin"])  // ensure origin/main is a resolvable ref
    }

    /// The `Package.swift` and single source file for a fixture package — a dependent wires a `from:`
    /// caret at its upstream's bare origin and calls the upstream's value function, so VERIFY links it.
    private func manifestAndSource(
        id: String, module: String, dependency: UpstreamDependency?
    ) -> (manifest: String, source: String) {
        let valueFn = valueFunctionName(module)
        guard let dependency else {
            let manifest = """
                // swift-tools-version:6.0
                import PackageDescription
                let package = Package(
                    name: "\(id)",
                    products: [.library(name: "\(module)", targets: ["\(module)"])],
                    targets: [
                        .target(name: "\(module)"),
                        .testTarget(name: "\(module)Tests", dependencies: ["\(module)"])
                    ]
                )
                """
            return (manifest, "public func \(valueFn)() -> Int { 1 }")
        }
        let manifest = """
            // swift-tools-version:6.0
            import PackageDescription
            let package = Package(
                name: "\(id)",
                products: [.library(name: "\(module)", targets: ["\(module)"])],
                dependencies: [
                    .package(url: "file://\(bare(dependency.id))", from: "\(dependency.floor)")
                ],
                targets: [
                    .target(
                        name: "\(module)",
                        dependencies: [.product(name: "\(dependency.module)", package: "\(dependency.id)")]),
                    .testTarget(name: "\(module)Tests", dependencies: ["\(module)"])
                ]
            )
            """
        // `dependentCompiles == false` swaps the body for an undefined symbol, so the engine's VERIFY
        // build fails — the fixture for the "never tag a broken node" abort test.
        let body = dependentCompiles ? "\(valueFunctionName(dependency.module))() + 1" : "undefinedSymbol()"
        let source = """
            import \(dependency.module)
            public func \(valueFn)() -> Int { \(body) }
            """
        return (manifest, source)
    }

    /// Drives the real cascade with the live `LiveNodeReleaser` (only the PR opener faked).
    func runCascade(
        seedVersion: VersionFloor,
        dependentVersion: VersionFloor,
        ledger: ResumeLedger? = nil,
        ledgerPath: String? = nil
    ) async throws -> CascadeReport {
        let textKitNode = PlanNode(
            id: "text-kit", classification: .sourceChangedSeed, propagation: .sourceRelease,
            order: 0, upstreamSeeds: [], incomingInternalEdges: [])
        let caret = DependencyRequirement.range(lower: try versionFloor("1.0.0"), upper: try versionFloor("2.0.0"))
        let dataKitNode = PlanNode(
            id: "data-kit", classification: .dependentOnly, propagation: .caretBump,
            order: 1, upstreamSeeds: ["text-kit"],
            incomingInternalEdges: [.init(dependency: "text-kit", requirement: caret)])
        let plan = ReleasePlan(
            seeds: ["text-kit"], nodes: [textKitNode, dataKitNode],
            generatedFromManifestDigest: Self.planDigest, schemaVersion: 1)

        let releaser = LiveNodeReleaser(
            checkoutRoot: root,
            worktreeContainer: root + "/worktrees",
            configPath: root + "/managed-packages.json",
            pullRequestOpening: StubPullRequestOpener())
        let planner = FixedVersionPlanner(versions: ["text-kit": seedVersion, "data-kit": dependentVersion])
        let executor = CascadeExecutor(versionPlanner: planner, releaser: releaser)

        if let ledgerPath {
            return try await CascadeRunner(executor: executor).execute(
                plan: plan, ledgerPath: ledgerPath,
                using: LiveManifestProvider(configPath: root + "/managed-packages.json", checkoutRoot: root))
        }
        return try await executor.execute(
            plan: plan,
            ledger: ledger ?? ResumeLedger(planDigest: Self.planDigest, seeds: ["text-kit"]))
    }

    // MARK: - Assertions read from the pushed release branch on the bare origin

    func remoteHasTag(_ id: String, _ tag: String) throws -> Bool {
        try git(["-C", bare(id), "tag", "-l", tag]).contains(tag)
    }

    func remoteHasBranch(_ id: String, _ branch: String) throws -> Bool {
        try git(["-C", bare(id), "branch", "--list", branch]).contains(branch)
    }

    /// The contents of `path` at the tip of `release/<id>-<version>` as pushed to the bare origin.
    func releasedFile(_ id: String, version: String, path: String) throws -> String {
        try git(["-C", bare(id), "show", "release/\(id)-\(version):\(path)"])
    }

    /// The files changed by the release commit (vs its parent) — for asserting `.build/` was excluded.
    func releasedCommitFiles(_ id: String, version: String) throws -> [String] {
        try git(["-C", bare(id), "show", "--name-only", "--format=", "release/\(id)-\(version)"])
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Publishes a seed tag directly to origin, simulating a prior run that already released it.
    func publishSeedTag(_ tag: String) throws {
        try git(["-C", checkout("text-kit"), "tag", tag])
        try git(["-C", checkout("text-kit"), "push", "-q", "origin", tag])
    }

    /// A later hotfix changes source while leaving the dependency graph and ledger path unchanged.
    func commitSeedHotfix() throws {
        let path = "Sources/TextKit/TextKit.swift"
        try write("public func textKitValue() -> Int { 2 }\n", to: checkout("text-kit") + "/" + path)
        try git(["-C", checkout("text-kit"), "add", path])
        try git(["-C", checkout("text-kit"), "commit", "-q", "-m", "Fix text-kit value"])
        try git(["-C", checkout("text-kit"), "push", "-q", "origin", "main"])
    }
}

// MARK: - Tests

/// `.serialized`: each test shells out to `swift build`/`test`/`resolve`, which contend on the shared
/// global SwiftPM cache and saturate CPU. Serialising keeps the runtime predictable and avoids
/// cache contention between the two heavy fixtures — not to paper over shared in-process state (each
/// test owns an isolated temp root). These tests are slow by nature (real builds); that is the cost of
/// covering the live IO seams fakes structurally cannot.
@Suite("Live cascade integration", .serialized)
struct LiveCascadeIntegrationTests {
    @Test("A later hotfix over the same graph publishes new tags using the same ledger path")
    func repeatReleasePublishesNewTags() async throws {
        let chain = try ChainFixture()
        defer { chain.tearDown() }
        let ledgerPath = chain.root + "/ledger.json"

        let first = try await chain.runCascade(
            seedVersion: try versionFloor("1.1.0"), dependentVersion: try versionFloor("2.1.2"),
            ledgerPath: ledgerPath)
        #expect(first.didComplete)
        #expect(try chain.remoteHasTag("text-kit", "1.1.0"))
        #expect(try chain.remoteHasTag("data-kit", "2.1.2"))
        #expect(try LedgerStore().load(path: ledgerPath) == nil)

        try chain.commitSeedHotfix()
        let second = try await chain.runCascade(
            seedVersion: try versionFloor("1.1.1"), dependentVersion: try versionFloor("2.1.3"),
            ledgerPath: ledgerPath)

        #expect(second.didComplete)
        #expect(second.released.map(\.id) == ["text-kit", "data-kit"])
        #expect(try chain.remoteHasTag("text-kit", "1.1.1"))
        #expect(try chain.remoteHasTag("data-kit", "2.1.3"))
        #expect(try chain.releasedFile(
            "text-kit", version: "1.1.1", path: "Sources/TextKit/TextKit.swift"
        ).contains("{ 2 }"))
        #expect(try LedgerStore().load(path: ledgerPath) == nil)
    }

    @Test("A nested-layout caret chain releases both nodes; the dependent's pin advances to the seed's new tag")
    func nestedCaretCascadeReleasesBothNodes() async throws {
        let chain = try ChainFixture()
        defer { chain.tearDown() }

        let report = try await chain.runCascade(
            seedVersion: try #require(VersionFloor("1.1.0")),
            dependentVersion: try #require(VersionFloor("2.1.2")))

        // Both nodes released in topo order, each reaching the (stubbed) PR step.
        #expect(report.didComplete)
        #expect(report.released.map(\.id) == ["text-kit", "data-kit"])
        #expect(report.released.allSatisfy { $0.pullRequestURL.hasPrefix("https://pr.invalid/") })

        // Tags landed on each origin (proving the nested checkouts resolved and pushed).
        #expect(try chain.remoteHasTag("text-kit", "1.1.0"))
        #expect(try chain.remoteHasTag("data-kit", "2.1.2"))

        // propagation: the real `swift package update` advanced text-kit's pin to 1.1.0 —
        // and the seeded 1.0.0 pin is gone, so the check bites even if `update` no-ops against a cache.
        let resolved = try chain.releasedFile("data-kit", version: "2.1.2", path: "Package.resolved")
        #expect(resolved.contains("\"text-kit\""))
        #expect(resolved.contains("\"1.1.0\""))
        #expect(!resolved.contains("\"1.0.0\""))

        // commit hygiene: VERIFY built in the worktree, but no .build artefact reached the commit.
        // Match the production guard's predicate exactly (NodeReleaseSequencer drops `.build` + `.build/*`).
        let committed = try chain.releasedCommitFiles("data-kit", version: "2.1.2")
        #expect(committed.contains("Package.resolved"))
        #expect(committed.contains("CHANGELOG.md"))
        #expect(!committed.contains { $0 == ".build" || $0.hasPrefix(".build/") })

        // CHANGELOG promoted with the released version and the engine-authored propagation entry.
        let changelog = try chain.releasedFile("data-kit", version: "2.1.2", path: "CHANGELOG.md")
        #expect(changelog.contains("2.1.2"))
        #expect(changelog.contains("Updated text-kit to 1.1.0"))
    }

    @Test("Resume releases only the pending dependent, propagating the seed tag already on origin")
    func resumeReleasesOnlyPendingDependent() async throws {
        let chain = try ChainFixture()
        defer { chain.tearDown() }

        // A prior run already released the seed: its tag is on origin and the ledger marks it complete.
        try chain.publishSeedTag("1.1.0")
        var ledger = ResumeLedger(planDigest: ChainFixture.planDigest, seeds: ["text-kit"])
        ledger.recordTag("text-kit", version: try #require(VersionFloor("1.1.0")))
        ledger.recordPullRequest("text-kit", url: "https://pr.invalid/text-kit")

        let report = try await chain.runCascade(
            seedVersion: try #require(VersionFloor("1.1.0")),
            dependentVersion: try #require(VersionFloor("2.1.2")),
            ledger: ledger)

        // Only the pending dependent is released; the already-complete seed is skipped — and skipped
        // structurally, not just in the report: no new seed release branch was pushed to its origin.
        #expect(report.released.map(\.id) == ["data-kit"])
        #expect(try chain.remoteHasTag("data-kit", "2.1.2"))
        #expect(try !chain.remoteHasBranch("text-kit", "release/text-kit-1.1.0"))

        // The dependent resolved the seed tag that was already published — not a re-release of the seed.
        let resolved = try chain.releasedFile("data-kit", version: "2.1.2", path: "Package.resolved")
        #expect(resolved.contains("\"1.1.0\""))
        #expect(!resolved.contains("\"1.0.0\""))
    }

    @Test("A dependent that fails VERIFY aborts the cascade without cutting its tag (never tag a broken node)")
    func verifyFailureAbortsWithoutTaggingDependent() async throws {
        let chain = try ChainFixture(dependentCompiles: false)
        defer { chain.tearDown() }

        let seedVersion = try #require(VersionFloor("1.1.0"))
        let dependentVersion = try #require(VersionFloor("2.1.2"))
        await #expect(throws: AdReleaseError.self) {
            try await chain.runCascade(seedVersion: seedVersion, dependentVersion: dependentVersion)
        }

        // The seed builds fine and releases before the dependent is reached…
        #expect(try chain.remoteHasTag("text-kit", "1.1.0"))
        // …but the dependent's failed VERIFY aborts it with no tag and no release branch on its origin.
        #expect(try !chain.remoteHasTag("data-kit", "2.1.2"))
        #expect(try !chain.remoteHasBranch("data-kit", "release/data-kit-2.1.2"))
    }
}
