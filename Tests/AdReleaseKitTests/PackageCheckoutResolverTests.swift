import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Resolution must work for both checkout layouts the engine sees in the wild: flat
/// (`<root>/<id>/Package.swift`) and nested (`<root>/<id>/<id>/Package.swift`, with `<root>/<id>` a
/// non-git wrapper folder). The nested case is the one that broke in practice — every git seam was building
/// `<root>/<id>` directly and failing on double-nested checkouts. Build and worktree
/// copies of `Package.swift` must never be mistaken for the real one.
@Suite("PackageCheckoutResolver layout resolution")
struct PackageCheckoutResolverTests {
    /// Creates a throwaway checkout root and returns its path plus a cleanup closure.
    private func makeRoot() throws -> (root: String, cleanup: () -> Void) {
        let root = NSTemporaryDirectory() + "adrelease-resolver-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return (root, { try? FileManager.default.removeItem(atPath: root) })
    }

    private func writeManifest(at directory: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try "// swift-tools-version:6.0\n".write(
            toFile: directory + "/Package.swift", atomically: true, encoding: .utf8)
    }

    @Test("Flat layout resolves to <root>/<id>")
    func flatLayout() throws {
        let (root, cleanup) = try makeRoot()
        defer { cleanup() }
        let packageDir = root + "/telemetry-kit"
        try writeManifest(at: packageDir)

        let resolved = try PackageCheckoutResolver(checkoutRoot: root).directory(for: "telemetry-kit")
        #expect(resolved == packageDir)
    }

    @Test("Nested layout resolves to <root>/<id>/<id>, not the wrapper folder")
    func nestedLayout() throws {
        let (root, cleanup) = try makeRoot()
        defer { cleanup() }
        // <root>/text-kit is a non-git wrapper; the real repo + manifest live one level deeper.
        let innerDir = root + "/text-kit/text-kit"
        try writeManifest(at: innerDir)

        let resolved = try PackageCheckoutResolver(checkoutRoot: root).directory(for: "text-kit")
        #expect(resolved == innerDir)
    }

    @Test("Build and worktree manifest copies are ignored, leaving a single real match")
    func excludesBuildAndWorktreeCopies() throws {
        let (root, cleanup) = try makeRoot()
        defer { cleanup() }
        let packageDir = root + "/data-kit"
        try writeManifest(at: packageDir)
        // A resolved dependency under .build and a worktree copy under .claude both carry Package.swift.
        try writeManifest(at: packageDir + "/.build/checkouts/some-dep")
        try writeManifest(at: packageDir + "/.claude/worktrees/feature")

        let resolved = try PackageCheckoutResolver(checkoutRoot: root).directory(for: "data-kit")
        #expect(resolved == packageDir)
    }

    @Test("Missing checkout throws manifestNotFound")
    func missingCheckoutThrows() throws {
        let (root, cleanup) = try makeRoot()
        defer { cleanup() }

        #expect(throws: AdReleaseError.manifestNotFound("absent", searchedUnder: root + "/absent")) {
            try PackageCheckoutResolver(checkoutRoot: root).directory(for: "absent")
        }
    }

    @Test("Two genuine manifests are ambiguous and throw multipleManifests")
    func ambiguousManifestsThrow() throws {
        let (root, cleanup) = try makeRoot()
        defer { cleanup() }
        let base = root + "/ambiguous"
        try writeManifest(at: base + "/a")
        try writeManifest(at: base + "/b")

        #expect(throws: AdReleaseError.self) {
            try PackageCheckoutResolver(checkoutRoot: root).directory(for: "ambiguous")
        }
    }
}
