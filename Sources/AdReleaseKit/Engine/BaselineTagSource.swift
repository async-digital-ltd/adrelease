/// A package's last released tag: the version it denotes, together with the ref name it is actually
/// spelled with on `origin`.
///
/// Both halves are load-bearing and they are not interchangeable:
///
/// - The **version** is what the cascade does arithmetic on — `bumped(.minor)` to get the next
///   release, or the floor a dependent's caret is lifted to.
/// - The **name** is what gets handed to git and SwiftPM as a revision. `git diff <name>..HEAD` and
///   `swift package diagnose-api-breaking-changes <name>` both need a ref that exists in the
///   repository.
///
/// The two differ whenever a package tags with a `v` prefix: version `1.17.0` is spelled `v1.17.0`,
/// and asking git for `1.17.0` fails because no such ref exists. Carrying only the version and
/// re-deriving the ref name from it is what once let a mixed-prefix package be released backwards.
public struct BaselineTag: Hashable, Sendable {
    /// The semantic version the tag denotes, with any `v` prefix stripped.
    public let version: VersionFloor
    /// The tag's ref name exactly as it appears under `refs/tags/` — `"1.17.0"` or `"v1.17.0"`.
    public let name: String

    public init(version: VersionFloor, name: String) {
        self.version = version
        self.name = name
    }
}

/// The last released tag of a package — the baseline a seed's semver decision diffs against, and the
/// floor a dependent's own bump lifts. `nil` means the package has never been tagged (a first
/// release). `AdReleaseLive` reads it from `git ls-remote --tags origin` (so a tag pushed by an
/// earlier cascade node is seen even if the local checkout never fetched it); tests supply it in
/// memory, keeping the version planner's logic exercised without git.
public protocol BaselineTagSource: Sendable {
    func latestTag(for package: PackageID) throws -> BaselineTag?
}
