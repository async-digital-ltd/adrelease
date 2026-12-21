import AdReleaseKit
import Foundation

/// Reads a manifest, applies the pure `ManifestFloorRewrite`, writes it back. The thin IO shell
/// around the gnarly-but-pure text transform.
public struct ManifestFloorWriter {
    public init() {}

    public func rewriteFloor(manifestPath: String, applying edit: ManifestFloorEdit) throws {
        let url = URL(fileURLWithPath: manifestPath)
        let text = try String(contentsOf: url, encoding: .utf8)
        let rewritten = try ManifestFloorRewrite.rewrite(text, applying: edit)
        try rewritten.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Runs `swift package update <dependency>` in the isolated worktree.
public struct DependencyUpdater {
    public init() {}

    public func update(dependency id: PackageID, packagePath: String) throws {
        // `--package-path` is a `swift package` global option and must precede the `update` subcommand:
        // `swift package update <pkg> --package-path <p>` fails with "Unknown option '--package-path'"
        // (update's only options are --dry-run + the package list). Unlike `dump-package`/`build`/`test`,
        // `update` does not accept it trailing. (Caught by the scratch-chain acceptance rehearsal.)
        let result = try Subprocess.run(
            "swift", ["package", "--package-path", packagePath, "update", id.rawValue])
        guard result.terminationStatus == 0 else {
            throw AdReleaseError.commandFailed(
                command: "swift package update \(id)", detail: result.standardErrorText)
        }
    }
}

/// Reads and decodes the `Package.resolved` that `swift package update` materialises at the package
/// root of the isolated worktree.
public struct ResolvedReader {
    public init() {}

    public func read(packagePath: String) throws -> ResolvedManifest {
        let url = URL(fileURLWithPath: packagePath + "/Package.resolved")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ResolvedManifest.self, from: data)
    }
}

/// Runs build + test in the isolated worktree. Verification failure is returned as a value (the
/// engine hands it to the repair seam), not thrown. Lint is intentionally out of the verifier's scope — it
/// is wired by the release driver, which has the repo's lint-script context.
public struct Verifier {
    public init() {}

    public func verify(packagePath: String) -> VerificationResult {
        if let failure = runStage(.build, ["build", "--package-path", packagePath]) {
            return failure
        }
        if let failure = runStage(.test, ["test", "--package-path", packagePath]) {
            return failure
        }
        return .passed
    }

    private func runStage(_ stage: VerificationResult.Stage, _ arguments: [String]) -> VerificationResult? {
        guard let result = try? Subprocess.run("swift", arguments) else {
            return VerificationResult(failedStage: stage, exitCode: nil, combinedLog: "could not launch swift")
        }
        guard result.terminationStatus == 0 else {
            let log = result.standardOutputText + "\n" + result.standardErrorText
            // A package with no test target exits non-zero with "error: no tests found; create a
            // target in the 'Tests' directory". A package that builds cleanly and has no tests has
            // nothing to fail, so the test stage treats that specific condition as a pass — this is
            // what lets adrelease release test-less (island) packages at all.
            if stage == .test, log.contains("no tests found") {
                return nil
            }
            return VerificationResult(
                failedStage: stage,
                exitCode: result.terminationStatus,
                combinedLog: String(log.suffix(4000)))
        }
        return nil
    }
}
