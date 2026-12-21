/// `Decodable` model of a `Package.resolved` file (schema v2/v3). Only the fields the assertion
/// needs are declared; `originHash` and others are ignored.
public struct ResolvedManifest: Decodable, Sendable {
    public let version: Int
    public let pins: [Pin]

    public struct Pin: Decodable, Sendable {
        public let identity: String
        public let kind: String?
        public let location: String?
        public let state: PinState
    }

    public struct PinState: Decodable, Sendable {
        public let revision: String?
        /// A bare semver string ("2.0.0"); nil for a branch/revision pin.
        public let version: String?
    }

    /// The pin for `id`, matched on canonical identity (casing-safe).
    public func pin(for id: PackageID) -> Pin? {
        pins.first { PackageID($0.identity) == id }
    }
}
