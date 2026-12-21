import AdReleaseKit
import Foundation

/// An in-memory `GitGateway` for exercising `SafeCommitter` and `CommitGuard` with no real
/// repository. Records every stage/commit/remove so tests can assert *what was committed* and,
/// crucially, that a commit was never reached when a guard should have fired.
final class FakeGitGateway: GitGateway, @unchecked Sendable {
    /// Uncommitted paths reported by `uncommittedPaths` — set non-empty to simulate a dirty worktree.
    /// `var` (not `let`) so a test can flip a worktree from clean (at the ISOLATE assertion) to dirty
    /// (after staging writes the release diff), which the node-release flow depends on.
    var uncommitted: [String]
    /// If set, `stagedPaths` returns this regardless of what was staged — simulates `git add`
    /// pulling in more than intended.
    let stagedOverride: Set<String>?

    private let lock = NSLock()
    private var currentlyStaged: Set<String>
    private(set) var stageCalls: [[String]] = []
    private(set) var commits: [(message: String, pathspec: [String])] = []
    private(set) var pushedBranches: [String] = []
    private(set) var tags: [String] = []
    private(set) var pushedTags: [String] = []
    private(set) var removed: [WorktreeHandle] = []

    /// Tags treated as already present on origin (for resume / reconcile tests).
    let existingRemoteTags: Set<String>

    init(
        uncommitted: [String] = [],
        initialStaged: Set<String> = [],
        stagedOverride: Set<String>? = nil,
        existingRemoteTags: Set<String> = []
    ) {
        self.uncommitted = uncommitted
        self.currentlyStaged = initialStaged
        self.stagedOverride = stagedOverride
        self.existingRemoteTags = existingRemoteTags
    }

    func provisionCleanWorktree(for package: PackageID, fromRef ref: String) throws -> WorktreeHandle {
        WorktreeHandle(package: package, path: "/fake/\(package.rawValue)")
    }

    func uncommittedPaths(in worktree: WorktreeHandle) throws -> [String] { uncommitted }

    func stage(_ pathspec: [String], in worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        stageCalls.append(pathspec)
        currentlyStaged.formUnion(pathspec)
    }

    func stagedPaths(in worktree: WorktreeHandle) throws -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return stagedOverride ?? currentlyStaged
    }

    func commit(message: String, pathspec: [String], in worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        commits.append((message: message, pathspec: pathspec))
    }

    func pushBranch(_ name: String, in worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        pushedBranches.append(name)
    }

    func tag(_ name: String, in worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        tags.append(name)
    }

    func pushTag(_ name: String, in worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        pushedTags.append(name)
    }

    func remoteTagExists(_ name: String, in worktree: WorktreeHandle) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return existingRemoteTags.contains(name)
    }

    func removeWorktree(_ worktree: WorktreeHandle) throws {
        lock.lock()
        defer { lock.unlock() }
        removed.append(worktree)
    }
}
