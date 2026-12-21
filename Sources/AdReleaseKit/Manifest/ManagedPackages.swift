/// The portable node universe of the dependency graph: which packages are managed, and which
/// owners count as internal. Decoded from the consuming project's versioned `managed-packages.json`
/// — supplied via `--config` / `ADRELEASE_CONFIG`; the tool ships no default.
///
/// Deliberately holds no machine-specific paths — the checkout root is supplied at runtime
/// (`--checkout-root` / `ADRELEASE_CHECKOUT_ROOT`), and each package's manifest location is
/// resolved at runtime rather than hardcoded, so the committed config stays portable. Decoding
/// ignores keys this engine doesn't read, so tooling-only additions don't force a schema bump.
public struct ManagedPackages: Sendable, Codable {
    /// The only config schema this engine understands. Decoding rejects anything else rather than
    /// trusting a future, possibly incompatible shape.
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    /// GitHub owners whose packages are internal to the cascade (lowercased).
    public let internalOwners: Set<String>
    /// Every managed package id. The engine needs the full set up front to invert edges and
    /// prove which packages are islands.
    public let packageIDs: [PackageID]

    public init(schemaVersion: Int, internalOwners: Set<String>, packageIDs: [PackageID]) {
        self.schemaVersion = schemaVersion
        self.internalOwners = internalOwners
        self.packageIDs = packageIDs
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case internalOwners
        case packages
    }

    private struct Entry: Codable {
        let id: PackageID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw AdReleaseError.unsupportedConfigSchema(
                found: schemaVersion, expected: Self.currentSchemaVersion)
        }
        internalOwners = Set(
            try container.decode([String].self, forKey: .internalOwners).map { $0.lowercased() }
        )
        packageIDs = try container.decode([Entry].self, forKey: .packages).map(\.id)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(internalOwners.sorted(), forKey: .internalOwners)
        try container.encode(packageIDs.map(Entry.init(id:)), forKey: .packages)
    }
}
