import ArgumentParser
import Foundation

@main
struct AdReleaseCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "adrelease",
        abstract: "Dependency-graph-aware SwiftPM release coordinator.",
        subcommands: [PlanCommand.self, SemverInputCommand.self, RecordDecisionCommand.self, ExecuteCommand.self])
}

/// Resolves the managed-packages config path: `--config` wins, then `$ADRELEASE_CONFIG` (mirroring
/// the `--checkout-root` / `$ADRELEASE_CHECKOUT_ROOT` pair). The tool deliberately ships no default
/// config — the consuming project owns its own managed-packages.json (see README § Tell it
/// about your packages).
func resolveConfigPath(_ option: String?) throws -> String {
    guard let path = option ?? ProcessInfo.processInfo.environment["ADRELEASE_CONFIG"] else {
        throw ValidationError(
            "Set --config or the ADRELEASE_CONFIG environment variable — "
                + "adrelease ships no default managed-packages.json.")
    }
    return path
}

/// The shared `--config` help text, so all four subcommands describe the contract identically.
let configOptionHelp: ArgumentHelp = "Path to the project's managed-packages.json. Defaults to $ADRELEASE_CONFIG."
