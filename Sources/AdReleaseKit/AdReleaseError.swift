/// Errors raised by the engine. All are fatal to a plan: a release-cascade tool must never
/// emit a partial or confidently-wrong plan, so every one of these aborts planning rather
/// than degrading silently.
public enum AdReleaseError: Error, Equatable, CustomStringConvertible {
    /// A requested seed is not in the managed package set.
    case unknownSeed(PackageID, known: [PackageID])
    /// One or more parsed edges point at an internal-owner package that is not a roster node, so
    /// the graph would silently lose everything transitively downstream of it.
    case offRosterDependencies([OffRosterEdge])
    /// The induced subgraph could not be fully ordered — a cycle exists.
    case cycleDetected(remaining: [PackageID])
    /// The same `(dependency, dependent)` pair was declared twice with differing requirements.
    case conflictingRequirement(dependency: PackageID, dependent: PackageID)
    /// `dump-package` output for a package could not be decoded into the expected shape.
    case manifestDecodeFailed(PackageID, detail: String)
    /// No `Package.swift` was found under the package's checkout directory.
    case manifestNotFound(PackageID, searchedUnder: String)
    /// More than one non-build, non-worktree `Package.swift` was found — ambiguous.
    case multipleManifests(PackageID, found: [String])
    /// A dependency carried a requirement form the engine does not model (e.g. branch/revision).
    case unsupportedRequirement(PackageID, detail: String)
    /// The managed-packages config declared a schema version this engine does not understand.
    case unsupportedConfigSchema(found: Int, expected: Int)
    /// A worktree was expected to be a clean checkout but carried uncommitted changes — the
    /// fresh-worktree precondition. Aborts before anything is staged or committed.
    case worktreeNotClean(PackageID, dirtyPaths: [String])
    /// The path for a temporary worktree is a real checkout, which provisioning would delete.
    case worktreePathIsCheckout(PackageID, path: String)
    /// The staged set did not exactly equal the intended pathspec just before a commit. Blocks the
    /// commit so a stray file can never be swept in.
    case unexpectedStagedChanges(expected: [String], actual: [String])
    /// A git invocation exited non-zero.
    case gitCommandFailed(command: String, detail: String)
    /// No `.package(...)` declaration in the manifest text matched the dependency's URL.
    case manifestEditTargetNotFound(dependent: PackageID, dependency: PackageID)
    /// More than one `.package(...)` declaration matched the dependency's URL — ambiguous to edit.
    case ambiguousDependencyDeclaration(dependent: PackageID, dependency: PackageID, count: Int)
    /// The matched declaration was not a plain `from:` caret the writer can safely edit.
    case unexpectedDeclarationShape(dependent: PackageID, dependency: PackageID, detail: String)
    /// The manifest's `from:` floor differed from the floor the plan computed — text has drifted.
    case floorMismatch(dependent: PackageID, dependency: PackageID, expected: VersionFloor, found: VersionFloor)
    /// `Package.resolved` carried no pin for the dependency after `swift package update`.
    case resolvedPinMissing(PackageID)
    /// The dependency's pin carried no parseable semver version (a branch/revision pin, say).
    case resolvedPinNotVersioned(PackageID, found: String)
    /// The pin did not reach the released tag — `swift package update` did not actually move it.
    case resolvedPinDidNotAdvance(PackageID, released: VersionFloor, found: VersionFloor)
    /// The pin resolved outside the expected requirement range.
    case resolvedPinOutOfRange(PackageID, floor: VersionFloor, found: VersionFloor)
    /// The highest released version is tagged under both spellings — bare `1.2.3` and `v`-prefixed
    /// `v1.2.3` — pointing at *different* commits. The version to bump from is unambiguous, but the
    /// ref to diff and run the API digester against is not, so the engine refuses rather than pick
    /// one and silently reason over the wrong range.
    case ambiguousBaselineTag(PackageID, version: VersionFloor, refs: [String])
    /// A verification stage's tooling was unavailable (e.g. the lint script is absent).
    case verifyToolingUnavailable(PackageID, stage: String)
    /// A non-git subprocess (e.g. `swift package update`) exited non-zero.
    case commandFailed(command: String, detail: String)
    /// No model was available and the change is not deterministically decidable (clean+conclusive
    /// patch-vs-minor, or an inconclusive digester run). The release of this seed halts.
    case semverDecisionRequiresModel(PackageID, floor: SemverLevel)
    /// The model's structured semver output failed schema validation or decode in the release skill.
    case semverVerdictInvalid(PackageID, detail: String)
    /// AdReleaseLive could not produce a SemverDecisionInput (git diff or digester failed for a
    /// reason other than "no baseline" — that one is modelled as `wasInconclusive`).
    case semverInputUnavailable(PackageID, detail: String)
    /// A proposed repair edit could not be applied: `oldString` absent or non-unique, or its path was
    /// outside the attempt's editable allow-list.
    case repairEditUnappliable(node: PackageID, path: String, detail: String)
    /// The repair loop halted — a major bump broke a node and it could not be repaired (or was
    /// conceded). The engine raises this to STOP the cascade; the engine tags nothing further.
    case repairHalted(RepairHaltReport)
    /// VERIFY's build infrastructure failed (process spawn, toolchain, sandbox), distinct from a
    /// compile error. The cascade aborts; never interpreted as "fixed" or "broken source".
    case verifyInfrastructureFailed(node: PackageID, detail: String)
    /// Execute was asked to run a plan that contains a structural blocker (a local-path edge that
    /// cannot be version-cascaded). The plan must be resolved before any cascade runs.
    case cascadeHasStructuralBlocker(nodes: [PackageID])
    /// The ledger named a pending node that is not in the plan — an internal invariant violation
    /// (the ledger and plan disagree). Aborts rather than silently dropping the node's work.
    case pendingNodeNotInPlan(PackageID)
    /// A node's VERIFY failed where no repair applies — a caret/dependent bump that broke build or
    /// test, or a lint failure. Distinct from a major-bump break (which routes to the repair seam):
    /// this aborts the cascade loudly rather than being silently "halted", because a clean bump that
    /// fails to build is unexpected and the operator must look.
    case nodeVerificationFailed(PackageID, stage: VerificationResult.Stage, log: String)
    /// A node's release would commit nothing — propagation made no manifest/lock change and the
    /// changelog promotion was a no-op. A release that changes no bytes is a bug (the tag would point
    /// at an unchanged tree), so the cascade aborts rather than open an empty PR.
    case nodeProducedNoChanges(PackageID)

