/// The outcome of verifying a propagated node (build / test / lint, in the isolated worktree).
/// Verification failure is a *value*, not a thrown error: the engine inspects it to decide whether
/// to advance, or to hand a structured `VerificationFailure` to the repair seam.
public struct VerificationResult: Sendable, Equatable {
    public enum Stage: String, Sendable, Codable {
        case build
        case test
        case lint
    }

    /// The first stage that failed, or nil if all stages passed.
    public let failedStage: Stage?
    public let exitCode: Int32?
    /// A bounded tail of the failing stage's combined stdout+stderr.
    public let combinedLog: String

    public init(failedStage: Stage?, exitCode: Int32?, combinedLog: String) {
        self.failedStage = failedStage
        self.exitCode = exitCode
        self.combinedLog = combinedLog
    }

    public static let passed = VerificationResult(failedStage: nil, exitCode: nil, combinedLog: "")

    public var passed: Bool { failedStage == nil }
}

/// The structured input the compile repairer consumes — never an opaque exit code. The verifier guarantees
/// a failure carries the stage and the diagnostics the repairer reasons over.
public struct VerificationFailure: Sendable, Codable {
    public let dependent: PackageID
    public let dependency: PackageID
    public let attemptedFloor: VersionFloor
    public let stage: VerificationResult.Stage
    public let log: String

    public init(
        dependent: PackageID,
        dependency: PackageID,
        attemptedFloor: VersionFloor,
        stage: VerificationResult.Stage,
        log: String
    ) {
        self.dependent = dependent
        self.dependency = dependency
        self.attemptedFloor = attemptedFloor
        self.stage = stage
        self.log = log
    }
}
