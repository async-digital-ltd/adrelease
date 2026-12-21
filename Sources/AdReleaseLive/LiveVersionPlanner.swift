import AdReleaseKit
import Foundation

/// The git-backed `BaselineTagSource`: the highest released version on `origin` for a package, read
/// with `git ls-remote` so a tag an earlier cascade node just pushed is visible even though this
/// checkout never fetched it.
///
/// Both tag spellings SwiftPM accepts as a version are read: bare `1.2.3` and `v`-prefixed `v1.2.3`.
/// SwiftPM strips the `v` when it resolves a dependency, so a repository whose only tag is `v1.17.0`
/// really is published at 1.17.0 and every consumer is already resolving to it. Reading only the bare
/// form therefore does not fail safe — on a package that switched conventions mid-history it picks
/// the newest tag of the *abandoned* scheme and the cascade cuts a version below what is already
/// released, silently (for example, on a package tagged `1.0.0`…`1.8.0`
/// and then `v1.8.1`…`v1.17.0`, the engine once read the baseline as `1.8.0`).
///
/// This widens only what the engine *reads*. The cascade still writes bare tags, so the convention
/// this tool creates is unchanged.
///
/// Tags in neither form — pre-releases like `2.0.0-beta`, or a `release-2.0.0` scheme — are still
/// skipped. They do not denote a plain released version, so they are not baselines.
public struct LiveBaselineTagSource: BaselineTagSource {
    private let checkoutRoot: String

    public init(checkoutRoot: String) {
        self.checkoutRoot = checkoutRoot
    }

    public func latestTag(for package: PackageID) throws -> BaselineTag? {
        let path = try PackageCheckoutResolver(checkoutRoot: checkoutRoot).directory(for: package)
        let result = try Subprocess.run("git", ["-C", path, "ls-remote", "--tags", "origin"])
        guard result.terminationStatus == 0 else {
            throw AdReleaseError.gitCommandFailed(
                command: "git ls-remote --tags origin (\(package))", detail: result.standardErrorText)
        }
        let commits = Self.commitsByTagName(in: result.standardOutputText)

        let released = commits.keys.compactMap { name in
            Self.releasedVersion(ofTagNamed: name).map { (version: $0, name: name) }
        }
        guard let highest = released.map(\.version).max() else { return nil }

        // Sorted so the choice below is deterministic regardless of dictionary iteration order.
        let namesAtHighest = released.filter { $0.version == highest }.map(\.name).sorted()
        let distinctCommits = Set(namesAtHighest.compactMap { commits[$0] })
        guard distinctCommits.count <= 1 else {
            throw AdReleaseError.ambiguousBaselineTag(package, version: highest, refs: namesAtHighest)
        }

        // Both spellings at one commit is the same release re-tagged, so either ref would diff
        // identically. Prefer the bare form, which is what the cascade itself writes.
        let name = namesAtHighest.first { VersionFloor($0) != nil } ?? namesAtHighest[0]
        return BaselineTag(version: highest, name: name)
    }

    /// Maps each tag name to the commit it ultimately points at.
    ///
    /// `ls-remote` prints one line per ref as `"<sha>\trefs/tags/<name>"`. An *annotated* tag prints a
    /// second, "peeled" line for the same name suffixed `^{}`, whose sha is the commit rather than the
    /// tag object. The peeled sha is the one that answers "which commit is this release?", so it wins
    /// when both lines are present. Without that, comparing a lightweight tag against an annotated one
    /// would see two different shas for what is really the same commit, and the ambiguity check above
    /// would refuse a package that is perfectly well tagged.
    private static func commitsByTagName(in output: String) -> [String: String] {
        var commits: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let sha = String(line[line.startIndex..<tab])
            var ref = line[line.index(after: tab)...]
            guard ref.hasPrefix("refs/tags/") else { continue }
            ref = ref.dropFirst("refs/tags/".count)
            let isPeeled = ref.hasSuffix("^{}")
            if isPeeled { ref = ref.dropLast(3) }
            let name = String(ref)
            if isPeeled || commits[name] == nil { commits[name] = sha }
        }
        return commits
    }

    /// The version a tag name denotes, for the two spellings SwiftPM treats as a version: `1.2.3` and
    /// `v1.2.3`. Returns `nil` for anything else, which the caller skips.
    ///
    /// `VersionFloor.init?` stays strict on purpose — it also parses manifest `from:` floors, where a
    /// `v` is not valid Swift package syntax and accepting one would be a mis-parse. The `v` is
    /// stripped here, at the one seam that reads git tag names.
    private static func releasedVersion(ofTagNamed name: String) -> VersionFloor? {
        if let version = VersionFloor(name) { return version }
        guard name.hasPrefix("v") else { return nil }
        return VersionFloor(String(name.dropFirst()))
    }
}

