import AdReleaseKit
import Foundation
import Testing

@testable import AdReleaseLive

/// `LiveRepairWorkspace` writes to disk, so it must refuse a path outside its worktree, however the
/// path gets there. Each test uses its own temporary folder.
@Suite("Live repair workspace")
struct LiveRepairWorkspaceTests {
    /// A folder with a `worktree` inside it and a file beside that worktree.
    private func makeFolder() throws -> (base: String, worktree: String, outside: String) {
        let base = NSTemporaryDirectory() + "adrelease-repair-" + UUID().uuidString
        let worktree = base + "/worktree"
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        let outside = base + "/outside.swift"
        try "old".write(toFile: outside, atomically: true, encoding: .utf8)
        try "old".write(toFile: worktree + "/Inside.swift", atomically: true, encoding: .utf8)
        return (base, worktree, outside)
    }

    @Test("Edits a file inside the worktree, and restore puts it back")
    func editsInside() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(atPath: folder.base) }
        let workspace = LiveRepairWorkspace(worktreePath: folder.worktree)

        try await workspace.apply([SourceEdit(path: "Inside.swift", oldString: "old", newString: "new")], in: "demo")
        #expect(try String(contentsOfFile: folder.worktree + "/Inside.swift", encoding: .utf8) == "new")

        try await workspace.restore("demo")
        #expect(try String(contentsOfFile: folder.worktree + "/Inside.swift", encoding: .utf8) == "old")
    }

    @Test("Refuses a path that climbs out of the worktree")
    func refusesParentPath() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(atPath: folder.base) }
        let workspace = LiveRepairWorkspace(worktreePath: folder.worktree)

        await #expect(throws: AdReleaseError.self) {
            try await workspace.apply(
                [SourceEdit(path: "../outside.swift", oldString: "old", newString: "new")], in: "demo")
        }
        #expect(try String(contentsOfFile: folder.outside, encoding: .utf8) == "old")
    }

    @Test("Refuses a path that leaves the worktree through a symbolic link")
    func refusesLinkedFolder() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(atPath: folder.base) }
        try FileManager.default.createSymbolicLink(
            atPath: folder.worktree + "/linked", withDestinationPath: folder.base)
        let workspace = LiveRepairWorkspace(worktreePath: folder.worktree)

        await #expect(throws: AdReleaseError.self) {
            try await workspace.apply(
                [SourceEdit(path: "linked/outside.swift", oldString: "old", newString: "new")], in: "demo")
        }
        #expect(try String(contentsOfFile: folder.outside, encoding: .utf8) == "old")
    }
}
