/// The single model touchpoint for compile repair. No live model was ever connected; only this
/// protocol and a stub ship. A throw is treated by
/// the loop as a *failed attempt that yielded no edits* — never a crash, never a silent skip.
public protocol CompileRepairer: Sendable {
    func proposeRepair(for request: RepairRequest) async throws -> RepairProposal
}

/// Re-VERIFY one node. Injected so the loop is tested with a scripted verifier (no real builds). A
/// throw means the build *infrastructure* failed (not a compile error) — the loop halts the cascade
/// rather than miscounting it as an attempt.
public protocol NodeVerifier: Sendable {
    func verify(_ node: PackageID) async throws -> VerifyOutcome
}

/// Apply a `SourceEdit` set to the worktree and snapshot/restore it. Injected so the loop is tested
/// in memory; the live impl edits files in the isolated worktree.
public protocol RepairWorkspace: Sendable {
    /// The current text of the files the failures point at (becomes `RepairRequest.editableFiles`).
    func snapshotFiles(_ paths: [String], in node: PackageID) async throws -> [RepairableFile]
    /// Apply edits. The loop has already refused any path the model was not given. Throws on a
    /// non-unique/absent `oldString`, or on a path outside the worktree — the loop catches it, treats
    /// the attempt as failed, and feeds it back to the model.
    func apply(_ edits: [SourceEdit], in node: PackageID) async throws
    /// Hard-restore the node's worktree to its pre-repair state. Called on every halt so a halted
    /// cascade leaves no partial edits behind. Idempotent.
    func restore(_ node: PackageID) async throws
}

/// Deterministic, zero-I/O `CompileRepairer` for tests and the engine's no-model fallback. Drives a
/// scripted sequence of proposals. The default scripts a single concession — the safe no-op (the
/// engine halts and never tags).
public struct StubCompileRepairer: CompileRepairer {
    private let proposals: [RepairProposal]

    public init(
        proposals: [RepairProposal] = [
            RepairProposal(edits: [], concededUnfixable: true, rationale: "stub: no repair")
        ]
    ) {
        self.proposals = proposals
    }

    public func proposeRepair(for request: RepairRequest) async throws -> RepairProposal {
        // attempt is 1-based; clamp to the last scripted proposal so an over-long loop keeps getting
        // the final scripted answer rather than trapping.
        proposals[min(request.attempt - 1, proposals.count - 1)]
    }
}

/// The JSON structured-output schema the release skill enforces on the model's `proposeRepair` call — the
/// wire form of `RepairProposal`. Concession ⟺ empty edits is enforced in the description and
/// re-checked by the engine.
public enum RepairProposalSchema {
    private static let concededDescription =
        "True ONLY when this break cannot be fixed by editing downstream source (a removed symbol "
        + "with no replacement, or a change needing a human design decision). When true, 'edits' MUST "
        + "be empty. Do not concede merely because you are unsure — propose your best edit; the "
        + "engine will verify it."
    private static let editsDescription =
        "Exact-string replacements to apply before re-building. Empty ONLY when conceding. Never "
        + "claim the build will pass — the engine decides that."
    private static let oldStringDescription =
        "Exact substring to replace. MUST occur exactly once in that file's current contents."

    public static let json = #"""
        {
          "$schema": "http://json-schema.org/draft-07/schema#",
          "title": "RepairProposal",
          "type": "object",
          "additionalProperties": false,
          "required": ["edits", "concededUnfixable", "rationale"],
          "properties": {
            "concededUnfixable": { "type": "boolean", "description": "\#(concededDescription)" },
            "edits": {
              "type": "array",
              "description": "\#(editsDescription)",
              "items": {
                "type": "object",
                "additionalProperties": false,
                "required": ["path", "oldString", "newString"],
                "properties": {
                  "path": { "type": "string", "description": "Repo-relative path; one of the editableFiles paths." },
                  "oldString": { "type": "string", "description": "\#(oldStringDescription)" },
                  "newString": { "type": "string", "description": "The replacement text." }
                }
              }
            },
            "rationale": {
              "type": "string",
              "minLength": 1,
              "description": "One sentence: what changed upstream and how this edit (or concession) follows from it."
            }
          }
        }
        """#
}
