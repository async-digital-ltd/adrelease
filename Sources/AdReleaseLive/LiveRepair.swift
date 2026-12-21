import AdReleaseKit
import Foundation

/// The production `NodeRepairing`: assembles a `CompileRepairLoop` bound to this node's worktree — a
/// worktree-scoped verifier and workspace plus the injected model repairer (the deterministic
/// `StubCompileRepairer` when no model is wired, which simply concedes, so the cascade halts cleanly
/// rather than tagging a broken node). Only fires on a post-major-bump VERIFY failure; the caret
/// acceptance chain never reaches it.
public struct LiveNodeRepairing: NodeRepairing {
    private let repairer: any CompileRepairer
    private let maxAttempts: Int

    public init(repairer: any CompileRepairer = StubCompileRepairer(), maxAttempts: Int = 3) {
        self.repairer = repairer
        self.maxAttempts = maxAttempts
    }

    public func repair(
        node: PackageID,
        apiDiff: DependencyAPIDiff,
        initialFailures: [BuildFailure],
        in worktree: WorktreeHandle
    ) async -> RepairLoopResult {
        let loop = CompileRepairLoop(
            repairer: repairer,
            verifier: LiveRepairVerifier(worktreePath: worktree.path),
            workspace: LiveRepairWorkspace(worktreePath: worktree.path),
            maxAttempts: maxAttempts)
        return await loop.run(
            node: node, apiDiff: apiDiff, initialFailures: initialFailures, abandonedDownstream: [])
    }
}

/// Re-VERIFY a node's worktree for the repair loop — the same build+test as `LiveNodeVerifying`,
/// reduced to the repair loop's `VerifyOutcome` (it does its own halt/stage handling).
struct LiveRepairVerifier: NodeVerifier {
    let worktreePath: String

    func verify(_ node: PackageID) async throws -> VerifyOutcome {
        let result = Verifier().verify(packagePath: worktreePath)
        guard result.passed else {
            return .failed(failures: BuildFailureParser.parse(result.combinedLog, relativeTo: worktreePath))
        }
        return .passed
    }
}

/// The repair loop's `RepairWorkspace`, editing files inside the node's worktree. `restore` reverts to
/// the **post-staging** baseline (propagation + CHANGELOG already applied), not to `origin/main`: it
/// remembers each file's contents the first time the loop touches it and rewrites those on restore, so
/// a halted repair leaves the staged release diff intact for the next node's resume but undoes every
/// failed edit. An actor because the loop snapshots/applies/restores across `await`s.
actor LiveRepairWorkspace: RepairWorkspace {
    private let worktreePath: String
    /// repo-relative path → contents at the moment the loop first saw it (the post-staging baseline).
    private var baseline: [String: String] = [:]

    init(worktreePath: String) {
        self.worktreePath = worktreePath
    }

    func snapshotFiles(_ paths: [String], in node: PackageID) async throws -> [RepairableFile] {
        try paths.map { path in
            let contents = try readFile(path, node: node)
            if baseline[path] == nil { baseline[path] = contents }
            return RepairableFile(path: path, contents: contents)
        }
    }

    func apply(_ edits: [SourceEdit], in node: PackageID) async throws {
        // Group by file; remember the pre-edit baseline; apply exact-once replacements. A non-unique or
        // absent `oldString` aborts the whole apply (the loop treats it as a failed attempt).
        var byFile: [String: [SourceEdit]] = [:]
        for edit in edits { byFile[edit.path, default: []].append(edit) }
        for (path, fileEdits) in byFile {
            var text = try readFile(path, node: node)
            if baseline[path] == nil { baseline[path] = text }
            for edit in fileEdits {
                guard replaceExactlyOnce(&text, edit.oldString, with: edit.newString) else {
                    throw AdReleaseError.repairEditUnappliable(
                        node: node, path: path, detail: "oldString absent or not unique")
                }
            }
            try write(text, to: path, node: node)
        }
    }

    func restore(_ node: PackageID) async throws {
        for (path, contents) in baseline {
            try? write(contents, to: path, node: node)
        }
    }

    // MARK: - File IO

    /// The file at `path`, refusing any path outside the worktree: one with a `..` step, or one that
    /// leaves through a symbolic link.
    private func fileURL(_ path: String, node: PackageID) throws -> URL {
        let root = URL(fileURLWithPath: worktreePath).resolvingSymlinksInPath().path
        let url = URL(fileURLWithPath: worktreePath + "/" + path).resolvingSymlinksInPath()
        guard !path.split(separator: "/").contains(".."), url.path.hasPrefix(root + "/") else {
            throw AdReleaseError.repairEditUnappliable(node: node, path: path, detail: "outside the worktree")
        }
        return url
    }

    private func readFile(_ path: String, node: PackageID) throws -> String {
        let url = try fileURL(path, node: node)
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw AdReleaseError.repairEditUnappliable(node: node, path: path, detail: "unreadable: \(error)")
        }
    }

    private func write(_ text: String, to path: String, node: PackageID) throws {
        try text.write(to: fileURL(path, node: node), atomically: true, encoding: .utf8)
    }

    /// Replace the single occurrence of `old` in `text`, or return false if it is absent or appears
    /// more than once — the blast-radius guard the `RepairProposal` schema promises.
    private func replaceExactlyOnce(_ text: inout String, _ old: String, with new: String) -> Bool {
        guard !old.isEmpty, let first = text.range(of: old) else { return false }
        if text.range(of: old, range: first.upperBound..<text.endIndex) != nil { return false }
        text.replaceSubrange(first, with: new)
        return true
    }
}
