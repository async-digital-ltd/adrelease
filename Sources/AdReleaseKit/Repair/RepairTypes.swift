/// One semantic change in a dependency's public surface. The `kind` set is closed and small — it
/// covers the breakages a major bump actually causes downstream. The acceptance case (a renamed API)
/// is `.renamed`. A differ that sees something it can't classify emits `.other` with a note, so the
/// repairer still sees it rather than it being silently dropped.
public struct APIChange: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        case renamed
        case signatureChanged
        case removed
        case accessLowered
        case requirementAdded
        case other
    }

    public let kind: Kind
    public let oldSymbol: String
    public let newSymbol: String?
    public let note: String?

    public init(kind: Kind, oldSymbol: String, newSymbol: String?, note: String? = nil) {
        self.kind = kind
        self.oldSymbol = oldSymbol
        self.newSymbol = newSymbol
        self.note = note
    }
}

/// The API delta between the dependency's OLD resolved tag and the NEW one being cascaded. Built by
/// the engine when it can (symbol-graph diff), degrading to raw interface text or nothing. The
/// repairer must function with `changes` empty — then the build errors are the sole signal. Additive
/// only, so a richer differ can grow `changes` later without a schema break.
public struct DependencyAPIDiff: Sendable, Codable, Equatable {
    public let dependency: PackageID
    public let fromVersion: VersionFloor
    public let toVersion: VersionFloor
    public let changes: [APIChange]
    public let rawInterfaceBefore: String?
    public let rawInterfaceAfter: String?

    public init(
        dependency: PackageID,
        fromVersion: VersionFloor,
        toVersion: VersionFloor,
        changes: [APIChange] = [],
        rawInterfaceBefore: String? = nil,
        rawInterfaceAfter: String? = nil
    ) {
        self.dependency = dependency
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.changes = changes
        self.rawInterfaceBefore = rawInterfaceBefore
        self.rawInterfaceAfter = rawInterfaceAfter
    }

    /// True when there were no structured changes and no interface text — the repairer works blind
    /// off build errors alone. Lowers confidence but does not skip repair (a rename is often
    /// inferable from the error text).
    public var isBlind: Bool {
        changes.isEmpty && rawInterfaceBefore == nil && rawInterfaceAfter == nil
    }
}

/// One compiler diagnostic from a failed VERIFY, parsed into the minimum the repairer needs. The
/// engine parses these out of build output; the repairer never parses raw build logs.
public struct BuildFailure: Sendable, Codable, Equatable {
    /// Repo-relative path of the offending file within the downstream package.
    public let file: String
    public let line: Int
    public let column: Int?
    public let message: String
    public let snippet: String?

    public init(file: String, line: Int, column: Int? = nil, message: String, snippet: String? = nil) {
        self.file = file
        self.line = line
        self.column = column
        self.message = message
        self.snippet = snippet
    }
}

/// A read-only snapshot of one editable source file. The engine supplies the full current text of
/// every file implicated by the failures (and only those), so the model edits against ground truth
/// and may only return edits to paths present here — the blast-radius fence.
public struct RepairableFile: Sendable, Codable, Equatable {
    public let path: String
    public let contents: String

    public init(path: String, contents: String) {
        self.path = path
        self.contents = contents
    }
}

/// One precise, mechanically-applicable source edit: exact-string replacement keyed to a file plus
/// the literal old text (NOT line numbers, NOT a unified diff). `oldString` must occur exactly once
/// in the file's current text, or the engine rejects the edit rather than guess.
public struct SourceEdit: Sendable, Codable, Equatable {
    public let path: String
    public let oldString: String
    public let newString: String

    public init(path: String, oldString: String, newString: String) {
        self.path = path
        self.oldString = oldString
        self.newString = newString
    }
}

/// Everything the repairer is given for ONE attempt. Pure data. Re-issued each retry with the new
/// failures from the latest VERIFY (and an incremented `attempt`), so the model sees the consequence
/// of its previous edits.
public struct RepairRequest: Sendable, Codable, Equatable {
    public let target: PackageID
    public let apiDiff: DependencyAPIDiff
    public let failures: [BuildFailure]
    public let editableFiles: [RepairableFile]
    public let attempt: Int
    public let maxAttempts: Int
    public let priorRejectedEdits: [SourceEdit]

    public init(
        target: PackageID,
        apiDiff: DependencyAPIDiff,
        failures: [BuildFailure],
        editableFiles: [RepairableFile],
        attempt: Int,
        maxAttempts: Int,
        priorRejectedEdits: [SourceEdit] = []
    ) {
        self.target = target
        self.apiDiff = apiDiff
        self.failures = failures
        self.editableFiles = editableFiles
        self.attempt = attempt
        self.maxAttempts = maxAttempts
        self.priorRejectedEdits = priorRejectedEdits
    }

    public var isLastAttempt: Bool { attempt >= maxAttempts }
}

/// The repairer's answer to ONE request. It proposes edits OR concedes — it NEVER claims the build
/// now passes. Only the engine's re-VERIFY decides success; that asymmetry is the safety property,
/// which is why there is no `success` field.
public struct RepairProposal: Sendable, Codable, Equatable {
    public let edits: [SourceEdit]
    public let concededUnfixable: Bool
    public let rationale: String

    public init(edits: [SourceEdit], concededUnfixable: Bool, rationale: String) {
        self.edits = edits
        self.concededUnfixable = concededUnfixable
        self.rationale = rationale
    }

    public var isConcession: Bool { concededUnfixable }
    public var isActionable: Bool { !edits.isEmpty && !concededUnfixable }
}

/// What a single VERIFY pass produced. The repair loop consumes this; it never runs the build itself.
public enum VerifyOutcome: Sendable, Equatable {
    case passed
    case failed(failures: [BuildFailure])
}

/// The terminal state of repairing ONE node.
public enum RepairLoopResult: Sendable, Equatable {
    /// VERIFY passed (possibly after applied edits). The cascade may tag this node.
    case repaired(attemptsUsed: Int)
    /// Halted. The cascade MUST stop and MUST NOT tag this node or anything downstream. The worktree
    /// has already been restored.
    case halted(RepairHaltReport)
}

/// Why a repair loop halted, and everything the skill needs to tell the human.
public struct RepairHaltReport: Sendable, Codable, Equatable {
    public enum Reason: String, Sendable, Codable {
        case exhausted
        case conceded
        case malformedProposals
        case infrastructureFailed
    }

    public let node: PackageID
    public let dependency: PackageID
    public let fromVersion: VersionFloor
    public let toVersion: VersionFloor
    public let reason: Reason
    public let attemptsUsed: Int
    public let finalFailures: [BuildFailure]
    public let lastRationale: String
    /// Nodes downstream of `node` that were therefore not processed.
    public let abandonedDownstream: [PackageID]

    public init(
        node: PackageID,
        dependency: PackageID,
        fromVersion: VersionFloor,
        toVersion: VersionFloor,
        reason: Reason,
        attemptsUsed: Int,
        finalFailures: [BuildFailure],
        lastRationale: String,
        abandonedDownstream: [PackageID]
    ) {
        self.node = node
        self.dependency = dependency
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.reason = reason
        self.attemptsUsed = attemptsUsed
        self.finalFailures = finalFailures
        self.lastRationale = lastRationale
        self.abandonedDownstream = abandonedDownstream
    }
}
