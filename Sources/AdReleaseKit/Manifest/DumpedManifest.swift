/// `Decodable` model of `swift package dump-package` output, matched to the verified live JSON
/// shape. Only the fields the engine needs are declared; the synthesised decoder ignores the rest
/// (`productFilter`, `traits`, etc.). The types are flat DTOs rather than deeply nested, so each
/// maps cleanly to one JSON object.
///
/// Each dependency object holds *either* a single-element `sourceControl` array (URL deps) *or* a
/// single-element `fileSystem` array (`.package(path:)` deps) — both confirmed against live
/// `network-kit` and `files-trace` output.
public struct DumpedManifest: Decodable, Sendable {
    public let name: String
    public let dependencies: [DumpedDependency]
}

public struct DumpedDependency: Decodable, Sendable {
    public let sourceControl: [DumpedSourceControl]?
    public let fileSystem: [DumpedFileSystem]?
}

public struct DumpedSourceControl: Decodable, Sendable {
    public let identity: String
    public let location: DumpedLocation
    public let requirement: DumpedRequirement
}

/// A `sourceControl` dependency's origin. SwiftPM emits `remote` for a network URL and `local` for
/// a `file://` one, never both, so each is optional and exactly one is populated. Modelling `local`
/// is what lets a throwaway scratch chain be planned at all: such a chain has no GitHub
/// repositories, so `file://` is the only way to wire it, and
/// rehearsing there before any real cascade is worth doing.
public struct DumpedLocation: Decodable, Sendable {
    public let remote: [DumpedRemote]?
    /// Absolute paths to local origins, verified against Swift 6.2.4 `dump-package` output.
    public let local: [String]?
}

public struct DumpedRemote: Decodable, Sendable {
    public let urlString: String
}

public struct DumpedRequirement: Decodable, Sendable {
    public let range: [DumpedVersionRange]?
    public let exact: [String]?
    // `branch` / `revision` are intentionally not modelled — verified absent across the managed set;
    // if one ever appears, the parser surfaces it as an unsupported requirement.
}

public struct DumpedVersionRange: Decodable, Sendable {
    public let lowerBound: String
    public let upperBound: String
}

public struct DumpedFileSystem: Decodable, Sendable {
    public let identity: String
    public let path: String
    // No requirement, no remote — a local path dependency has neither.
}
