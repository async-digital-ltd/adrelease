import AdReleaseKit
import Foundation

/// The production `SemverInputProvider`: runs `git diff <baseline>..HEAD` (budgeted) and
/// `swift package diagnose-api-breaking-changes <baseline>` in the package's worktree, and assembles
/// the `SemverDecisionInput`. The only subprocess-running layer for the semver seam — mirrors
/// `LiveManifestProvider`. The model is never invoked here; that is the release skill's job.
public struct LiveSemverInputProvider: SemverInputProvider {
    private let packagePath: String
    private let diffCharacterBudget: Int

    public init(packagePath: String, diffCharacterBudget: Int = 60_000) {
        self.packagePath = packagePath
        self.diffCharacterBudget = diffCharacterBudget
    }

    public func input(for seed: PackageID, baselineTag: String) throws -> SemverDecisionInput {
        let diffResult = try Subprocess.run(
            "git", ["-C", packagePath, "diff", "\(baselineTag)..HEAD"])
        guard diffResult.terminationStatus == 0 else {
            throw AdReleaseError.semverInputUnavailable(
                seed, detail: "git diff \(baselineTag)..HEAD failed: \(diffResult.standardErrorText)")
        }

        var diff = diffResult.standardOutputText
        let wasTruncated = diff.count > diffCharacterBudget
        if wasTruncated {
            diff = String(diff.prefix(diffCharacterBudget))
        }

        let breakage = runDigester(baselineTag: baselineTag)
        return SemverDecisionInput(
            package: seed,
            baselineTag: baselineTag,
            sourceDiff: diff,
            diffWasTruncated: wasTruncated,
            apiBreakage: breakage)
    }

    /// `--package-path` is a global `swift package` option and MUST precede the subcommand. Placed
    /// after it, SwiftPM exits 64 with `error: Unknown option '--package-path'` and prints no
    /// `API breakage:` line, which `APIBreakageParser` reads as *inconclusive* rather than as a
    /// failure, so the deterministic major floor silently never fires.
    private func runDigester(baselineTag: String) -> APIBreakageReport {
        guard
            let result = try? Subprocess.run(
                "swift",
                ["package", "--package-path", packagePath, "diagnose-api-breaking-changes", baselineTag])
        else {
            return APIBreakageReport(
                hasBreakingChanges: false, breakages: [], baselineTag: baselineTag, wasInconclusive: true)
        }
        return APIBreakageParser.parse(
            stdout: result.standardOutputText,
            stderr: result.standardErrorText,
            exitCode: result.terminationStatus,
            baselineTag: baselineTag)
    }
}
