import AdReleaseKit
import Foundation

/// The production `NodeVerifying`: build + test the worktree (via the merged `Verifier`), optionally
/// lint, and translate the result into the sequencer's outcome — parsing the build log into the
/// `[BuildFailure]` the repair seam consumes. Lint is the stage the `Verifier` deliberately defers
/// to the caller; it is opt-in (`runLint`) and skipped when the repo wires no `Scripts/swiftlint.sh`, so a
/// missing lint tool never blocks a release — only a present-and-failing lint does.
public struct LiveNodeVerifying: NodeVerifying {
    private let runLint: Bool

    public init(runLint: Bool = false) {
        self.runLint = runLint
    }

    public func verify(in worktree: WorktreeHandle) throws -> NodeVerifyOutcome {
        let result = Verifier().verify(packagePath: worktree.path)
        if let stage = result.failedStage {
            return .failed(
                stage: stage,
                failures: BuildFailureParser.parse(result.combinedLog, relativeTo: worktree.path),
                log: result.combinedLog)
        }
        if runLint, let lintFailure = lintFailure(in: worktree) {
            return lintFailure
        }
        return .passed
    }

    private func lintFailure(in worktree: WorktreeHandle) -> NodeVerifyOutcome? {
        let script = worktree.path + "/Scripts/swiftlint.sh"
        guard FileManager.default.isExecutableFile(atPath: script) else { return nil }  // no lint wired → skip
        guard let result = try? Subprocess.run(script, []) else {
            return .failed(stage: .lint, failures: [], log: "could not launch \(script)")
        }
        guard result.terminationStatus != 0 else { return nil }
        let log = String((result.standardOutputText + "\n" + result.standardErrorText).suffix(4000))
        return .failed(stage: .lint, failures: BuildFailureParser.parse(log, relativeTo: worktree.path), log: log)
    }
}
