import AdReleaseKit
import AdReleaseLive
import ArgumentParser
import Foundation

struct PlanCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Compute the read-only release plan for one or more seed packages (no mutations).")

    @Option(
        name: .long,
        help: ArgumentHelp("A seed package whose source changed. Repeat for multiple.", valueName: "package-id"))
    var seed: [String] = []

    @Option(name: .long, help: "Output format: text or json.")
    var format: OutputFormat = .text

    @Option(name: .long, help: configOptionHelp)
    var config: String?

    @Option(
        name: .long,
        help: "Directory containing the managed package checkouts. Defaults to $ADRELEASE_CHECKOUT_ROOT.")
    var checkoutRoot: String?

    enum OutputFormat: String, ExpressibleByArgument {
        case text
        case json
    }

    func run() throws {
        guard !seed.isEmpty else {
            throw ValidationError("Provide at least one --seed.")
        }
        guard let root = checkoutRoot ?? ProcessInfo.processInfo.environment["ADRELEASE_CHECKOUT_ROOT"] else {
            throw ValidationError("Set --checkout-root or the ADRELEASE_CHECKOUT_ROOT environment variable.")
        }

        let provider = LiveManifestProvider(
            configPath: try resolveConfigPath(config),
            checkoutRoot: root)
        let plan = try Planner.plan(seeds: seed.map { PackageID($0) }, using: provider)

        switch format {
        case .text:
            print(PlanRenderer.text(plan))
        case .json:
            print(try PlanRenderer.json(plan))
        }
    }
}
