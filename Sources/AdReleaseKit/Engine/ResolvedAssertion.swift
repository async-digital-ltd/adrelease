/// Verifies, against the on-disk `Package.resolved`, that a `swift package update` actually moved a
/// dependency's pin — the cascade's source of truth, never the exit code of `update` (which is 0
/// even when a cached range keeps the old pin).
public enum ResolvedAssertion {
    /// Asserts the dependency's pin advanced to **at least** the released tag and stays **within the
    /// caret range** of `floor`.
    ///
    /// The predicate is `pinned >= released && pinned < floor.caretUpperBound` — deliberately *not*
    /// `pinned == released`: a caret resolves to the *highest* available tag in its range (a
    /// `from: "2.0.0"` may resolve to `2.4.1`), so an equality check would halt a perfectly healthy
    /// resolution. `>= released` still catches the "update did nothing" case, because the old pin is
    /// below the tag we just cut.
    public static func assertAdvanced(
        _ resolved: ResolvedManifest,
        dependency id: PackageID,
        released: VersionFloor,
        withinCaretFloor floor: VersionFloor
    ) throws {
        guard let pin = resolved.pin(for: id) else {
            throw AdReleaseError.resolvedPinMissing(id)
        }
        guard let raw = pin.state.version, let pinned = VersionFloor(raw) else {
            throw AdReleaseError.resolvedPinNotVersioned(id, found: pin.state.version ?? "(none)")
        }
        guard pinned >= released else {
            throw AdReleaseError.resolvedPinDidNotAdvance(id, released: released, found: pinned)
        }
        guard pinned < floor.caretUpperBound else {
            throw AdReleaseError.resolvedPinOutOfRange(id, floor: floor, found: pinned)
        }
    }
}
