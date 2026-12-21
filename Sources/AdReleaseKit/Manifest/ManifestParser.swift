/// Turns one dumped manifest into the *internal* edges it declares. Edge matching keys off the
/// SwiftPM `identity` (which already canonicalises SSH/HTTPS); the URL is used only to classify
/// a dependency as internal vs external. A `fileSystem` (local-path) dependency has no URL, so it
/// is classified by membership in the known internal id set.
public enum ManifestParser {
    /// `consumer` is the id of the package whose manifest `manifest` is. Returns only internal edges.
    public static func internalEdges(
        in manifest: DumpedManifest,
        consumedBy consumer: PackageID,
        internalIDs: Set<PackageID>,
        internalOwners: Set<String>
    ) throws -> [InternalEdge] {
        var edges: [InternalEdge] = []
        for dependency in manifest.dependencies {
            if let sourceControl = dependency.sourceControl?.first {
                let id = PackageID(sourceControl.identity)
                // A remote origin is classified by owner; a `file://` origin has no owner to read,
                // so it falls back to identity-set membership, exactly as a `.package(path:)` dep
                // does. Unlike that one it still carries a real version requirement, so a scratch
                // chain wired over `file://` cascades like the fleet it rehearses.
                let isInternalEdge =
                    if sourceControl.location.remote != nil {
                        isInternal(
                            urlString: sourceControl.location.remote?.first?.urlString,
                            owners: internalOwners)
                    } else {
                        internalIDs.contains(id)
                    }
                guard isInternalEdge else { continue }
                let requirement = try requirement(
                    from: sourceControl.requirement, consumer: consumer, dependency: id)
                edges.append(InternalEdge(dependency: id, dependent: consumer, requirement: requirement))
            } else if let fileSystem = dependency.fileSystem?.first {
                let id = PackageID(fileSystem.identity)
                // No URL to read an owner from — classify the local-path dep by identity-set membership.
                guard internalIDs.contains(id) else { continue }
                edges.append(
                    InternalEdge(dependency: id, dependent: consumer, requirement: .localPath(fileSystem.path)))
            }
        }
        return edges
    }

    /// True iff the URL's owner segment is one of the internal owners.
    public static func isInternal(urlString: String?, owners: Set<String>) -> Bool {
        guard let owner = owner(fromURL: urlString) else { return false }
        return owners.contains(owner.lowercased())
    }

    /// Extracts the owner segment from either an SSH (`git@github.com:owner/repo.git`) or HTTPS
    /// (`https://github.com/owner/repo(.git)?`) URL. Pure Swift — no Foundation.
    public static func owner(fromURL urlString: String?) -> String? {
        guard var string = urlString else { return nil }
        if string.hasSuffix(".git") {
            string = String(string.dropLast(4))
        }
        if string.hasPrefix("git@") {
            // git@github.com:owner/repo
            guard let colon = string.firstIndex(of: ":") else { return nil }
            let afterColon = string[string.index(after: colon)...]
            return afterColon.split(separator: "/").first.map(String.init)
        }
        // https://github.com/owner/repo  →  ["https:", "github.com", "owner", "repo"]
        let segments = string.split(separator: "/", omittingEmptySubsequences: true)
        guard let hostIndex = segments.firstIndex(where: { $0 == "github.com" }),
            segments.index(after: hostIndex) < segments.endIndex
        else { return nil }
        return String(segments[segments.index(after: hostIndex)])
    }

    /// The remote `url:` this dependency would be declared under in `manifest`, or nil if the entry
    /// is absent or has no remote origin. A local `file://` origin (`DumpedLocation.local`) is
    /// deliberately not resolved here: the manifest-edit seam (`ManifestFloorRewrite`) has never had
    /// a way to locate a local-origin declaration either, and closing that gap is a separate,
    /// pre-existing limitation of the `file://` scratch-chain shape, not something this lookup should paper
    /// over silently.
    public static func dependencyURL(for dependency: PackageID, in manifest: DumpedManifest) -> String? {
        for entry in manifest.dependencies {
            guard let sourceControl = entry.sourceControl?.first,
                PackageID(sourceControl.identity) == dependency,
                let remote = sourceControl.location.remote?.first
            else { continue }
            return remote.urlString
        }
        return nil
    }

    private static func requirement(
        from requirement: DumpedRequirement,
        consumer: PackageID,
        dependency: PackageID
    ) throws -> DependencyRequirement {
        if let range = requirement.range?.first {
            guard let lower = VersionFloor(range.lowerBound), let upper = VersionFloor(range.upperBound) else {
                throw AdReleaseError.unsupportedRequirement(
                    consumer, detail: "unparsable range on \(dependency)")
            }
            return .range(lower: lower, upper: upper)
        }
        if let exact = requirement.exact?.first {
            guard let version = VersionFloor(exact) else {
                throw AdReleaseError.unsupportedRequirement(
                    consumer, detail: "unparsable exact on \(dependency)")
            }
            return .exact(version)
        }
        throw AdReleaseError.unsupportedRequirement(
            consumer, detail: "unsupported requirement form (branch/revision/unknown) on \(dependency)")
    }
}