    public var description: String {
        switch self {
        case let .unknownSeed(id, known):
            return "Unknown seed '\(id)'. Known packages: \(known.map(\.description).joined(separator: ", "))."
        case let .offRosterDependencies(edges):
            let list = edges
                .map { "\($0.dependent) depends on '\($0.dependency)'" }
                .joined(separator: "; ")
            return "Managed packages depend on internal packages missing from the roster, so the "
                + "affected set would be incomplete: \(list). Add them to `packages`."
        case let .cycleDetected(remaining):
            let list = remaining.map(\.description).joined(separator: ", ")
            return "Dependency cycle detected; could not order: \(list)."
        case let .conflictingRequirement(dependency, dependent):
            return "Conflicting requirements for edge \(dependency) -> \(dependent)."
        case let .manifestDecodeFailed(id, detail):
            return "Failed to decode manifest for '\(id)': \(detail)"
        case let .manifestNotFound(id, searchedUnder):
            return "No Package.swift found for '\(id)' under \(searchedUnder)."
        case let .multipleManifests(id, found):
            return "Ambiguous manifests for '\(id)': \(found.joined(separator: ", "))."
        case let .unsupportedRequirement(id, detail):
            return "Unsupported requirement in '\(id)': \(detail)"
        case let .unsupportedConfigSchema(found, expected):
            return "managed-packages.json schemaVersion \(found) is unsupported (this engine expects \(expected))."
        case let .worktreeNotClean(id, dirtyPaths):
            let dirty = dirtyPaths.joined(separator: ", ")
            return "Worktree for '\(id)' is not clean; refusing to proceed. Dirty: \(dirty)."
        case let .worktreePathIsCheckout(id, path):
            return "Refusing to replace \(path): it is a real checkout of '\(id)'. "
                + "Give --worktree-container a folder that does not hold your packages."
        case let .unexpectedStagedChanges(expected, actual):
            return "Refusing to commit: staged set \(actual) does not match the intended pathspec \(expected)."
        case let .gitCommandFailed(command, detail):
            return "Git command failed (\(command)): \(detail)"
        case let .manifestEditTargetNotFound(dependent, dependency):
            return "No .package declaration for '\(dependency)' found in '\(dependent)' manifest."
        case let .ambiguousDependencyDeclaration(dependent, dependency, count):
            return "Ambiguous: \(count) .package declarations for '\(dependency)' in '\(dependent)' manifest."
        case let .unexpectedDeclarationShape(dependent, dependency, detail):
            return "Unexpected declaration shape for '\(dependency)' in '\(dependent)': \(detail)"
        case let .floorMismatch(dependent, dependency, expected, found):
            return "Floor drift for '\(dependency)' in '\(dependent)': manifest \(found), expected \(expected)."
        case let .resolvedPinMissing(id):
            return "Package.resolved has no pin for '\(id)' after update."
        case let .resolvedPinNotVersioned(id, found):
            return "Pin for '\(id)' is not a semver version (found '\(found)')."
        case let .resolvedPinDidNotAdvance(id, released, found):
            return "Pin for '\(id)' did not advance: still \(found), expected at least \(released)."
        case let .resolvedPinOutOfRange(id, floor, found):
            return "Pin for '\(id)' resolved to \(found), outside the expected range based on floor \(floor)."
        case let .ambiguousBaselineTag(id, version, refs):
            return "Version \(version) of '\(id)' is tagged under more than one name at different "
                + "commits (\(refs.joined(separator: ", "))). Refusing to guess which commit the "
                + "release actually is; delete or repoint the stray tag so one ref denotes \(version)."
        case let .verifyToolingUnavailable(id, stage):
            return "Verification tooling for stage '\(stage)' is unavailable for '\(id)'."
        case let .commandFailed(command, detail):
            return "Command failed (\(command)): \(detail)"
        case let .semverDecisionRequiresModel(id, floor):
            return "Semver decision for '\(id)' needs a model (deterministic floor: \(floor.rawValue))."
        case let .semverVerdictInvalid(id, detail):
            return "Invalid semver verdict for '\(id)': \(detail)"
        case let .semverInputUnavailable(id, detail):
            return "Could not build semver input for '\(id)': \(detail)"
        case let .repairEditUnappliable(node, path, detail):
            return "Repair edit for '\(node)' in '\(path)' could not be applied: \(detail)"
        case let .repairHalted(report):
            return "Repair halted on '\(report.node)' (\(report.reason.rawValue)) after "
                + "\(report.attemptsUsed) attempt(s): \(report.lastRationale)"
        case let .verifyInfrastructureFailed(node, detail):
            return "Verify infrastructure failed for '\(node)': \(detail)"
        case let .cascadeHasStructuralBlocker(nodes):
            return "Cascade plan has structural blocker(s): \(nodes.map(\.description).joined(separator: ", "))."
        case let .pendingNodeNotInPlan(id):
            return "Internal invariant: pending node '\(id)' is not in the plan."
        case let .nodeVerificationFailed(id, stage, log):
            return "Verification (\(stage.rawValue)) failed for '\(id)' with no applicable repair:\n\(log)"
        case let .nodeProducedNoChanges(id):
            return "Release of '\(id)' produced no changes to commit; refusing to tag an unchanged tree."
        }
    }
}

/// One edge whose dependency is internal by owner but absent from the roster, kept as a pair so the
/// error can name who depends on what rather than just listing orphan ids.
public struct OffRosterEdge: Sendable, Hashable, Comparable {
    public let dependency: PackageID
    public let dependent: PackageID

    public init(dependency: PackageID, dependent: PackageID) {
        self.dependency = dependency
        self.dependent = dependent
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.dependency, lhs.dependent) < (rhs.dependency, rhs.dependent)
    }
}
