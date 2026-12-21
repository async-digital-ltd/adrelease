import AdReleaseKit
import Foundation

/// The `git`-backed `GitGateway`. Provisions a fresh worktree per package from a reference (e.g.
/// `origin/main`), reports status, stages an explicit pathspec, commits, and tears down — never
/// touching the user's primary checkout. All commits flow through `SafeCommitter`, so this type
/// exposes the primitives but never a bare `git commit`.
public struct LiveGitGateway: GitGateway {
    /// The primary repository checkout that owns the worktrees (where `git worktree add` runs).
    private let repositoryPath: String
    /// Directory under which per-package worktrees are created.
    private let worktreeContainer: String

    public init(repositoryPath: String, worktreeContainer: String) {
        self.repositoryPath = repositoryPath
        self.worktreeContainer = worktreeContainer
    }

    public func provisionCleanWorktree(for package: PackageID, fromRef ref: String) throws -> WorktreeHandle {
        let path = worktreeContainer + "/" + package.rawValue
        // A linked worktree has a `.git` file. A real checkout has a `.git` folder, so this path belongs
        // to the user and must not be deleted below.
        var gitIsFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &gitIsFolder), gitIsFolder.boolValue {
            throw AdReleaseError.worktreePathIsCheckout(package, path: path)
        }
        // Idempotent on resume: a hard kill (SIGKILL) skips the teardown `defer`, leaving this worktree
        // registered and on disk at a stable path. Without cleanup, `worktree add` would fail and abort
        // the resume — exactly when it is needed. Prune stale registrations, force-remove a leftover at
        // this path, then drop any orphaned directory before re-adding.
        try? runGit(["-C", repositoryPath, "worktree", "prune"])
        try? runGit(["-C", repositoryPath, "worktree", "remove", "--force", path])
        try? FileManager.default.removeItem(atPath: path)
        try runGit(["-C", repositoryPath, "worktree", "add", "--detach", path, ref])
        return WorktreeHandle(package: package, path: path)
    }

    public func uncommittedPaths(in worktree: WorktreeHandle) throws -> [String] {
        // `-z` gives NUL-delimited, *unquoted* paths (no `core.quotePath` C-escaping of spaces /
        // non-ASCII), so the path strings here compare equal to the caller's pathspec. Each entry is
        // "XY <path>"; a rename/copy adds a second NUL-terminated source path, which we consume.
        let output = try runGit(["-C", worktree.path, "status", "--porcelain", "-z"])
        var paths: [String] = []
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).makeIterator()
        while let entry = fields.next() {
            guard entry.count >= 3 else { continue }
            let status = entry.prefix(2)
            paths.append(String(entry.dropFirst(3)))
            if status.first == "R" || status.first == "C" {
                _ = fields.next()  // consume the rename/copy source path
            }
        }
        return paths
    }

    public func stage(_ pathspec: [String], in worktree: WorktreeHandle) throws {
        guard !pathspec.isEmpty else { return }
        try runGit(["-C", worktree.path, "add", "--"] + pathspec)
    }

    public func stagedPaths(in worktree: WorktreeHandle) throws -> Set<String> {
        // `-z`: NUL-delimited, unquoted — same representation as `uncommittedPaths` and the caller's
        // pathspec, so `CommitGuard`'s set equality is over one consistent path form.
        let output = try runGit(["-C", worktree.path, "diff", "--cached", "--name-only", "-z"])
        return Set(output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init))
    }

    public func commit(message: String, pathspec: [String], in worktree: WorktreeHandle) throws {
        try runGit(["-C", worktree.path, "commit", "-m", message, "--"] + pathspec)
    }

    public func pushBranch(_ name: String, in worktree: WorktreeHandle) throws {
        // The worktree is detached; push HEAD to a named branch on origin.
        try runGit(["-C", worktree.path, "push", "origin", "HEAD:refs/heads/" + name])
    }

    public func tag(_ name: String, in worktree: WorktreeHandle) throws {
        try runGit(["-C", worktree.path, "tag", name])
    }

    public func pushTag(_ name: String, in worktree: WorktreeHandle) throws {
        try runGit(["-C", worktree.path, "push", "origin", name])
    }

    public func remoteTagExists(_ name: String, in worktree: WorktreeHandle) throws -> Bool {
        let output = try runGit(["-C", worktree.path, "ls-remote", "--tags", "origin", "refs/tags/" + name])
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func removeWorktree(_ worktree: WorktreeHandle) throws {
        try runGit(["-C", repositoryPath, "worktree", "remove", "--force", worktree.path])
    }

    @discardableResult
    private func runGit(_ arguments: [String]) throws -> String {
        let result = try Subprocess.run("git", arguments)
        guard result.terminationStatus == 0 else {
            throw AdReleaseError.gitCommandFailed(
                command: "git " + arguments.joined(separator: " "),
                detail: result.standardErrorText)
        }
        return result.standardOutputText
    }
}
