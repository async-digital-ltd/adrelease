/// A SemVer bump level, ordered so the deterministic floor can be expressed as `max(_:_:)`.
public enum SemverLevel: String, Sendable, Codable, Comparable, CaseIterable {
    case patch
    case minor
    case major

    private var rank: Int {
        switch self {
        case .patch: return 0
        case .minor: return 1
        case .major: return 2
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }
}
