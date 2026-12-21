/// The deterministic bounded-retry loop — the heart of compile repair. The engine owns every verb (apply,
/// re-VERIFY, restore, halt); the model owns only "propose". Safety invariants:
///
/// 1. Each attempt builds from the same clean base (failed edits are rolled back before the next).
/// 2. Success keeps the worktree; every halt restores it — a halted node leaves no partial edits.
/// 3. A model/network throw is a *failed attempt*, never a crash and never a silent pass.
/// 4. A VERIFY *infrastructure* throw (not a compile error) halts the whole cascade.
/// 5. There is no success field on the model side: only `verifier.verify(...) == .passed` returns
///    `.repaired`. The model cannot talk the engine into tagging a broken package.
public struct CompileRepairLoop: Sendable {
    private let repairer: any CompileRepairer
    private let verifier: any NodeVerifier
    private let workspace: any RepairWorkspace
    public let maxAttempts: Int

    public init(
        repairer: any CompileRepairer,
        verifier: any NodeVerifier,
        workspace: any RepairWorkspace,
        maxAttempts: Int = 3
    ) {
        precondition(maxAttempts >= 1)
        self.repairer = repairer
        self.verifier = verifier
        self.workspace = workspace
        self.maxAttempts = maxAttempts
    }

    /// The per-run constants, so the inner helpers don't re-thread them.
    private struct RepairContext: Sendable {
        let node: PackageID
        let apiDiff: DependencyAPIDiff
        let abandonedDownstream: [PackageID]
    }

    /// The outcome of one attempt.
    private enum AttemptStep: Sendable {
        case repaired(Int)
        case halted(RepairHaltReport)
        /// A *real* attempt: edits applied and re-VERIFY failed. Loop again with the new failures.
        case verifyFailed(failures: [BuildFailure], newlyRejected: [SourceEdit], rationale: String)
        /// Edits couldn't be applied (non-unique/absent oldString, out-of-allow-list). No verify ran.
        case editRejected(newlyRejected: [SourceEdit], rationale: String)
        /// A no-op attempt (model throw or malformed proposal): loop again, unchanged but for rationale.
        case skipped(rationale: String)
    }

    /// Invoked by the sequencer ONLY when the post-major-propagation VERIFY of `node` failed. The caller passes
    /// that first failure set; `abandonedDownstream` is the topo tail the engine names so the halt
    /// report can say what got cut.
    public func run(
        node: PackageID,
        apiDiff: DependencyAPIDiff,
        initialFailures: [BuildFailure],
        abandonedDownstream: [PackageID]
    ) async -> RepairLoopResult {
        let context = RepairContext(node: node, apiDiff: apiDiff, abandonedDownstream: abandonedDownstream)
        var failures = initialFailures
        var rejected: [SourceEdit] = []
        var lastRationale = ""
        // True once at least one attempt actually applied edits and re-VERIFY ran — distinguishes
        // "tried real fixes, none compiled" (.exhausted) from "model never gave a usable proposal"
        // (.malformedProposals), so the halt report is honest about why.
        var hadRealAttempt = false

        for number in 1...maxAttempts {
            switch await attempt(number, context: context, failures: failures, rejected: rejected) {
            case let .repaired(used):
                return .repaired(attemptsUsed: used)
            case let .halted(report):
                return .halted(report)
            case let .verifyFailed(newFailures, newlyRejected, rationale):
                hadRealAttempt = true
                failures = newFailures
                rejected.append(contentsOf: newlyRejected)
                lastRationale = rationale
            case let .editRejected(newlyRejected, rationale):
                rejected.append(contentsOf: newlyRejected)
                lastRationale = rationale
            case let .skipped(rationale):
                lastRationale = rationale
            }
        }

        await safeRestore(context.node)  // idempotent belt-and-braces
        let reason: RepairHaltReport.Reason = hadRealAttempt ? .exhausted : .malformedProposals
        return .halted(makeHalt(context, reason, maxAttempts, failures, lastRationale))
    }

    private func attempt(
        _ number: Int,
        context: RepairContext,
        failures: [BuildFailure],
        rejected: [SourceEdit]
    ) async -> AttemptStep {
        let files: [RepairableFile]
        do {
            let paths = Array(Set(failures.map(\.file))).sorted()
            files = try await workspace.snapshotFiles(paths, in: context.node)
        } catch {
            await safeRestore(context.node)
            return .halted(
                makeHalt(context, .infrastructureFailed, number - 1, failures, "could not read source: \(error)"))
        }

        let request = RepairRequest(
            target: context.node, apiDiff: context.apiDiff, failures: failures, editableFiles: files,
            attempt: number, maxAttempts: maxAttempts, priorRejectedEdits: rejected)

        let proposal: RepairProposal
        do {
            proposal = try await repairer.proposeRepair(for: request)  // the ONLY model step
        } catch {
            return .skipped(rationale: "repairer threw: \(error)")
        }

        if proposal.isConcession {
            await safeRestore(context.node)
            return .halted(makeHalt(context, .conceded, number, failures, proposal.rationale))
        }
        guard proposal.isActionable else {
            return .skipped(rationale: proposal.rationale)
        }

        // The model may only edit the files it was given. One edit to any other path refuses the whole
        // proposal, before anything is written.
        let editablePaths = Set(files.map(\.path))
        guard proposal.edits.allSatisfy({ editablePaths.contains($0.path) }) else {
            return .editRejected(newlyRejected: proposal.edits, rationale: proposal.rationale)
        }

        do {
            try await workspace.apply(proposal.edits, in: context.node)
        } catch {
            await safeRestore(context.node)
            return .editRejected(newlyRejected: proposal.edits, rationale: proposal.rationale)
        }

        do {
            switch try await verifier.verify(context.node) {
            case .passed:
                return .repaired(number)  // worktree kept — node is good to tag
            case let .failed(newFailures):
                await safeRestore(context.node)
                return .verifyFailed(
                    failures: newFailures, newlyRejected: proposal.edits, rationale: proposal.rationale)
            }
        } catch {
            await safeRestore(context.node)
            return .halted(
                makeHalt(context, .infrastructureFailed, number, failures, "verify infrastructure failed: \(error)"))
        }
    }

    private func safeRestore(_ node: PackageID) async {
        // A failed restore is ignored, but the halt still stands — we never proceed
        // to tag on a halt path.
        try? await workspace.restore(node)
    }

    private func makeHalt(
        _ context: RepairContext,
        _ reason: RepairHaltReport.Reason,
        _ attempts: Int,
        _ failures: [BuildFailure],
        _ rationale: String
    ) -> RepairHaltReport {
        RepairHaltReport(
            node: context.node, dependency: context.apiDiff.dependency,
            fromVersion: context.apiDiff.fromVersion, toVersion: context.apiDiff.toVersion,
            reason: reason, attemptsUsed: attempts, finalFailures: failures,
            lastRationale: rationale, abandonedDownstream: context.abandonedDownstream)
    }
}
