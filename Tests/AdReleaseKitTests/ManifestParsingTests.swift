import AdReleaseKit
import Foundation
import Testing

@Suite("Manifest parsing & classification")
struct ManifestParsingTests {
    private func decode(_ json: String) throws -> DumpedManifest {
        try JSONDecoder().decode(DumpedManifest.self, from: Data(json.utf8))
    }

    private func internalEdges(of id: PackageID) throws -> [InternalEdge] {
        let json = try #require(VerifiedGraphFixture.manifestsJSON()[id])
        return try ManifestParser.internalEdges(
            in: try decode(json),
            consumedBy: id,
            internalIDs: Set(VerifiedGraphFixture.packageIDs),
            internalOwners: VerifiedGraphFixture.internalOwners)
    }

    @Test("Internal caret edge kept; external upToNextMinor dropped")
    func keepsInternalDropsExternal() throws {
        let edges = try internalEdges(of: "network-kit")
        #expect(edges.map(\.dependency) == ["telemetry-kit"])
        #expect(edges.first?.requirement.isCaret == true)
    }

    @Test("A local-path dependency becomes a non-caret localPath edge, classified by identity")
    func fileSystemEdge() throws {
        let edges = try internalEdges(of: "files-trace")
        let edge = try #require(edges.first)
        #expect(edge.dependency == "files-kit")
        #expect(edge.isCaret == false)
        #expect(edge.requirement.isVersioned == false)
    }

    struct CaretCase: Sendable {
        let lower: String
        let upper: String
        let isCaret: Bool
    }

    @Test(
        "Caret detection compares bounds numerically",
        arguments: [
            CaretCase(lower: "1.0.0", upper: "2.0.0", isCaret: true),  // from: 1.0.0
            CaretCase(lower: "1.2.0", upper: "2.0.0", isCaret: true),  // from: 1.2.0
            CaretCase(lower: "2.0.0", upper: "3.0.0", isCaret: true),  // from: 2.0.0
            CaretCase(lower: "0.5.0", upper: "1.0.0", isCaret: true),  // from: on 0.x → next MAJOR is 1.0.0
            CaretCase(lower: "0.5.0", upper: "0.6.0", isCaret: false),  // .upToNextMinor(from: 0.5.0)
            CaretCase(lower: "1.0.0", upper: "1.5.0", isCaret: false)  // arbitrary capped range
        ])
    func caretDetection(_ testCase: CaretCase) throws {
        let requirement = DependencyRequirement.range(
            lower: try #require(VersionFloor(testCase.lower)),
            upper: try #require(VersionFloor(testCase.upper)))
        #expect(requirement.isCaret == testCase.isCaret)
    }

    @Test("Exact requirement is never a caret")
    func exactIsNotCaret() throws {
        let requirement = DependencyRequirement.exact(try #require(VersionFloor("0.63.2")))
        #expect(requirement.isCaret == false)
    }

    @Test("Owner classification across SSH / HTTPS / trailing-.git forms")
    func ownerClassification() {
        #expect(
            ManifestParser.owner(fromURL: "git@github.com:example-org/network-kit.git")
                == "example-org")
        #expect(
            ManifestParser.owner(fromURL: "https://github.com/example-user/symbol-kit")
                == "example-user")
        #expect(
            ManifestParser.owner(fromURL: "https://github.com/pointfreeco/swift-nonempty.git")
                == "pointfreeco")

        let owners = VerifiedGraphFixture.internalOwners
        #expect(ManifestParser.isInternal(urlString: "git@github.com:example-org/x.git", owners: owners))
        #expect(
            !ManifestParser.isInternal(
                urlString: "https://github.com/SimplyDanny/SwiftLintPlugins", owners: owners))
    }

    @Test("PackageID Codable routes through normalisation")
    func packageIDNormalisesThroughCodable() throws {
        let decoded = try JSONDecoder().decode(PackageID.self, from: Data("\"Network-Kit\"".utf8))
        #expect(decoded == PackageID("network-kit"))
    }

    @Test("Digest excludes absolute paths, so a checkout move is invisible")
    func digestIsPathIndependent() {
        func graph(withPath path: String) -> DependencyGraph {
            DependencyGraph(
                nodes: ["files-kit", "files-trace"],
                edges: [
                    InternalEdge(
                        dependency: "files-kit", dependent: "files-trace",
                        requirement: .localPath(path))
                ])
        }
        #expect(
            Digest.canonical(of: graph(withPath: "/a/files-kit"))
                == Digest.canonical(of: graph(withPath: "/b/files-kit")))
    }

    @Test("A local-path cascade surfaces a structural blocker")
    func structuralBlocker() throws {
        let plan = try Planner.plan(seeds: ["files-kit"], using: VerifiedGraphFixture.inMemoryProvider())
        #expect(plan.hasStructuralBlocker)
        let trace = try #require(plan.nodes.first { $0.id == "files-trace" })
        #expect(trace.propagation == .structuralRewriteRequired)
    }
}
