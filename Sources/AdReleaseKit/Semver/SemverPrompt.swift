/// The JSON Schema the release skill enforces as the model's structured-output contract. Held as a Swift
/// constant so the engine, the skill, and the tests share one source of truth. Matches
/// `SemverModelVerdict` exactly — the model returns the *raw* verdict; the engine floors it.
public enum SemverDecisionSchema {
    private static let levelDescription =
        "The SemVer bump level the diff warrants. Any reported public-API removal or signature "
        + "change MUST be 'major'. The engine independently floors at major when the API digester "
        + "reports a break, so do not down-vote a reported break."
    private static let changelogDescription =
        "A Keep-a-Changelog 1.1.0 style entry body for this release: bulleted Added/Changed/Fixed/"
        + "Removed lines drawn from the diff. No version header, no date."
    private static let rationaleDescription =
        "One paragraph justifying the level, citing concrete diff hunks and any reported API "
        + "breakages by name."

    public static let json = #"""
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "title": "SemverModelVerdict",
          "type": "object",
          "additionalProperties": false,
          "required": ["proposedLevel", "changelog", "rationale"],
          "properties": {
            "proposedLevel": {
              "type": "string",
              "enum": ["patch", "minor", "major"],
              "description": "\#(levelDescription)"
            },
            "changelog": { "type": "string", "minLength": 1, "description": "\#(changelogDescription)" },
            "rationale": { "type": "string", "minLength": 1, "description": "\#(rationaleDescription)" }
          }
        }
        """#
}

/// Renders the prompt the release skill sends to the model. Pure (no Foundation): the skill renders,
/// validates structured output against `SemverDecisionSchema`, decodes a `SemverModelVerdict`, and
/// composes. The deterministic API-breakage verdict is *included in the prompt* so the model agrees
/// with the floor rather than fighting it, but the floor is enforced in code regardless.
public enum SemverPromptTemplate {
    public static func render(_ input: SemverDecisionInput) -> String {
        let breakageSection: String
        if input.apiBreakage.wasInconclusive {
            breakageSection = """
                PUBLIC-API DIGESTER: inconclusive (no baseline tag or tool error). \
                You must judge breaking-ness from the diff ALONE. When in doubt, prefer the higher level.
                """
        } else if input.apiBreakage.hasBreakingChanges {
            let reported = input.apiBreakage.breakages.map { "  - \($0)" }.joined(separator: "\n")
            breakageSection = """
                PUBLIC-API DIGESTER: BREAKING CHANGES DETECTED against \(input.apiBreakage.baselineTag). \
                The release WILL be 'major' regardless of your answer — the engine floors it. \
                Reported breakages:
                \(reported)
                Set proposedLevel to "major" and explain these breakages in the rationale and a \
                Removed/Changed changelog section.
                """
        } else {
            breakageSection = """
                PUBLIC-API DIGESTER: no public-API breaks against \(input.apiBreakage.baselineTag). \
                The level cannot be below 'patch'. Decide 'minor' if the diff ADDS public API or user-visible \
                behaviour; 'patch' for internal-only / bug-fix changes. Do not answer 'major' unless the diff \
                contains a deliberate breaking semantic change the digester cannot see (explain it if so).
                """
        }
        let truncation =
            input.diffWasTruncated
            ? "\n[NOTE: the diff below was TRUNCATED to fit a size budget — do NOT infer "
                + "'small change' from its length.]"
            : ""
        return """
            You are deciding the SemVer release level for the Swift package "\(input.package)", \
            comparing its source against the last released tag \(input.baselineTag).

            RULES (in priority order):
            1. Any reported public-API removal or signature change ⇒ major.
            2. Backward-compatible public-API additions or new user-visible behaviour ⇒ minor.
            3. Internal-only changes, bug fixes, doc/test/CI changes ⇒ patch.
            4. When the digester is inconclusive, reason from the diff and prefer the higher level if unsure.

            \(breakageSection)

            SOURCE DIFF (\(input.baselineTag)..HEAD):\(truncation)
            ----------------------------------------
            \(input.sourceDiff)
            ----------------------------------------

            Respond with ONLY a JSON object matching the SemverModelVerdict schema:
            { "proposedLevel": "patch|minor|major", "changelog": "...", "rationale": "..." }
            """
    }
}
