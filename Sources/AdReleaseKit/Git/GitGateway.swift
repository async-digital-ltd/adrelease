/// The git operations the cascade needs, as a seam so the bug-prevention logic (`SafeCommitter`)
/// is unit-testable with a fake — no real repository required. `AdReleaseLive.LiveGitGateway`
/// implements it against the `git` CLI.
///
/// Note there is deliberately no "commit everything" or bare-commit operation: every commit goes
/// through `commit(message:pathspec:in:)` with an explicit pathspec, and `SafeCommitter` is the only
/// intended caller.
///
/// All pathspecs passed in (`stage`, `commit`) and reported out (`uncommittedPaths`, `stagedPaths`)
/// are **repo-relative, in git's normal form** (no `./` prefix, no absolute paths) — `CommitGuard`
/// compares them by set equality, so the representations must match.
public protocol GitGateway: Sendable {
    /// Provision a fresh worktree for `package`, checked out at `ref` (e.g. `origin/main`).
    func provisionCleanWorktree(for package: PackageID, fromRef ref: String) throws -> WorktreeHandle
    /// Paths with any uncommitted change (staged or unstaged). Empty means the worktree is clean.
    func uncommittedPaths(in worktree: WorktreeHandle) throws -> [String]
    /// Stage exactly these pathspecs.
    func stage(_ pathspec: [String], in worktree: WorktreeHandle) throws
    /// The set of currently-staged (cached) paths.
    func stagedPaths(in worktree: WorktreeHandle) throws -> Set<String>
    /// Commit the staged index, naming the pathspec explicitly. Never a bare `git commit`.
    func commit(message: String, pathspec: [String], in worktree: WorktreeHandle) throws
    /// Push the worktree's HEAD to a branch on origin, creating it or fast-forwarding an existing one
    /// (no `--force`, so a diverged remote branch fails loudly rather than being clobbered). Used to
    /// open a PR; the branch name must match the `--head` later passed to the PR publisher.
    func pushBranch(_ name: String, in worktree: WorktreeHandle) throws
    /// Create a lightweight tag at the worktree's HEAD. Bare semver name (e.g. "1.6.0"), no `v`. Fails
    /// if the tag already exists — callers resuming a cascade MUST check `remoteTagExists` first and
    /// reconcile the ledger rather than re-cutting a published tag.
    func tag(_ name: String, in worktree: WorktreeHandle) throws
    /// Push a tag to origin. Externally visible and effectively irreversible once fetched.
    func pushTag(_ name: String, in worktree: WorktreeHandle) throws
    /// Whether a tag of this name already exists on origin — the authoritative "this node was already
    /// released" signal, used at resume entry to close the kill-before-ledger-write window.
    func remoteTagExists(_ name: String, in worktree: WorktreeHandle) throws -> Bool
    /// Tear the worktree down.
    func removeWorktree(_ worktree: WorktreeHandle) throws
}
