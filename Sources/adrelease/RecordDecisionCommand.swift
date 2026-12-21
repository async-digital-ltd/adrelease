import AdReleaseKit
import AdReleaseLive
import ArgumentParser
import Foundation

/// The model's proposed level, as a CLI argument. A CLI-local enum so `SemverLevel` (in the
/// Foundation-free engine) needn't know about ArgumentParser.
enum LevelArgument: String, ExpressibleByArgument, CaseIterable {
    case patch, minor, major
    var level: SemverLevel {
        switch self {
        case .patch: return .patch
        case .minor: return .minor
        case .major: return .major
        }
    }
}

/// Compose a model's semver verdict through the deterministic floor and record the result for a later
/// `execute --decisions`. The floor is applied here (`SemverFloor.compose`), so a model can raise the
/// level above an API-breakage floor but never sink below it — the recorded decision is already safe.
struct RecordDecisionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record-decision",
        abstract: "Compose a model's semver verdict through the floor and record it for `execute`.")

    @Option(name: .long, help: ArgumentHelp("The seed the verdict is for.", valueName: "package-id"))
    var seed: String

    @Option(name: .long, help: "The model's proposed level (the engine raises it to the digester floor if needed).")
    var level: LevelArgument

    @Option(name: .long, help: "Keep-a-Changelog entry body the model drafted.")
    var changelog: String

    @Option(name: .long, help: "One-line justification for the level.")
    var rationale: String

    @Option(name: .long, help: "Path to the decisions file `execute --decisions` will read.")
    var decisions: String

    @Option(name: .long, help: configOptionHelp)
    var config: String?

    @Option(
        name: .long,
        help: "Directory containing the managed package checkouts. Defaults to $ADRELEASE_CHECKOUT_ROOT.")
    var checkoutRoot: String?

    func run() throws {
        guard let root = checkoutRoot ?? ProcessInfo.processInfo.environment["ADRELEASE_CHECKOUT_ROOT"] else {
            throw ValidationError("Set --checkout-root or the ADRELEASE_CHECKOUT_ROOT environment variable.")
        }
        let id = PackageID(seed)
        // Fail loudly on a mistyped seed at record time, rather than orphaning a decision `execute` (which
        // goes through the managed set) will never look up.
        let managed = try LiveManifestProvider(
            configPath: try resolveConfigPath(config), checkoutRoot: root).managedPackages()
        guard managed.packageIDs.contains(id) else {
            throw AdReleaseError.unknownSeed(id, known: managed.packageIDs.sorted())
        }
        guard let baseline = try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: id) else {
            throw ValidationError("'\(seed)' has no released tag — record a first-release version directly.")
        }
        // Re-derive the input so the floor is computed from the live digester, not trusted from the caller.
        let input = try CheckoutRootSemverInputProvider(checkoutRoot: root)
            .input(for: id, baselineTag: baseline.name)
        let verdict = SemverModelVerdict(proposedLevel: level.level, changelog: changelog, rationale: rationale)
        let decision = SemverFloor.compose(verdict: verdict, input: input)

        let store = SemverDecisionStore()
        var recorded = try store.load(path: decisions)
        recorded.record(id, decision)
        try store.save(recorded, path: decisions)

        let forced = decision.levelWasForcedByAPIBreakage ? " (raised to major by the API digester)" : ""
        print("recorded \(seed): \(decision.level.rawValue)\(forced)")
    }
}
