import AdReleaseKit
import Foundation

/// The production `ReleaseStaging`: turns a provisioned worktree into the release diff. For each
/// released upstream it applies the propagation — a `from:` floor rewrite when the bump crossed a major
/// boundary, else `swift package update` — then asserts the resolved pin actually advanced, and finally
/// promotes the worktree's `CHANGELOG.md` to the released version (creating one if absent). It writes
/// only inside the worktree; the sequencer commits whatever it leaves behind.
public struct LiveReleaseStaging: ReleaseStaging {
    private let manifestProvider: any ManifestProvider
    private let today: @Sendable () -> String

    public init(
        manifestProvider: any ManifestProvider,
        today: @escaping @Sendable () -> String = LiveReleaseStaging.currentISODate
    ) {
        self.manifestProvider = manifestProvider
        self.today = today
    }

    public func stage(
        node: PlanNode,
        version: VersionFloor,
        releasedUpstreams: [PackageID: VersionFloor],
        changelogEntries: [String],
        in worktree: WorktreeHandle
    ) throws {
        let packagePath = worktree.path
        let decisions = try PropagationAnalysis.releasedDecisions(node: node, releasedUpstreams: releasedUpstreams)

        if !decisions.isEmpty {
            try propagate(decisions, node: node, in: packagePath)
        }
        try promoteChangelog(version: version, entries: changelogEntries, in: packagePath)
    }

    // MARK: - Propagation

    private func propagate(_ decisions: [PropagationDecision], node: PlanNode, in packagePath: String) throws {
        // Only a major bump rewrites a manifest; fetch the dumped manifest (for the dependency's URL)
        // only when we actually need it.
        let needsManifest = decisions.contains { $0.requiresManifestEdit }
        let manifest = needsManifest ? try manifestProvider.manifest(for: node.id) : nil
        for decision in decisions where decision.requiresManifestEdit {
            let url = try dependencyURL(decision.dependency, in: manifest, dependent: node.id)
            let edit = ManifestFloorEdit(
                dependencyURL: url, dependent: node.id, dependency: decision.dependency,
                oldFloor: decision.oldFloor, newFloor: decision.newFloor)
            try ManifestFloorWriter().rewriteFloor(manifestPath: packagePath + "/Package.swift", applying: edit)
        }

        for decision in decisions {
            try DependencyUpdater().update(dependency: decision.dependency, packagePath: packagePath)
        }

        let resolved = try ResolvedReader().read(packagePath: packagePath)
        for decision in decisions {
            try ResolvedAssertion.assertAdvanced(
                resolved, dependency: decision.dependency,
                released: decision.releasedVersion, withinCaretFloor: decision.resultingFloor)
        }
    }

    private func dependencyURL(
        _ dependency: PackageID,
        in manifest: DumpedManifest?,
        dependent: PackageID
    ) throws -> String {
        guard let manifest, let url = ManifestParser.dependencyURL(for: dependency, in: manifest) else {
            throw AdReleaseError.manifestEditTargetNotFound(dependent: dependent, dependency: dependency)
        }
        return url
    }

    // MARK: - Changelog

    private func promoteChangelog(version: VersionFloor, entries: [String], in packagePath: String) throws {
        let url = URL(fileURLWithPath: packagePath + "/CHANGELOG.md")
        let existing = try? String(contentsOf: url, encoding: .utf8)
        let updated = ChangelogRewrite.promote(
            existing: existing, version: version, date: today(), extraEntries: entries)
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Today's date as `yyyy-MM-dd` in UTC — the Keep a Changelog date stamp.
    public static func currentISODate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
