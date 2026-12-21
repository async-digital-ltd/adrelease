import AdReleaseKit
import Foundation
import Testing

/// An in-memory `ManifestProvider` driven by fixture JSON. Optionally fails for specific ids so
/// tests can prove a manifest failure aborts planning rather than producing a partial plan.
///
/// `manifestsText` is optional per id: most fixtures only care about the dumped-JSON shape, so when
/// a fixture doesn't supply real `Package.swift` source, `manifestText(for:)` synthesises a minimal
/// one from the same dumped dependencies — every `sourceControl` range dependency as a `from:` caret
/// declaration — which is exactly the shape the plan-time declaration check accepts. Tests that
/// need to exercise an *unwritable* declaration (an explicit `.upToNextMajor(from:)`, an ambiguous
/// duplicate, …) supply real text via `manifestsText` to override the synthesis.
struct InMemoryManifestProvider: ManifestProvider {
    let managed: ManagedPackages
    let manifestsJSON: [PackageID: String]
    let manifestsText: [PackageID: String]
    let failing: Set<PackageID>

    init(
        managed: ManagedPackages,
        manifestsJSON: [PackageID: String],
        manifestsText: [PackageID: String] = [:],
        failing: Set<PackageID> = []
    ) {
        self.managed = managed
        self.manifestsJSON = manifestsJSON
        self.manifestsText = manifestsText
        self.failing = failing
    }

    func managedPackages() throws -> ManagedPackages { managed }

    func manifest(for id: PackageID) throws -> DumpedManifest {
        if failing.contains(id) {
            throw AdReleaseError.manifestDecodeFailed(id, detail: "injected failure")
        }
        guard let json = manifestsJSON[id] else {
            throw AdReleaseError.manifestNotFound(id, searchedUnder: "in-memory")
        }
        return try JSONDecoder().decode(DumpedManifest.self, from: Data(json.utf8))
    }

    func manifestText(for id: PackageID) throws -> String {
        if failing.contains(id) {
            throw AdReleaseError.manifestDecodeFailed(id, detail: "injected failure")
        }
        if let text = manifestsText[id] {
            return text
        }
        return try syntheticManifestText(for: id)
    }

    private func syntheticManifestText(for id: PackageID) throws -> String {
        let manifest = try manifest(for: id)
        var lines = ["let package = Package(", "    name: \"\(id)\",", "    dependencies: ["]
        for dependency in manifest.dependencies {
            guard let sourceControl = dependency.sourceControl?.first,
                let remote = sourceControl.location.remote?.first,
                let range = sourceControl.requirement.range?.first
            else { continue }
            lines.append(
                "        .package(url: \"\(remote.urlString)\", from: \"\(range.lowerBound)\"),")
        }
        lines.append("    ]")
        lines.append(")")
        return lines.joined(separator: "\n")
    }
}

/// Wraps an in-memory provider and records every call, so a test can assert the engine performed
/// only reads (there is no write API) and read the full package universe.
final class RecordingManifestProvider: ManifestProvider, @unchecked Sendable {
    private let base: InMemoryManifestProvider
    private let lock = NSLock()
    private(set) var managedCallCount = 0
    private(set) var manifestRequests: [PackageID] = []
    private(set) var manifestTextRequests: [PackageID] = []

    init(_ base: InMemoryManifestProvider) { self.base = base }

    func managedPackages() throws -> ManagedPackages {
        lock.lock()
        managedCallCount += 1
        lock.unlock()
        return try base.managedPackages()
    }

    func manifest(for id: PackageID) throws -> DumpedManifest {
        lock.lock()
        manifestRequests.append(id)
        lock.unlock()
        return try base.manifest(for: id)
    }

    func manifestText(for id: PackageID) throws -> String {
        lock.lock()
        manifestTextRequests.append(id)
        lock.unlock()
        return try base.manifestText(for: id)
    }
}

/// Asserts that for every incoming internal edge in the plan, the dependency precedes the dependent
/// — i.e. the order is a valid topological linearisation of the affected subgraph.
func assertValidTopologicalOrder(_ plan: ReleasePlan) {
    let position = Dictionary(uniqueKeysWithValues: plan.nodes.map { ($0.id, $0.order) })
    for node in plan.nodes {
        for edge in node.incomingInternalEdges {
            guard let dependencyIndex = position[edge.dependency], let dependentIndex = position[node.id]
            else { continue }
            #expect(
                dependencyIndex < dependentIndex,
                "dependency \(edge.dependency) must precede dependent \(node.id)")
        }
    }
}
