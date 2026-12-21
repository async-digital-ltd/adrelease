/// A package's canonical SwiftPM identity — the lowercased repository id SwiftPM
/// derives from a dependency's URL or path basename (e.g. `telemetry-kit`).
///
/// Edges are matched on this value, never on raw URLs: SwiftPM already collapses
/// the SSH/HTTPS dual-scheme problem into a single identity, so two declarations of
/// the same dependency under different schemes resolve to the same `PackageID`.
public struct PackageID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String

    /// Normalises to lowercase so all construction paths yield a canonical id.
    public init(_ rawValue: String) {
        self.rawValue = rawValue.lowercased()
    }

    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension PackageID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

extension PackageID: Codable {
    // Explicit conformance routes decode through the normalising init, so a drifted or
    // hand-edited plan JSON (e.g. "Network-Kit") still produces a canonical, lookup-stable id.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(try container.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
