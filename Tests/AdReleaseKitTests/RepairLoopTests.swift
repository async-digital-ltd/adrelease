import AdReleaseKit
import Foundation
import Testing

// MARK: - In-memory collaborators

private struct ScriptedError: Error {}

/// Drives a scripted sequence of proposals; a `nil` entry throws (simulating a model/network error).
private struct ScriptedRepairer: CompileRepairer {
    let proposals: [RepairProposal?]
    func proposeRepair(for request: RepairRequest) async throws -> RepairProposal {
        guard let proposal = proposals[min(request.attempt - 1, proposals.count - 1)] else {
            throw ScriptedError()
        }
        return proposal
    }
}

private actor ScriptedVerifier: NodeVerifier {
    private let outcomes: [VerifyOutcome]
    private let throwsOnCall: Int?
    private(set) var callCount = 0

    init(_ outcomes: [VerifyOutcome], throwsOnCall: Int? = nil) {
        self.outcomes = outcomes
        self.throwsOnCall = throwsOnCall
    }

    func verify(_ node: PackageID) async throws -> VerifyOutcome {
        callCount += 1
        if callCount == throwsOnCall { throw ScriptedError() }
        return outcomes[min(callCount - 1, outcomes.count - 1)]
    }
}

private actor InMemoryWorkspace: RepairWorkspace {
    private var files: [String: String]
    private let original: [String: String]
    private(set) var applyCount = 0
    private(set) var restoreCount = 0

    init(files: [String: String]) {
        self.files = files
        self.original = files
    }

    func snapshotFiles(_ paths: [String], in node: PackageID) async throws -> [RepairableFile] {
        paths.compactMap { path in files[path].map { RepairableFile(path: path, contents: $0) } }
    }

    func apply(_ edits: [SourceEdit], in node: PackageID) async throws {
        applyCount += 1
        for edit in edits {
            guard let content = files[edit.path] else {
                throw AdReleaseError.repairEditUnappliable(node: node, path: edit.path, detail: "no such file")
            }
            let occurrences = content.components(separatedBy: edit.oldString).count - 1
            guard occurrences == 1 else {
                throw AdReleaseError.repairEditUnappliable(
                    node: node, path: edit.path, detail: "oldString occurs \(occurrences) time(s)")
            }
            files[edit.path] = content.replacingOccurrences(of: edit.oldString, with: edit.newString)
        }
    }

    func restore(_ node: PackageID) async throws {
        restoreCount += 1
        files = original
    }

    func contents(_ path: String) -> String? { files[path] }
}

// MARK: - Tests

@Suite("Compile repair loop")
struct CompileRepairLoopTests {
    private func diff() -> DependencyAPIDiff {
        DependencyAPIDiff(
            dependency: "files-kit",
            fromVersion: VersionFloor(major: 1, minor: 6, patch: 0),
            toVersion: VersionFloor(major: 2, minor: 0, patch: 0),
            changes: [APIChange(kind: .renamed, oldSymbol: "oldName()", newSymbol: "newName()")])
    }

    private func failure() -> BuildFailure {
        BuildFailure(file: "Sources/App/Call.swift", line: 3, message: "cannot find 'oldName' in scope")
    }

