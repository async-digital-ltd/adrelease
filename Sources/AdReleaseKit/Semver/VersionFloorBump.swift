extension VersionFloor {
    /// The version produced by applying a SemVer `level` bump to this one:
    /// `.major` → `(M+1).0.0`, `.minor` → `M.(m+1).0`, `.patch` → `M.m.(p+1)`.
    ///
    /// Used to derive a node's new tag from its baseline once the level is known — a semver
    /// decision for a seed, the engine's default for a dependent. Pure arithmetic: no pre-release or
    /// build-metadata handling (the cascade models only released versions), and a major bump zeroes
    /// the lower components exactly as SwiftPM's own version ordering expects.
    public func bumped(_ level: SemverLevel) -> VersionFloor {
        switch level {
        case .major:
            return VersionFloor(major: major + 1, minor: 0, patch: 0)
        case .minor:
            return VersionFloor(major: major, minor: minor + 1, patch: 0)
        case .patch:
            return VersionFloor(major: major, minor: minor, patch: patch + 1)
        }
    }
}
