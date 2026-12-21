import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Exercises `LiveGitGateway` + `SafeCommitter` against a real, throwaway git repository — the only
/// way to validate the actual `git` invocations and porcelain parsing (the unit tests cover the
/// logic with a fake). Each test builds and tears down its own temp repo.
@Suite("LiveGitGateway integration")
struct LiveGitGatewayIntegrationTests {
    /// Fixture setup and inspection run through `FixtureGit`, isolated from the machine's git
    /// config. The gateway under test runs its own git with the inherited environment.
    @discardableResult
    private func git(_ arguments: [String], in directory: String) throws -> String {
        try FixtureGit.run(arguments, in: directory)
    }

    private func writeFile(_ path: String, _ contents: String) {
        FileManager.default.createFile(atPath: path, contents: Data(contents.utf8))
    }

    /// A fresh repo on `main` with a single seed commit and a configured identity.
    private func makeRepo() throws -> String {
        let base = NSTemporaryDirectory() + "adrelease-git-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: base)
        try git(["config", "user.email", "test@example.com"], in: base)
        try git(["config", "user.name", "adrelease test"], in: base)
        writeFile(base + "/README.md", "seed\n")
        try git(["add", "README.md"], in: base)
        try git(["commit", "-q", "-m", "seed"], in: base)
        return base
    }

    @Test("Provisions a worktree, then SafeCommitter commits exactly the intended file")
    func realCleanCommit() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }

        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        let committer = SafeCommitter(gateway: gateway)

        // A fresh worktree is clean.
        try committer.assertClean(handle, for: "demo")

        // Edit a file and commit it through the safe path.
        writeFile(handle.path + "/CHANGELOG.md", "v1\n")
        try committer.commit(paths: ["CHANGELOG.md"], message: "Add changelog", in: handle, for: "demo")

        let log = try git(["log", "--oneline", "-1", "--name-only"], in: handle.path)
        #expect(log.contains("Add changelog"))
        #expect(log.contains("CHANGELOG.md"))
        try gateway.removeWorktree(handle)
    }

    @Test("Refuses a container that holds real checkouts, and leaves the checkout alone")
    func refusesToReplaceARealCheckout() throws {
        let packages = NSTemporaryDirectory() + "adrelease-packages-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: packages, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: packages) }
        let checkout = packages + "/demo"
        try FileManager.default.moveItem(atPath: makeRepo(), toPath: checkout)
        writeFile(checkout + "/unsaved.txt", "work that is not committed\n")

        let gateway = LiveGitGateway(repositoryPath: checkout, worktreeContainer: packages)
        #expect(throws: AdReleaseError.self) {
            try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        }
        #expect(FileManager.default.fileExists(atPath: checkout + "/unsaved.txt"))
    }

    @Test("provisionCleanWorktree is idempotent — a leftover worktree from a killed run is reclaimed")
    func realIdempotentProvisioning() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }

        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        // First provision, then DON'T tear down — simulates a SIGKILL that skipped the teardown defer.
        let first = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        #expect(FileManager.default.fileExists(atPath: first.path))

        // A second provision to the same registered path must succeed (prune + remove + re-add), not throw.
        let second = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        #expect(second.path == first.path)
        #expect(FileManager.default.fileExists(atPath: second.path))
        try gateway.removeWorktree(second)
    }

    @Test("A pre-staged stray file blocks the commit; HEAD is unchanged")
    func realStrayStagedFileRejected() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }

        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        let committer = SafeCommitter(gateway: gateway)

        // Seed an unrelated staged file directly in the worktree.
        writeFile(handle.path + "/stray.txt", "oops\n")
        try git(["add", "stray.txt"], in: handle.path)

        // assertClean catches it immediately…
        #expect(throws: AdReleaseError.self) {
            try committer.assertClean(handle, for: "demo")
        }

        // …and even if that were skipped, the staged-set guard blocks the commit.
        writeFile(handle.path + "/CHANGELOG.md", "v1\n")
        #expect(throws: AdReleaseError.self) {
            try committer.commit(paths: ["CHANGELOG.md"], message: "Add changelog", in: handle, for: "demo")
        }

        // Nothing new was committed — HEAD is still the single seed commit.
        let log = try git(["log", "--oneline"], in: handle.path)
        #expect(log.split(separator: "\n").count == 1)
        try gateway.removeWorktree(handle)
    }

    @Test("A staged rename is reported as the new path, not git's ` -> ` arrow form")
    func realRenameParsedCleanly() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }
        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        defer { try? gateway.removeWorktree(handle) }

        try git(["mv", "README.md", "DOCS.md"], in: handle.path)
        let dirty = try gateway.uncommittedPaths(in: handle)
        #expect(dirty == ["DOCS.md"])  // new path only; source consumed, no " -> " garbage
        #expect(!dirty.contains { $0.contains("->") })
        #expect(throws: AdReleaseError.self) {
            try SafeCommitter(gateway: gateway).assertClean(handle, for: "demo")
        }
    }

    @Test("A filename with spaces and non-ASCII commits without a false guard rejection")
    func realSpacedUnicodeFilenameCommit() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }
        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        defer { try? gateway.removeWorktree(handle) }

        // Default porcelain would C-quote this path; with `-z` the staged set matches the pathspec.
        let name = "Café Release Notes.md"
        writeFile(handle.path + "/" + name, "v1\n")
        try SafeCommitter(gateway: gateway).commit(
            paths: [name], message: "Add notes", in: handle, for: "demo")
        let log = try git(["log", "--oneline", "-1", "--name-only", "-z"], in: handle.path)
        #expect(log.contains(name))
    }

    @Test("An untracked stray file is caught by the fresh-worktree precondition")
    func realUntrackedStrayRejected() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }
        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        defer { try? gateway.removeWorktree(handle) }

        // Left untracked (never `git add`-ed) — porcelain reports it as `?? stray.txt`.
        writeFile(handle.path + "/stray.txt", "oops\n")
        #expect(try gateway.uncommittedPaths(in: handle) == ["stray.txt"])
        #expect(throws: AdReleaseError.self) {
            try SafeCommitter(gateway: gateway).assertClean(handle, for: "demo")
        }
    }

    @Test("tag creates a tag; re-tagging the same name fails loudly (the reconcile contract relies on this)")
    func realTagIsStrictOnDuplicate() throws {
        let repo = try makeRepo()
        let container = repo + "-wt"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: repo)
            try? FileManager.default.removeItem(atPath: container)
        }
        let gateway = LiveGitGateway(repositoryPath: repo, worktreeContainer: container)
        let handle = try gateway.provisionCleanWorktree(for: "demo", fromRef: "main")
        defer { try? gateway.removeWorktree(handle) }

        try gateway.tag("1.3.0", in: handle)
        #expect(try git(["tag", "-l", "1.3.0"], in: handle.path).contains("1.3.0"))
        // A fresh run that did not reconcile would hit this — it must throw, not silently move the tag.
        #expect(throws: AdReleaseError.self) {
            try gateway.tag("1.3.0", in: handle)
        }
    }
}
