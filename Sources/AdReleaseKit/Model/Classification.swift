/// Why a node is in the plan.
public enum Classification: String, Sendable, Codable {
    /// A user-named seed: its own source changed, so it gets a fresh release.
    case sourceChangedSeed
    /// Pulled in only because an upstream package it consumes is releasing.
    case dependentOnly

    public var label: String {
        switch self {
        case .sourceChangedSeed: return "source-changed"
        case .dependentOnly: return "dependent-only"
        }
    }
}
