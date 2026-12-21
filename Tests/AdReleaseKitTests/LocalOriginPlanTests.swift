import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Cover for `file://` origins. `DumpedLocation.remote` was non-optional, but SwiftPM emits
/// `location.local` for a `file://` origin, so decoding threw a raw `DecodingError` and, because
/// `GraphBuilder` reads every managed manifest, one such dependency aborted the entire plan.
///
/// The cost was not the error message. A throwaway scratch chain has no GitHub repositories, so
/// `file://` is the only way to wire one, which meant a rehearsal
/// before a real cascade (tags are irreversible) could not be performed at all. It also left
/// `Planner`, `GraphBuilder` and `LiveManifestProvider` with no live integration coverage, which is
/// the same untested-live-seam class that hid the digester bug.
///
/// So this suite deliberately drives the **real** provider over a **real** scratch chain rather
/// than asserting on a decode in isolation: the claim being tested is that a rehearsal is now
/// possible end to end.
@Suite("Local-origin planning")
struct LocalOriginPlanTests {
    @discardableResult
    private func git(_ arguments: [String], in directory: String) throws -> String {
        try FixtureGit.run(arguments, in: directory)
    }

    private func write(_ contents: String, to path: String) throws {
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Builds `leaf` and `mid` under one checkout root, with `mid` depending on `leaf` over a
    /// `file://` origin and a `from:` caret. Returns the checkout root and the config path.
    private func makeScratchChain() throws -> (checkoutRoot: String, configPath: String) {
        let root = NSTemporaryDirectory() + "adrelease-local-origin-" + UUID().uuidString
        try FileManager.default.createDirectory(
            atPath: root + "/leaf/Sources/Leaf", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            atPath: root + "/mid/Sources/Mid", withIntermediateDirectories: true)

        try write(
            """
            // swift-tools-version:6.0
            import PackageDescription

            let package = Package(
                name: "leaf",
                products: [.library(name: "Leaf", targets: ["Leaf"])],
                targets: [.target(name: "Leaf")]
            )
            """,
            to: root + "/leaf/Package.swift")
        try write("public struct Leaf { public init() {} }", to: root + "/leaf/Sources/Leaf/Leaf.swift")
        try git(["init", "-q", "-b", "main"], in: root + "/leaf")
        try git(["add", "-A"], in: root + "/leaf")
        try git(["commit", "-q", "-m", "leaf 1.0.0"], in: root + "/leaf")
        try git(["tag", "1.0.0"], in: root + "/leaf")

        try write(
            """
            // swift-tools-version:6.0
            import PackageDescription

            let package = Package(
                name: "mid",
                products: [.library(name: "Mid", targets: ["Mid"])],
                dependencies: [.package(url: "file://\(root)/leaf", from: "1.0.0")],
                targets: [
                    .target(name: "Mid", dependencies: [.product(name: "Leaf", package: "leaf")])
                ]
            )
            """,
            to: root + "/mid/Package.swift")
        try write("public struct Mid { public init() {} }", to: root + "/mid/Sources/Mid/Mid.swift")

        let configPath = root + "/managed-packages.json"
        try write(
            """
            {
              "schemaVersion": 1,
              "internalOwners": ["example-org"],
              "packages": [{ "id": "leaf" }, { "id": "mid" }]
            }
            """,
            to: configPath)
        return (root, configPath)
    }

    /// The end-to-end claim: a scratch chain wired over `file://` can be planned, by the real
    /// provider, with no GitHub repositories anywhere. Against the pre-fix model this fails while
    /// decoding `mid`, long before any plan exists.
    @Test("A file:// scratch chain plans end to end through the live provider")
    func scratchChainPlansThroughLiveProvider() throws {
        let chain = try makeScratchChain()
        defer { try? FileManager.default.removeItem(atPath: chain.checkoutRoot) }

        let provider = LiveManifestProvider(
            configPath: chain.configPath, checkoutRoot: chain.checkoutRoot)
        let plan = try Planner.plan(seeds: ["leaf"], using: provider)

        #expect(plan.affectedIDs == ["leaf", "mid"])
        #expect(!plan.hasStructuralBlocker)

        // The requirement survives the local origin, so the chain rehearses the real cascade shape
        // rather than degrading into an unversioned local-path edge.
        let mid = try #require(plan.nodes.first { $0.id == "mid" })
        let edge = try #require(mid.incomingInternalEdges.first)
        #expect(edge.dependency == "leaf")
        #expect(edge.isCaret)
        #expect(edge.requirement.floor == VersionFloor(major: 1, minor: 0, patch: 0))
    }

    /// A local origin has no owner segment to test, so internal-ness falls back to identity-set
    /// membership. This is the control for that fallback: drop `leaf` from the roster and the edge
    /// must simply not be internal, rather than being force-fitted into the graph.
    @Test("A local-origin dependency outside the roster is not treated as an internal edge")
    func offRosterLocalOriginIsNotInternal() throws {
        let chain = try makeScratchChain()
        defer { try? FileManager.default.removeItem(atPath: chain.checkoutRoot) }

        try write(
            """
            {
              "schemaVersion": 1,
              "internalOwners": ["example-org"],
              "packages": [{ "id": "mid" }]
            }
            """,
            to: chain.configPath)

        let provider = LiveManifestProvider(
            configPath: chain.configPath, checkoutRoot: chain.checkoutRoot)
        let plan = try Planner.plan(seeds: ["mid"], using: provider)

        #expect(plan.affectedIDs == ["mid"])
        #expect(try #require(plan.nodes.first).incomingInternalEdges.isEmpty)
    }

    /// Hermetic guard on the decode itself, so the shape is pinned even if the live test is ever
    /// skipped for environment reasons. This is the exact JSON Swift 6.2.4 emits for a `file://`
    /// dependency.
    @Test("A location carrying only `local` decodes rather than throwing keyNotFound")
    func localOnlyLocationDecodes() throws {
        let json = """
            {
              "name": "mid",
              "dependencies": [{
                "sourceControl": [{
                  "identity": "leaf",
                  "location": { "local": ["/tmp/bare/leaf.git"] },
                  "requirement": { "range": [{ "lowerBound": "1.0.0", "upperBound": "2.0.0" }] }
                }]
              }]
            }
            """

        let manifest = try JSONDecoder().decode(DumpedManifest.self, from: Data(json.utf8))

        let location = try #require(manifest.dependencies.first?.sourceControl?.first?.location)
        #expect(location.remote == nil)
        #expect(location.local == ["/tmp/bare/leaf.git"])
    }

    /// The negative control for the decode: a remote origin must still decode as before, so making
    /// `remote` optional cannot quietly stop the fleet's real manifests from parsing.
    @Test("A remote origin still decodes unchanged")
    func remoteLocationStillDecodes() throws {
        let json = """
            {
              "name": "network-kit",
              "dependencies": [{
                "sourceControl": [{
                  "identity": "telemetry-kit",
                  "location": {
                    "remote": [{ "urlString": "git@github.com:example-org/telemetry-kit.git" }]
                  },
                  "requirement": { "range": [{ "lowerBound": "1.0.0", "upperBound": "2.0.0" }] }
                }]
              }]
            }
            """

        let manifest = try JSONDecoder().decode(DumpedManifest.self, from: Data(json.utf8))

        let location = try #require(manifest.dependencies.first?.sourceControl?.first?.location)
        #expect(location.local == nil)
        #expect(
            location.remote?.first?.urlString
                == "git@github.com:example-org/telemetry-kit.git")
    }
}
