import AdReleaseKit

public enum LedgerResumeError: Error, Equatable, CustomStringConvertible {
    case planMismatch(path: String)
    case seedMismatch(path: String, original: [PackageID], requested: [PackageID])

    public var description: String {
        switch self {
        case .planMismatch(let path):
            return "Ledger at \(path) was started from a different plan (the graph moved). "
                + "Use a different --ledger path to start fresh; retain this ledger for recovery."
        case .seedMismatch(let path, let original, let requested):
            return "Ledger at \(path) has an interrupted run for seeds \(original), "
                + "not \(requested). Re-run with the original --seed set to recover it, "
                + "or use a different --ledger path for a separate release."
        }
    }
}

/// The durable execute lifecycle shared by the CLI and tests: recover interrupted cascades, record
/// progress before advancing, and retire completed runs so later releases always start fresh.
public struct CascadeRunner: Sendable {
    private let executor: CascadeExecutor

    public init(executor: CascadeExecutor) {
        self.executor = executor
    }

    public func execute(
        plan: ReleasePlan,
        ledgerPath: String,
        using provider: any ManifestProvider
    ) async throws -> CascadeReport {
        let store = LedgerStore()
        let ledger = try resolveLedger(store: store, path: ledgerPath, plan: plan, using: provider)
        let report = try await executor.execute(plan: plan, ledger: ledger) { updated in
            try LedgerStore().save(updated, path: ledgerPath)
        }
        if report.didComplete {
            try store.retire(path: ledgerPath)
        } else {
            try store.save(report.ledger, path: ledgerPath)
        }
        return report
    }

    private func resolveLedger(
        store: LedgerStore,
        path: String,
        plan: ReleasePlan,
        using provider: any ManifestProvider
    ) throws -> ResumeLedger {
        let fresh = ResumeLedger(planDigest: plan.generatedFromManifestDigest, seeds: plan.seeds)
        guard let existing = try store.load(path: path) else { return fresh }
        guard existing.matches(planDigest: plan.generatedFromManifestDigest) else {
            throw LedgerResumeError.planMismatch(path: path)
        }

        let sameSeeds = Set(existing.seeds) == Set(plan.seeds)
        // Older versions left completed ledgers on disk. This also handles a kill after the final
        // node's durable write but before retirement. With changed seeds, test the ORIGINAL affected
        // set: all nodes in the newly requested (possibly smaller) plan being done proves nothing.
        let originalPlan = sameSeeds ? plan : try Planner.plan(seeds: existing.seeds, using: provider)
        if existing.pendingNodes(inTopoOrder: originalPlan.affectedIDs).isEmpty {
            try store.retire(path: path)
            return fresh
        }
        guard sameSeeds else {
            throw LedgerResumeError.seedMismatch(
                path: path, original: existing.seeds, requested: plan.seeds)
        }
        return existing
    }
}
