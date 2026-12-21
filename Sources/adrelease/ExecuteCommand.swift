import AdReleaseKit
import AdReleaseLive
import ArgumentParser
import Foundation

/// Phase 2: run the cascade. Plans the seeds, then walks the affected set in topological order,
/// releasing each node (tag + propagate + PR) via the live engine and persisting the resume ledger
/// after every node. Refuses a plan with a structural blocker. Resumes automatically from an existing
/// interrupted ledger that matches the current graph and seeds. Completed ledgers are retired.
///
/// This mutates external state (tags, PRs). The approval gate that *guards* it is the release skill's job;
/// run directly only when you have already decided to release (or against a scratch chain).
struct ExecuteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "execute",
        abstract: "Run the release cascade for one or more seeds (tags + PRs; mutates external state).")

    @Option(
        name: .long,
        help: ArgumentHelp("A seed package whose source changed. Repeat for multiple.", valueName: "package-id"))
    var seed: [String] = []

    @Option(name: .long, help: configOptionHelp)
    var config: String?

    @Option(
        name: .long,
        help: "Directory containing the managed package checkouts. Defaults to $ADRELEASE_CHECKOUT_ROOT.")
    var checkoutRoot: String?

    @Option(
        name: .long,
        help: ArgumentHelp(
            "Folder for temporary worktrees. <folder>/<package> is deleted first, so never use the folder "
                + "that holds your packages. Defaults to a temp dir."))
    var worktreeContainer: String?

    @Option(
        name: .long,
        help: "Resume-ledger path (removed after success). Defaults to a temp path keyed on the plan digest.")
    var ledger: String?

    @Option(name: .long, help: "Max compile-repair attempts per node after a major-bump break.")
    var repairAttempts: Int = 3

    @Flag(name: .long, help: "Run the repo's Scripts/swiftlint.sh as a verification stage (halts on failure).")
    var lint = false

    @Flag(
        name: .long,
        help: "With no model, auto-emit a patch for a clean digester run (CI). Default: a clean run halts.")
    var autoPatch = false

    @Option(
        name: .long,
        help: ArgumentHelp(
            "Decisions file from `record-decision` (the model-seam bridge). When set, seed levels come "
                + "from it; otherwise the no-model fallback decides (see --auto-patch)."))
    var decisions: String?

    @Option(name: .long, help: "The git ref worktrees are provisioned from.")
    var baseRef = "origin/main"

    @Option(name: .long, help: "The branch pull requests target.")
    var prBase = "main"

    func run() async throws {
        guard !seed.isEmpty else {
            throw ValidationError("Provide at least one --seed.")
        }
        guard repairAttempts >= 1 else {
            throw ValidationError("--repair-attempts must be 1 or more.")
        }
        guard let root = checkoutRoot ?? ProcessInfo.processInfo.environment["ADRELEASE_CHECKOUT_ROOT"] else {
            throw ValidationError("Set --checkout-root or the ADRELEASE_CHECKOUT_ROOT environment variable.")
        }
        let configPath = try resolveConfigPath(config)
        let seeds = seed.map { PackageID($0) }

        let provider = LiveManifestProvider(configPath: configPath, checkoutRoot: root)
        let plan = try Planner.plan(seeds: seeds, using: provider)

        guard !plan.hasStructuralBlocker else {
            print(PlanRenderer.text(plan))
            print("\nRefusing to execute: structural blocker(s) present (see above). Resolve them first.")
            throw ExitCode.failure
        }

        let ledgerPath = ledger ?? Self.defaultLedgerPath(digest: plan.generatedFromManifestDigest)
        let container = worktreeContainer ?? NSTemporaryDirectory() + "adrelease-worktrees"

        // The semver seam: recorded model decisions (the bridge) when a decisions file is given,
        // otherwise the deterministic no-model fallback.
        let decider: any SemverDecider
        if let decisions {
            let recorded: SemverDecisions
            do {
                recorded = try SemverDecisionStore().load(path: decisions)
            } catch {
                throw ValidationError("Decisions file at \(decisions) is not valid adrelease decisions JSON: \(error)")
            }
            decider = RecordedSemverDecider(recorded)
        } else {
            decider = FallbackSemverDecider(autoPatchOnCleanRun: autoPatch)
        }

        let executor = CascadeExecutor(
            versionPlanner: LiveVersionPlanner(
                baselineSource: LiveBaselineTagSource(checkoutRoot: root),
                inputProvider: CheckoutRootSemverInputProvider(checkoutRoot: root),
                decider: decider),
            releaser: LiveNodeReleaser(
                checkoutRoot: root, worktreeContainer: container, configPath: configPath,
                maxRepairAttempts: repairAttempts, runLint: lint, baseRef: baseRef, pullRequestBase: prBase))

        let report = try await CascadeRunner(executor: executor).execute(
            plan: plan, ledgerPath: ledgerPath, using: provider)

        print(ExecuteRenderer.text(report, ledgerPath: ledgerPath))
        if !report.didComplete {
            throw ExitCode.failure
        }
    }

    /// A stable temp path so a re-run with the same plan finds the same ledger. The digest is reduced to
    /// filename-safe characters.
    static func defaultLedgerPath(digest: String) -> String {
        let safe = String(digest.map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
        return NSTemporaryDirectory() + "adrelease-\(safe).ledger.json"
    }
}
