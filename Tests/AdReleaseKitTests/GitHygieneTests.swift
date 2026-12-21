import AdReleaseKit
import Testing

@Suite("Git hygiene")
struct SafeCommitterTests {
    private func worktree() -> WorktreeHandle {
        WorktreeHandle(package: "network-kit", path: "/fake/network-kit")
    }

    @Test("A clean worktree stages exactly the pathspec and commits once")
    func cleanCommit() throws {
        let gateway = FakeGitGateway()
        let committer = SafeCommitter(gateway: gateway)
        try committer.commit(
            paths: ["Package.swift", "Package.resolved"],
            message: "Bump telemetry-kit",
            in: worktree(),
            for: "network-kit")
        #expect(gateway.commits.count == 1)
        #expect(gateway.commits.first?.pathspec == ["Package.swift", "Package.resolved"])
        #expect(gateway.stageCalls == [["Package.swift", "Package.resolved"]])
    }

    @Test("The fresh-worktree precondition rejects a worktree with uncommitted changes")
    func assertCleanRejectsDirtyWorktree() {
        let gateway = FakeGitGateway(uncommitted: ["stray.txt"])
        let committer = SafeCommitter(gateway: gateway)
        #expect(throws: AdReleaseError.self) {
            try committer.assertClean(worktree(), for: "network-kit")
        }
    }

    @Test("Acceptance: a worktree seeded with an unrelated staged file is rejected before any commit")
    func unrelatedStagedFileRejected() {
        // A stray file is already in the index; after staging the intended path, the staged set no
        // longer matches the intended pathspec, so the guard blocks the commit.
        let gateway = FakeGitGateway(initialStaged: ["stray.txt"])
        let committer = SafeCommitter(gateway: gateway)
        #expect(throws: AdReleaseError.self) {
            try committer.commit(
                paths: ["Package.swift"], message: "Bump", in: worktree(), for: "network-kit")
        }
        #expect(gateway.commits.isEmpty)  // never reached a commit
    }

    @Test("The pre-commit guard blocks a commit when staging surfaces more than intended")
    func guardBlocksContaminatedStage() {
        // Precondition passes (clean), but the staged set comes back with an extra path.
        let gateway = FakeGitGateway(stagedOverride: ["Package.swift", "secrets.env"])
        let committer = SafeCommitter(gateway: gateway)
        #expect(throws: AdReleaseError.self) {
            try committer.commit(
                paths: ["Package.swift"], message: "Bump", in: worktree(), for: "network-kit")
        }
        #expect(gateway.commits.isEmpty)
    }
}

@Suite("Commit guard")
struct CommitGuardTests {
    @Test("A matching staged set passes")
    func matches() throws {
        try CommitGuard.assertStaged(["a", "b"], matches: ["a", "b"])
    }

    @Test("An extra staged path is rejected")
    func extraRejected() {
        #expect(throws: AdReleaseError.self) {
            try CommitGuard.assertStaged(["a", "b", "c"], matches: ["a", "b"])
        }
    }

    @Test("A missing staged path is rejected")
    func missingRejected() {
        #expect(throws: AdReleaseError.self) {
            try CommitGuard.assertStaged(["a"], matches: ["a", "b"])
        }
    }
}
