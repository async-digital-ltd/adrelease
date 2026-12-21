/// The git-hygiene contract in one place. Every commit the cascade makes goes through here, which
/// enforces the two guarantees that prevent a dirty index reaching a commit:
///
/// 1. **Fresh-worktree precondition** (`assertClean`) — called at the ISOLATE step, *before* any
///    edits, to confirm the worktree is a clean checkout. A fresh worktree of `origin/main` is clean
///    by construction (it derives from a ref, not the user's possibly-dirty working tree); this is
///    the belt-and-braces verification.
/// 2. **Explicit-pathspec commit + pre-commit assertion** (`commit`) — stage exactly the intended
///    paths, assert the staged set equals them, and commit naming the pathspec explicitly. A bare
///    `git commit` (which commits the whole index) is never used.
///
/// The staged-set assertion is the root fix for the failure that motivated the tool: a per-repo loop
/// swept a *pre-staged* stray file into a PR. Here that file would show up in the staged set, fail
/// the assertion, and block the commit. (`assertClean` catches it even earlier.)
public struct SafeCommitter: Sendable {
    private let gateway: any GitGateway

    public init(gateway: any GitGateway) {
        self.gateway = gateway
    }

    /// Verify the worktree is a clean checkout. Call once at the ISOLATE step, before the cascade
    /// edits any files — afterwards the tree legitimately carries the intended changes.
    public func assertClean(_ worktree: WorktreeHandle, for package: PackageID) throws {
        let dirty = try gateway.uncommittedPaths(in: worktree)
        guard dirty.isEmpty else {
            throw AdReleaseError.worktreeNotClean(package, dirtyPaths: dirty.sorted())
        }
    }

    /// Stage exactly `paths`, assert the staged set matches them, then commit with an explicit
    /// pathspec. Throws — before any commit is made — if the staged set differs (e.g. a stray file
    /// was already in the index).
    public func commit(
        paths: [String],
        message: String,
        in worktree: WorktreeHandle,
        for package: PackageID
    ) throws {
        try gateway.stage(paths, in: worktree)
        let staged = try gateway.stagedPaths(in: worktree)
        try CommitGuard.assertStaged(staged, matches: Set(paths))
        // The commit names `paths` explicitly, so git commits *only* those even if something staged
        // another file in the window after the assertion. That explicit pathspec — not the
        // assertion — is the real backstop against a stray change; do not "simplify" it to a bare
        // `git commit`.
        try gateway.commit(message: message, pathspec: paths, in: worktree)
    }
}
