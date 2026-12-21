/// Produces the `SemverDecisionInput` for a seed. AdReleaseLive implements it (git diff + digester);
/// tests implement it in memory. Mirrors `ManifestProvider`: the engine never shells out itself.
public protocol SemverInputProvider: Sendable {
    func input(for seed: PackageID, baselineTag: String) throws -> SemverDecisionInput
}

/// The seam the release skill fills with a model call — the one point a script can't make the call. By
/// design there is no model code in `AdReleaseKit`: this protocol is the boundary. Implementations
/// MUST route the model's raw verdict through `SemverFloor.compose`, so the deterministic floor
/// always holds — they are not free to return an un-floored level. Throwing aborts the release of
/// this seed (we never cut a version we couldn't decide).
public protocol SemverDecider: Sendable {
    func decide(_ input: SemverDecisionInput) throws -> SemverDecision
}

/// Composes a model verdict with the deterministic floor. Pure, total, and the *only* place the
/// floor rule lives — every `SemverDecider` funnels through it, so "a reported API break ⇒ major"
/// cannot be bypassed by a bad model.
public enum SemverFloor {
    /// `level = max(floor, model.proposedLevel)`. The model can raise above the floor but never sink
    /// below it.
    public static func compose(verdict: SemverModelVerdict, input: SemverDecisionInput) -> SemverDecision {
        let floor = input.deterministicFloor
        return SemverDecision(
            level: max(floor, verdict.proposedLevel),
            changelog: verdict.changelog,
            rationale: verdict.rationale,
            deterministicFloor: floor,
            modelProposedLevel: verdict.proposedLevel)
    }
}

/// The no-model decider. When the release skill cannot reach a model (offline or CI), the engine
/// falls back to this so a release is never *silently* mis-levelled. Conservative: a break floors to
/// major and is safe to auto-emit; everything ambiguous (clean+conclusive patch-vs-minor, or an
/// inconclusive run) halts rather than guesses, since down-levelling a feature to patch is the one
/// cheap-but-wrong outcome across a caret-pinned graph.
public struct FallbackSemverDecider: SemverDecider {
    /// When true, a clean+conclusive run auto-emits `.patch` (CI convenience). When false (default),
    /// only an API break (→ major) is auto-decided without a model.
    public let autoPatchOnCleanRun: Bool

    public init(autoPatchOnCleanRun: Bool = false) {
        self.autoPatchOnCleanRun = autoPatchOnCleanRun
    }

    public func decide(_ input: SemverDecisionInput) throws -> SemverDecision {
        let floor = input.deterministicFloor
        // Built directly (not via SemverFloor.compose) so `modelProposedLevel` is nil — no model voted,
        // and `levelWasForcedByAPIBreakage` is therefore false for fallback-origin decisions.
        if floor == .major {
            return SemverDecision(
                level: .major,
                changelog: "### Removed/Changed\n"
                    + input.apiBreakage.breakages.map { "- \($0)" }.joined(separator: "\n"),
                rationale: "Forced to major by the API digester (no model available): "
                    + "\(input.apiBreakage.breakages.count) public-API break(s) against \(input.baselineTag).",
                deterministicFloor: floor,
                modelProposedLevel: nil)
        }
        if autoPatchOnCleanRun && !input.apiBreakage.wasInconclusive {
            return SemverDecision(
                level: .patch,
                changelog: "### Changed\n- Internal changes (no public-API breaks detected).",
                rationale: "No public-API breaks against \(input.baselineTag); no model available to "
                    + "distinguish patch from minor, defaulting to patch.",
                deterministicFloor: floor,
                modelProposedLevel: nil)
        }
        throw AdReleaseError.semverDecisionRequiresModel(input.package, floor: floor)
    }
}
