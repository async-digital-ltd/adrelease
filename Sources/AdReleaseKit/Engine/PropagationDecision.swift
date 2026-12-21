/// Decides, for one internal edge whose upstream is releasing `releasedVersion`, whether the
/// downstream manifest needs a `from:` edit (major bump) or whether `swift package update` alone
/// suffices (patch/minor stays inside the caret window).
///
/// This fork is sound *only* because every internal edge is a `from:` caret `[X, nextMajor(X))`:
/// a patch/minor bump stays inside that window, so resolving re-pins with no manifest change. The
/// decision asserts `requirement.isCaret` and throws otherwise, so a future non-caret internal edge
/// can never silently take the no-edit path on a minor bump that escapes its window.
public struct PropagationDecision: Sendable {
    public let dependency: PackageID
    public let requirement: DependencyRequirement
    /// The current `from:` floor on the edge.
    public let oldFloor: VersionFloor
    /// The version being released for `dependency`.
    public let releasedVersion: VersionFloor

    public init(
        dependency: PackageID,
        requirement: DependencyRequirement,
        oldFloor: VersionFloor,
        releasedVersion: VersionFloor
    ) {
        self.dependency = dependency
        self.requirement = requirement
        self.oldFloor = oldFloor
        self.releasedVersion = releasedVersion
    }

    public enum Bump: String, Sendable {
        case patch
        case minor
        case major
    }

    // Caller precondition: `releasedVersion >= oldFloor` — the cascade only ever releases forward.
    // A downgrade would misclassify as a bump and try to rewrite the floor down; the `floorMismatch`
    // and `assertAdvanced` guards would catch the downstream effect, but the cascade should never
    // present one.

    public var bump: Bump {
        if releasedVersion.major != oldFloor.major { return .major }
        if releasedVersion.minor != oldFloor.minor { return .minor }
        return .patch
    }

    /// Major ⇒ edit the `from:` pin; patch/minor ⇒ `swift package update` alone.
    public var requiresManifestEdit: Bool { bump == .major }

    /// The new `from:` floor a major bump rewrites to. Defined only when `requiresManifestEdit`.
    public var newFloor: VersionFloor { releasedVersion }

    /// The caret floor the resolved pin must fall within after propagation: the new floor for a
    /// major bump, the unchanged old floor for a patch/minor bump.
    public var resultingFloor: VersionFloor { requiresManifestEdit ? newFloor : oldFloor }

    /// Validates the edge is a `from:` caret. Call before acting on the decision.
    public func validated(dependent: PackageID) throws -> PropagationDecision {
        guard requirement.isCaret else {
            throw AdReleaseError.unsupportedRequirement(
                dependent, detail: "propagation requires a from: caret edge for \(dependency)")
        }
        return self
    }
}
