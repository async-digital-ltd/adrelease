/// The engine's sole I/O seam. The engine asks a provider for the managed-package universe
/// and for each package's dumped manifest, and does nothing else — no filesystem walking, no
/// subprocesses. `AdReleaseLive` implements this against `swift package dump-package`; tests
/// implement it in memory, so the engine is exercised with zero subprocesses.
///
/// There is, by design, no method that writes anything. "Read-only, no side effects" is a
/// structural property of this protocol, not a promise the implementation makes.
public protocol ManifestProvider: Sendable {
    /// The node universe (ids + internal owners). Source of truth for who is in the graph.
    func managedPackages() throws -> ManagedPackages
    /// The decoded `dump-package` output for one managed package. Throwing here aborts planning
    /// — a missing or unreadable manifest could hide an edge, so it must never be swallowed.
    func manifest(for id: PackageID) throws -> DumpedManifest
    /// The raw `Package.swift` source for one managed package. `dump-package` reports only the
    /// *resolved* requirement and discards the declaration's shape, so the plan phase reads this
    /// separately to verify a caret edge is actually rewritable before any tag is public.
    /// Throwing here aborts planning, for the same reason `manifest(for:)` does.
    func manifestText(for id: PackageID) throws -> String
}
