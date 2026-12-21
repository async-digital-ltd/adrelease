/// A handle to an isolated git worktree the cascade operates in. The cascade never touches the
/// user's primary checkout — every node is released from a fresh worktree of `origin/main`.
public struct WorktreeHandle: Sendable, Hashable {
    public let package: PackageID
    public let path: String

    public init(package: PackageID, path: String) {
        self.package = package
        self.path = path
    }
}
