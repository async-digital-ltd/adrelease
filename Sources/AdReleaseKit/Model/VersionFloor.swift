/// A three-component semantic version with no pre-release / build metadata — the
/// `lowerBound` of a SwiftPM range requirement, kept parsed so the cascade can do
/// `nextMajor` arithmetic without re-parsing strings.
public struct VersionFloor: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `"1.2.0"`. Returns `nil` for anything that is not exactly three components, each a
    /// pure run of ASCII digits. Rejecting `"+1"` / signs / whitespace upholds the engine's
    /// abort-rather-than-mis-parse posture and keeps the digest stable (no `"+1"` ≡ `"1"` aliasing).
    public init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
            let major = Self.component(parts[0]),
            let minor = Self.component(parts[1]),
            let patch = Self.component(parts[2])
        else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    private static func component(_ substring: Substring) -> Int? {
        guard !substring.isEmpty, substring.allSatisfy(\.isNumber) else { return nil }
        return Int(substring)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// The exclusive upper bound SwiftPM derives for a `from:` caret requirement:
    /// `M >= 1` → `(M+1).0.0`; `M == 0` → `1.0.0`. This is the rule used to tell a
    /// `from:` caret apart from `.upToNextMinor` (which share an identical JSON shape).
    public var caretUpperBound: VersionFloor {
        VersionFloor(major: major >= 1 ? major + 1 : 1, minor: 0, patch: 0)
    }
}
