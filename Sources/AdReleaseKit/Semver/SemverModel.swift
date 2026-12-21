/// The decoded result of `swift package diagnose-api-breaking-changes <baseline>`. Produced by
/// AdReleaseLive; deterministic ground truth about the *public* API surface, owned by the engine,
/// not the model.
public struct APIBreakageReport: Sendable, Codable, Equatable {
    /// True iff the digester reported at least one breaking change — the single fact that floors the
    /// level at major. The messages are for the changelog/rationale.
    public let hasBreakingChanges: Bool
    /// One line per reported break, verbatim from the tool. Empty when none.
    public let breakages: [String]
    /// The baseline the comparison ran against (the tag as spelled, which may start with `v`).
    public let baselineTag: String
    /// True when the digester could not run at all (no baseline tag yet, tool error). Distinct from
    /// `hasBreakingChanges == false`: "couldn't check" is not "no breaks".
    public let wasInconclusive: Bool

    public init(hasBreakingChanges: Bool, breakages: [String], baselineTag: String, wasInconclusive: Bool) {
        self.hasBreakingChanges = hasBreakingChanges
        self.breakages = breakages
        self.baselineTag = baselineTag
        self.wasInconclusive = wasInconclusive
    }
}

/// Everything the decision needs, assembled by AdReleaseLive and handed to the release skill. Codable so
/// the skill serialises it into the prompt and the deterministic fallback runs against the same bytes.
public struct SemverDecisionInput: Sendable, Codable, Equatable {
    /// The package whose level is being decided (a seed; `.sourceChangedSeed`).
    public let package: PackageID
    /// The package's last released tag — the baseline for both the diff and the digester.
    public let baselineTag: String
    /// `git diff <baselineTag>..HEAD` for the package's source, already truncated to a budget.
    public let sourceDiff: String
    /// True when the diff was truncated — the prompt tells the model not to infer "small change".
    public let diffWasTruncated: Bool
    /// The deterministic public-API verdict. The floor is derived from this, not the diff.
    public let apiBreakage: APIBreakageReport

    public init(
        package: PackageID,
        baselineTag: String,
        sourceDiff: String,
        diffWasTruncated: Bool,
        apiBreakage: APIBreakageReport
    ) {
        self.package = package
        self.baselineTag = baselineTag
        self.sourceDiff = sourceDiff
        self.diffWasTruncated = diffWasTruncated
        self.apiBreakage = apiBreakage
    }

    /// The deterministic floor, derived with zero model involvement: a reported break ⇒ `.major`,
    /// otherwise `.patch`. An inconclusive run does NOT raise the floor (it can't assert a break);
    /// the prompt flags it and the engine records it for the human.
    public var deterministicFloor: SemverLevel {
        apiBreakage.hasBreakingChanges ? .major : .patch
    }
}

/// The model's *raw* answer — exactly the shape the JSON schema enforces. `proposedLevel` is the
/// model's vote; the contract's final level is composed from this and the deterministic floor.
public struct SemverModelVerdict: Sendable, Codable, Equatable {
    public let proposedLevel: SemverLevel
    /// Keep-a-Changelog-style entry body the model drafted.
    public let changelog: String
    /// One-paragraph justification, citing the diff and any reported breakages.
    public let rationale: String

    public init(proposedLevel: SemverLevel, changelog: String, rationale: String) {
        self.proposedLevel = proposedLevel
        self.changelog = changelog
        self.rationale = rationale
    }
}

/// The contract's final, composed output: the level the engine will actually cut, plus the
/// provenance the skill's approval gate shows the human.
public struct SemverDecision: Sendable, Codable, Equatable {
    /// The composed level actually used: `max(deterministicFloor, model.proposedLevel)`.
    public let level: SemverLevel
    public let changelog: String
    public let rationale: String
    /// The floor the engine computed, for audit. If `.major`, the decision was forced.
    public let deterministicFloor: SemverLevel
    /// The model's vote before flooring. `nil` when the deterministic fallback produced this.
    public let modelProposedLevel: SemverLevel?

    public init(
        level: SemverLevel,
        changelog: String,
        rationale: String,
        deterministicFloor: SemverLevel,
        modelProposedLevel: SemverLevel?
    ) {
        self.level = level
        self.changelog = changelog
        self.rationale = rationale
        self.deterministicFloor = deterministicFloor
        self.modelProposedLevel = modelProposedLevel
    }

    /// True when the floor overrode a lower model vote — the single most important line for the human.
    /// (The floor is two-valued by construction — `.patch` or `.major` — so `> proposed` already
    /// implies `.major`; the explicit `== .major` is belt-and-braces against a future third floor.)
    public var levelWasForcedByAPIBreakage: Bool {
        guard let proposed = modelProposedLevel else { return false }
        return deterministicFloor > proposed && deterministicFloor == .major
    }
}
