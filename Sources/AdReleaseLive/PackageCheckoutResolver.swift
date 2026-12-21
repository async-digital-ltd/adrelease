import AdReleaseKit
import Foundation

/// Resolves a managed package's on-disk root — the directory that is simultaneously its git repository
/// root and its `Package.swift` location — from `<checkoutRoot>/<id>`.
///
/// Managed checkouts are not always flat. Some sit one level deeper: the real git repo and
/// `Package.swift` live at `<checkoutRoot>/<id>/<id>`, with `<checkoutRoot>/<id>` a non-git wrapper
/// folder. Assuming `<checkoutRoot>/<id>` is the repo breaks every git-touching operation on those
/// checkouts (`ls-remote`, `diff`, `worktree`, slug resolution), so instead locate the single
/// non-build, non-worktree `Package.swift` underneath and use its containing directory.
///
/// Anchoring the search at a directory named for the id ties the config entry to a real checkout (so
/// config drift cannot silently mis-attribute a package), and excluding worktree and build copies
/// removes the stale-duplicate hazard as a code invariant. This is the single source of path
/// resolution for every live seam — manifest dump, baseline tag read, semver diff, and node release —
/// so flat and nested layouts both resolve uniformly.
public struct PackageCheckoutResolver {
    private let checkoutRoot: String

    public init(checkoutRoot: String) {
        self.checkoutRoot = checkoutRoot
    }

    /// The resolved directory for `id`: both its git repo root and the directory holding `Package.swift`.
    public func directory(for id: PackageID) throws -> String {
        let base = checkoutRoot + "/" + id.rawValue
        guard FileManager.default.fileExists(atPath: base) else {
            throw AdReleaseError.manifestNotFound(id, searchedUnder: base)
        }
        let manifests = manifestPaths(under: base)
        guard let manifest = manifests.first else {
            throw AdReleaseError.manifestNotFound(id, searchedUnder: base)
        }
        guard manifests.count == 1 else {
            throw AdReleaseError.multipleManifests(id, found: manifests)
        }
        return (manifest as NSString).deletingLastPathComponent
    }

    private func manifestPaths(under base: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return [] }
        var found: [String] = []
        for case let relative as String in enumerator {
            let path = relative as NSString
            guard path.lastPathComponent == "Package.swift" else { continue }
            // Exclude SwiftPM build output (.build, which also holds checkouts/) and worktree copies
            // (.claude/worktrees). Match on path *components*, never substrings, so a package that
            // legitimately contains a directory named `checkouts` is not skipped.
            let directories = path.pathComponents.dropLast()
            if directories.contains(".build") || directories.contains(".claude") { continue }
            found.append(base + "/" + relative)
        }
        return found
    }
}
