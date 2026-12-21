/// How an upstream release propagates into a node.
///
/// The Phase-1 planner only ever emits `sourceRelease`, `caretBump`, or
/// `structuralRewriteRequired`. `manifestFloorBump` requires knowing the *new* version
/// being cut — a semver decision not available at plan time — so it is computed later
/// and is never produced here. (`PlanAcceptanceTests` pins this invariant.)
public enum PropagationType: String, Sendable, Codable {
    /// A seed: cut a new version from its changed source. The bump level is a semver decision.
    case sourceRelease
    /// A versioned caret edge whose upstream moved within the same major: `swift package
    /// update` suffices, no manifest edit.
    case caretBump
    /// The upstream's new version falls outside the current caret: the `from:` floor must be
    /// rewritten. Computed at propagation once the target version is known; never emitted by the planner.
    case manifestFloorBump
    /// An incoming edge this engine cannot cascade, so it flags the node and refuses to
    /// auto-execute. Two shapes reach here: a local `.package(path:)` edge, which has no version
    /// to bump and needs a `url:`+`from:` rewrite; and any non-caret versioned pin (`exact`,
    /// `.upToNextMinor`), which the propagation step will not edit. Both must be caught in the
    /// plan, because the executor only discovers them after it has pushed tags.
    case structuralRewriteRequired

    public var label: String {
        switch self {
        case .sourceRelease: return "source-release"
        case .caretBump: return "caret-bump"
        case .manifestFloorBump: return "manifest-floor-bump"
        case .structuralRewriteRequired: return "structural-rewrite"
        }
    }
}
