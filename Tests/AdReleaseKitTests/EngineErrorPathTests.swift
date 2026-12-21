import AdReleaseKit
import Foundation
import Testing

/// The engine's safety guarantee is "abort rather than emit a wrong or partial graph". These tests
/// pin the error paths that enforce it — a future refactor could silently turn any of them into a
/// dropped edge or a trusted-but-wrong config.
@Suite("Engine error paths")
struct EngineErrorPathTests {
    @Test("Conflicting requirements for one edge abort the graph build")
    func conflictingRequirementThrows() {
        let managed = ManagedPackages(
            schemaVersion: 1, internalOwners: ["example-org"], packageIDs: ["a", "b"])
        // b declares the same internal dep `a` twice, with differing ranges.
        let bManifest = #"""
            {"name":"b","dependencies":[
              {"sourceControl":[{"identity":"a",
                "location":{"remote":[{"urlString":"git@github.com:example-org/a.git"}]},
                "requirement":{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]}}]},
              {"sourceControl":[{"identity":"a",
                "location":{"remote":[{"urlString":"git@github.com:example-org/a.git"}]},
                "requirement":{"range":[{"lowerBound":"1.2.0","upperBound":"2.0.0"}]}}]}
            ]}
            """#
        let provider = InMemoryManifestProvider(
            managed: managed,
            manifestsJSON: [
                "a": #"{"name":"a","dependencies":[]}"#,
                "b": bManifest
            ])
        #expect(throws: AdReleaseError.self) {
            try GraphBuilder.build(from: provider, managed: managed)
        }
    }

    @Test("A branch/revision requirement on an internal dep aborts rather than dropping the edge")
    func unsupportedRequirementThrows() throws {
        let json = #"""
            {"name":"b","dependencies":[
              {"sourceControl":[{"identity":"a",
                "location":{"remote":[{"urlString":"git@github.com:example-org/a.git"}]},
                "requirement":{"branch":["main"]}}]}
            ]}
            """#
        let manifest = try JSONDecoder().decode(DumpedManifest.self, from: Data(json.utf8))
        #expect(throws: AdReleaseError.self) {
            try ManifestParser.internalEdges(
                in: manifest,
                consumedBy: "b",
                internalIDs: ["a", "b"],
                internalOwners: ["example-org"])
        }
    }

    @Test("An unknown config schemaVersion is rejected on decode")
    func unsupportedSchemaThrows() {
        let json = #"{"schemaVersion":99,"internalOwners":["example-org"],"packages":[{"id":"a"}]}"#
        #expect(throws: AdReleaseError.self) {
            try JSONDecoder().decode(ManagedPackages.self, from: Data(json.utf8))
        }
    }
}
