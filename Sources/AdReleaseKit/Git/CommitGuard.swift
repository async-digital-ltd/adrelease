/// The pre-commit assertion: the staged set MUST equal
/// the intended pathspec, exactly. Anything else — a stray file left staged, a
/// pathspec that matched more than intended — is rejected before the commit happens.
public enum CommitGuard {
    /// Throws `AdReleaseError.unexpectedStagedChanges` unless `staged` equals `expected` exactly.
    public static func assertStaged(_ staged: Set<String>, matches expected: Set<String>) throws {
        guard staged == expected else {
            throw AdReleaseError.unexpectedStagedChanges(
                expected: expected.sorted(), actual: staged.sorted())
        }
    }
}