    @Test("Acceptance: a rename is repaired within the bound; the edit lands and the worktree is kept")
    func renameRepaired() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "oldName()"])
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(
                edits: [SourceEdit(path: "Sources/App/Call.swift", oldString: "oldName()", newString: "newName()")],
                concededUnfixable: false, rationale: "rename")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer, verifier: ScriptedVerifier([.passed]), workspace: workspace)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        #expect(result == .repaired(attemptsUsed: 1))
        #expect(await workspace.contents("Sources/App/Call.swift") == "newName()")
        #expect(await workspace.restoreCount == 0)  // success keeps the worktree
    }

    @Test("Acceptance: an unrepairable break concedes and halts cleanly, restoring the worktree")
    func concessionHalts() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "gone()"])
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(edits: [], concededUnfixable: true, rationale: "removed symbol, no replacement")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer, verifier: ScriptedVerifier([.failed(failures: [failure()])]), workspace: workspace)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()],
            abandonedDownstream: ["profile-kit"])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .conceded)
        #expect(report.attemptsUsed == 1)  // concession short-circuits the budget
        #expect(report.abandonedDownstream == ["profile-kit"])
        #expect(await workspace.restoreCount >= 1)
    }

    @Test("Exhaustion: a never-fixed break halts after maxAttempts, restoring each attempt")
    func exhaustionHalts() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "oldName()"])
        // Always proposes an applicable-but-wrong edit; verifier never passes.
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(
                edits: [SourceEdit(path: "Sources/App/Call.swift", oldString: "oldName()", newString: "wrong()")],
                concededUnfixable: false, rationale: "try")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer,
            verifier: ScriptedVerifier([.failed(failures: [failure()])]),
            workspace: workspace,
            maxAttempts: 3)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .exhausted)
        #expect(report.attemptsUsed == 3)
        #expect(await workspace.contents("Sources/App/Call.swift") == "oldName()")  // restored to base
    }

    @Test("A model throw is a consumed attempt, not a crash: throw then concede halts at attempt 2")
    func modelThrowConsumesAttempt() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "oldName()"])
        let repairer = ScriptedRepairer(proposals: [
            nil,  // attempt 1 throws
            RepairProposal(edits: [], concededUnfixable: true, rationale: "give up")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer, verifier: ScriptedVerifier([.failed(failures: [failure()])]), workspace: workspace)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .conceded)
        #expect(report.attemptsUsed == 2)
    }

    @Test("A VERIFY infrastructure throw aborts the cascade, never reporting repaired")
    func verifyInfraThrowAborts() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "oldName()"])
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(
                edits: [SourceEdit(path: "Sources/App/Call.swift", oldString: "oldName()", newString: "newName()")],
                concededUnfixable: false, rationale: "rename")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer, verifier: ScriptedVerifier([.passed], throwsOnCall: 1), workspace: workspace)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .infrastructureFailed)
        #expect(await workspace.restoreCount >= 1)
    }

    @Test("A model that only ever emits malformed (empty, non-conceded) proposals halts as malformedProposals")
    func malformedProposalsHalt() async throws {
        let workspace = InMemoryWorkspace(files: ["Sources/App/Call.swift": "oldName()"])
        // Empty edits + not conceded == malformed; the loop must not mis-report this as .exhausted.
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(edits: [], concededUnfixable: false, rationale: "shrug")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer,
            verifier: ScriptedVerifier([.failed(failures: [failure()])]),
            workspace: workspace,
            maxAttempts: 2)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .malformedProposals)
        #expect(report.attemptsUsed == 2)
    }

    @Test("An edit to a file the model was not given is refused before anything is written")
    func editOutsideTheGivenFilesIsRefused() async throws {
        let workspace = InMemoryWorkspace(files: [
            "Sources/App/Call.swift": "oldName()", "Package.swift": "untouched"
        ])
        let repairer = ScriptedRepairer(proposals: [
            RepairProposal(
                edits: [
                    SourceEdit(path: "Sources/App/Call.swift", oldString: "oldName()", newString: "newName()"),
                    SourceEdit(path: "Package.swift", oldString: "untouched", newString: "changed")
                ],
                concededUnfixable: false, rationale: "rename, and one more file")
        ])
        let loop = CompileRepairLoop(
            repairer: repairer, verifier: ScriptedVerifier([.passed]), workspace: workspace, maxAttempts: 2)

        let result = await loop.run(
            node: "files-trace", apiDiff: diff(), initialFailures: [failure()], abandonedDownstream: [])

        guard case let .halted(report) = result else {
            Issue.record("expected halt")
            return
        }
        #expect(report.reason == .malformedProposals)
        #expect(await workspace.applyCount == 0)
        #expect(await workspace.contents("Package.swift") == "untouched")
        #expect(await workspace.contents("Sources/App/Call.swift") == "oldName()")
    }

    @Test("The stub repairer concedes by default — the safe no-op")
    func stubConcedes() async throws {
        let request = RepairRequest(
            target: "x", apiDiff: diff(), failures: [failure()], editableFiles: [], attempt: 1, maxAttempts: 3)
        let proposal = try await StubCompileRepairer().proposeRepair(for: request)
        #expect(proposal.isConcession)
        #expect(proposal.edits.isEmpty)
    }
}

@Suite("Repair contract Codable")
struct RepairCodableTests {
    @Test("RepairProposal, RepairHaltReport, and DependencyAPIDiff round-trip")
    func roundTrips() throws {
        let proposal = RepairProposal(
            edits: [SourceEdit(path: "a.swift", oldString: "x", newString: "y")],
            concededUnfixable: false, rationale: "r")
        let report = RepairHaltReport(
            node: "n", dependency: "d",
            fromVersion: VersionFloor(major: 1, minor: 0, patch: 0),
            toVersion: VersionFloor(major: 2, minor: 0, patch: 0),
            reason: .exhausted, attemptsUsed: 3,
            finalFailures: [BuildFailure(file: "a.swift", line: 1, message: "boom")],
            lastRationale: "gave up", abandonedDownstream: ["e"])
        let diff = DependencyAPIDiff(
            dependency: "d", fromVersion: VersionFloor(major: 1, minor: 0, patch: 0),
            toVersion: VersionFloor(major: 2, minor: 0, patch: 0))

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(try decoder.decode(RepairProposal.self, from: encoder.encode(proposal)) == proposal)
        #expect(try decoder.decode(RepairHaltReport.self, from: encoder.encode(report)) == report)
        let decodedDiff = try decoder.decode(DependencyAPIDiff.self, from: encoder.encode(diff))
        #expect(decodedDiff == diff)
        #expect(decodedDiff.isBlind)  // no changes, no interface text
    }

    @Test("The repair schema is valid JSON requiring edits, concededUnfixable, rationale")
    func schemaShape() throws {
        let object = try JSONSerialization.jsonObject(with: Data(RepairProposalSchema.json.utf8)) as? [String: Any]
        let required = try #require(object?["required"] as? [String])
        #expect(Set(required) == ["edits", "concededUnfixable", "rationale"])
    }
}