/// A `SemverInputProvider` that resolves each seed's checkout directory (via `PackageCheckoutResolver`,
/// so nested layouts work) and delegates to the per-package `LiveSemverInputProvider`. Lets one
/// provider serve a multi-seed cascade and keeps the version planner injectable (tests supply a fake).
public struct CheckoutRootSemverInputProvider: SemverInputProvider {
    private let checkoutRoot: String
    private let diffCharacterBudget: Int

    public init(checkoutRoot: String, diffCharacterBudget: Int = 60_000) {
        self.checkoutRoot = checkoutRoot
        self.diffCharacterBudget = diffCharacterBudget
    }

    public func input(for seed: PackageID, baselineTag: String) throws -> SemverDecisionInput {
        let packagePath = try PackageCheckoutResolver(checkoutRoot: checkoutRoot).directory(for: seed)
        return try LiveSemverInputProvider(
            packagePath: packagePath, diffCharacterBudget: diffCharacterBudget
        ).input(for: seed, baselineTag: baselineTag)
    }
}

/// The production `VersionPlanner`: decides the version each node is released at.
///
/// - A **seed** is its baseline tag bumped by the semver decision (digester-floored, model-raised,
///   or the deterministic fallback when no model is wired). With no prior tag it is a first release.
/// - A **dependent** is its own baseline bumped by `dependentBumpLevel` (default `.patch`): picking up
///   a transitively-bumped dependency is a new build of the dependent, not a change to its own public
///   API, so a patch is the honest minimum. A dependent whose *own* API changed is out of scope for
///   the engine default — that is a future per-dependent semver decision.
///
/// Injectable end-to-end (baseline source, input provider, decider) so the seed/dependent dispatch and
/// the first-release path are unit-tested without touching git or a model.
public struct LiveVersionPlanner: VersionPlanner {
    private let baselineSource: any BaselineTagSource
    private let inputProvider: any SemverInputProvider
    private let decider: any SemverDecider
    private let dependentBumpLevel: SemverLevel
    private let firstReleaseVersion: VersionFloor

    public init(
        baselineSource: any BaselineTagSource,
        inputProvider: any SemverInputProvider,
        decider: any SemverDecider,
        dependentBumpLevel: SemverLevel = .patch,
        firstReleaseVersion: VersionFloor = VersionFloor(major: 1, minor: 0, patch: 0)
    ) {
        self.baselineSource = baselineSource
        self.inputProvider = inputProvider
        self.decider = decider
        self.dependentBumpLevel = dependentBumpLevel
        self.firstReleaseVersion = firstReleaseVersion
    }

    public func version(
        for node: PlanNode,
        releasedUpstreams: [PackageID: VersionFloor]
    ) async throws -> VersionFloor {
        let baseline = try baselineSource.latestTag(for: node.id)
        switch node.classification {
        case .sourceChangedSeed:
            guard let baseline else { return firstReleaseVersion }
            // The ref *name* drives the diff and the digester; the version drives the arithmetic.
            // On a `v`-prefixed package those are different strings (see `BaselineTag`).
            let input = try inputProvider.input(for: node.id, baselineTag: baseline.name)
            let decision = try decider.decide(input)
            return baseline.version.bumped(decision.level)
        case .dependentOnly:
            guard let baseline else { return firstReleaseVersion }
            return baseline.version.bumped(dependentBumpLevel)
        }
    }
}
