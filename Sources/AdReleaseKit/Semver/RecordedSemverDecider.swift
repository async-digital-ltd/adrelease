/// The semver decisions a skill recorded ahead of `execute`. The
/// skill decides each seed's level (the model touchpoint), composes it through `SemverFloor`, and
/// persists the result here; `execute` then reads it back non-interactively. Keyed by package id so
/// the on-disk JSON is a plain object (`{"text-kit": {…}, …}`).
public struct SemverDecisions: Codable, Sendable, Equatable {
    private var byPackage: [String: SemverDecision]

    public init(_ byPackage: [String: SemverDecision] = [:]) {
        self.byPackage = byPackage
    }

    public func decision(for id: PackageID) -> SemverDecision? {
        byPackage[id.rawValue]
    }

    public mutating func record(_ id: PackageID, _ decision: SemverDecision) {
        byPackage[id.rawValue] = decision
    }

    public var isEmpty: Bool { byPackage.isEmpty }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: SemverDecision].self)
        // Normalise keys through PackageID (lowercasing), mirroring PackageID's own Codable, so a
        // hand-edited "TextKit" / "NETWORK-KIT" still resolves rather than presenting as "no decision
        // recorded". A genuine case-collision is real ambiguity → refuse rather than silently pick one.
        byPackage = try raw.reduce(into: [:]) { result, entry in
            let key = PackageID(entry.key).rawValue
            guard result[key] == nil else {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Duplicate package id after normalisation: '\(key)'."))
            }
            result[key] = entry.value
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(byPackage)
    }
}

/// A `SemverDecider` backed by pre-recorded decisions (from a skill's `record-decision` step). The
/// model never runs here — the decision was already made and floored when it was recorded. As a
/// belt-and-braces against a hand-edited decisions file, the floor is **re-checked** against *this*
/// run's input: a recorded level below the current digester floor (e.g. a new API break landed after
/// the decision was recorded) is refused rather than silently under-levelling a release.
public struct RecordedSemverDecider: SemverDecider {
    private let decisions: SemverDecisions

    public init(_ decisions: SemverDecisions) {
        self.decisions = decisions
    }

    public func decide(_ input: SemverDecisionInput) throws -> SemverDecision {
        guard let recorded = decisions.decision(for: input.package) else {
            throw AdReleaseError.semverDecisionRequiresModel(input.package, floor: input.deterministicFloor)
        }
        guard recorded.level >= input.deterministicFloor else {
            throw AdReleaseError.semverVerdictInvalid(
                input.package,
                detail: "recorded level \(recorded.level.rawValue) is below the current digester floor "
                    + "\(input.deterministicFloor.rawValue) — re-record the decision.")
        }
        return recorded
    }
}
