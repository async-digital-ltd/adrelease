/// The version requirement on an internal dependency edge, modelling exactly the
/// forms observed across the managed package set: a `[lower, upper)` range (covering
/// both `from:` carets and `.upToNextMinor`), an `exact` pin, and a local `.package(path:)`
/// dependency (which has no version to bump).
public enum DependencyRequirement: Hashable, Sendable, Codable {
    /// A `[lower, upper)` range. The raw `upper` is kept so caret-ness is decided
    /// numerically, never inferred from source syntax.
    case range(lower: VersionFloor, upper: VersionFloor)
    case exact(VersionFloor)
    /// A `.package(path:)` dependency (dump-package `fileSystem`). Carries the absolute
    /// path for diagnostics, but there is nothing here a version cascade can bump.
    case localPath(String)

    /// True iff a single range whose upper equals `lower.caretUpperBound`. Rejects
    /// `exact`, `localPath`, and `.upToNextMinor` (whose upper is `0.(minor+1).0`).
    public var isCaret: Bool {
        guard case let .range(lower, upper) = self else { return false }
        return upper == lower.caretUpperBound
    }

    /// The floor a cascade would lift; `nil` for `localPath` (no version to bump).
    public var floor: VersionFloor? {
        switch self {
        case let .range(lower, _): return lower
        case let .exact(version): return version
        case .localPath: return nil
        }
    }

    /// False only for a local-path dependency.
    public var isVersioned: Bool {
        if case .localPath = self { return false }
        return true
    }

    /// A machine-independent token for digesting. Deliberately excludes the absolute
    /// path of a `localPath` edge so a checkout move does not change a graph's digest.
    public var canonicalToken: String {
        switch self {
        case let .range(lower, upper): return "range:\(lower)..<\(upper)"
        case let .exact(version): return "exact:\(version)"
        case .localPath: return "localPath"
        }
    }

    /// A human-readable description for plan rendering (path included for diagnostics).
    public var displayKind: String {
        switch self {
        case let .range(lower, upper):
            return (upper == lower.caretUpperBound ? "caret " : "range ") + "\(lower)..<\(upper)"
        case let .exact(version): return "exact \(version)"
        case let .localPath(path): return "localPath \(path)"
        }
    }
}
