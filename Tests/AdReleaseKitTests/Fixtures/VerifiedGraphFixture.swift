import AdReleaseKit

/// The dependency graph as verified against live `dump-package` output, encoded as
/// the data an in-memory provider serves. Each package's manifest is the real `dump-package` JSON
/// shape, so the decoder, parser, and classifier are all exercised — not bypassed.
enum VerifiedGraphFixture {
    static let internalOwners: Set<String> = ["example-org", "example-user"]

    static let packageIDs: [PackageID] = [
        "account-kit", "files-kit", "files-trace", "network-kit", "telemetry-kit",
        "wallet-kit", "data-kit", "fonts-kit", "forms-kit", "images-kit",
        "media-kit", "profile-kit", "search-kit", "symbol-kit", "text-kit", "voice-kit"
    ]

    static let islands: [PackageID] = [
        "symbol-kit", "forms-kit", "voice-kit", "fonts-kit", "images-kit", "search-kit"
    ]

    static func managed() -> ManagedPackages {
        ManagedPackages(schemaVersion: 1, internalOwners: internalOwners, packageIDs: packageIDs)
    }

    static func inMemoryProvider(failing: Set<PackageID> = []) -> InMemoryManifestProvider {
        InMemoryManifestProvider(managed: managed(), manifestsJSON: manifestsJSON(), failing: failing)
    }

    // MARK: - Manifest JSON builders

    private static func sourceControl(identity: String, url: String, requirement: String) -> String {
        let location = #"{"remote":[{"urlString":"\#(url)"}]}"#
        let inner = #"{"identity":"\#(identity)","location":\#(location),"requirement":\#(requirement)}"#
        return #"{"sourceControl":[\#(inner)]}"#
    }

    private static func range(_ identity: String, _ url: String, _ lower: String, _ upper: String) -> String {
        let requirement = #"{"range":[{"lowerBound":"\#(lower)","upperBound":"\#(upper)"}]}"#
        return sourceControl(identity: identity, url: url, requirement: requirement)
    }

    private static func exact(_ identity: String, _ url: String, _ version: String) -> String {
        let requirement = #"{"exact":["\#(version)"]}"#
        return sourceControl(identity: identity, url: url, requirement: requirement)
    }

    private static func fileSystem(_ identity: String, _ path: String) -> String {
        """
        {"fileSystem":[{"identity":"\(identity)","path":"\(path)"}]}
        """
    }

    private static func manifest(_ name: String, _ dependencies: [String]) -> String {
        """
        {"name":"\(name)","dependencies":[\(dependencies.joined(separator: ","))]}
        """
    }

    static func manifestsJSON() -> [PackageID: String] {
        let org = "git@github.com:example-org"
        var manifests: [PackageID: String] = [:]

        // Chain 1 (with the account-kit diamond).
        manifests["telemetry-kit"] = manifest(
            "telemetry-kit",
            [range("swift-nonempty", "https://github.com/pointfreeco/swift-nonempty", "0.5.0", "0.6.0")])
        manifests["network-kit"] = manifest(
            "network-kit",
            [
                range("telemetry-kit", "\(org)/telemetry-kit.git", "1.0.0", "2.0.0"),
                range("swift-nonempty", "https://github.com/pointfreeco/swift-nonempty", "0.5.0", "0.6.0")
            ])
        manifests["account-kit"] = manifest(
            "account-kit",
            [
                range("network-kit", "\(org)/network-kit.git", "1.2.0", "2.0.0"),
                range("telemetry-kit", "\(org)/telemetry-kit.git", "1.0.0", "2.0.0")
            ])
        manifests["profile-kit"] = manifest(
            "profile-kit",
            [range("network-kit", "\(org)/network-kit.git", "1.2.0", "2.0.0")])

        // Chain 2 (local-path edge — the structural-rewrite case).
        manifests["files-kit"] = manifest("files-kit", [])
        manifests["files-trace"] = manifest(
            "files-trace",
            [fileSystem("files-kit", "/checkouts/files-kit")])

        // Chain 3.
        manifests["text-kit"] = manifest(
            "text-kit",
            [
                range("swift-dependencies", "https://github.com/pointfreeco/swift-dependencies", "1.0.0", "2.0.0"),
                exact("swiftlintplugins", "https://github.com/SimplyDanny/SwiftLintPlugins", "0.63.2")
            ])
        manifests["data-kit"] = manifest(
            "data-kit",
            [
                range("text-kit", "\(org)/text-kit.git", "2.1.0", "3.0.0"),
                range("swift-nonempty", "https://github.com/pointfreeco/swift-nonempty", "0.5.0", "1.0.0")
            ])

        // Chain 4.
        manifests["media-kit"] = manifest("media-kit", [])
        manifests["wallet-kit"] = manifest(
            "wallet-kit",
            [range("media-kit", "\(org)/media-kit.git", "1.3.0", "2.0.0")])

        // Islands — no internal dependencies, never appear as anyone's dependency.
        for island in islands {
            manifests[island] = manifest(island.rawValue, [])
        }

        return manifests
    }
}
