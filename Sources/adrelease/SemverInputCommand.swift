import AdReleaseKit
import AdReleaseLive
import ArgumentParser
import Foundation

/// Emit the `SemverDecisionInput` for one seed as JSON — the source diff (budgeted) and the
/// deterministic API-breakage verdict the skill reasons over to pick a level. Read-only; the model
/// call happens in the skill, not here.
struct SemverInputCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "semver-input",
        abstract: "Emit the semver decision input (diff + API-breakage verdict) for one seed, as JSON.")

    @Option(name: .long, help: ArgumentHelp("The seed package whose level is being decided.", valueName: "package-id"))
    var seed: String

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
        let managed = try LiveManifestProvider(
            configPath: try resolveConfigPath(config), checkoutRoot: root).managedPackages()
        guard managed.packageIDs.contains(id) else {
            throw AdReleaseError.unknownSeed(id, known: managed.packageIDs.sorted())
        }
        guard let baseline = try LiveBaselineTagSource(checkoutRoot: root).latestTag(for: id) else {
            throw ValidationError(
                "'\(seed)' has no released tag to diff against — it would be a first release; "
                    + "decide its initial version directly rather than via semver-input.")
        }
        let input = try CheckoutRootSemverInputProvider(checkoutRoot: root)
            .input(for: id, baselineTag: baseline.name)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(data: try encoder.encode(input), encoding: .utf8) ?? "{}")
    }
}
