import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Validates the IO seam that reads a manifest file, applies the pure rewrite, and writes it back.
/// The full `swift package update` → `Package.resolved` → build cascade across real interdependent
/// packages is exercised by the end-to-end acceptance suite, not here.
@Suite("Manifest floor writer IO")
struct PropagationIOIntegrationTests {
    @Test("rewriteFloor edits the file on disk and leaves the rest byte-identical")
    func writerRoundTrip() throws {
        let manifest = """
            // swift-tools-version:6.0
            import PackageDescription
            let package = Package(
                name: "consumer",
                dependencies: [
                    .package(url: "git@github.com:example-org/dep.git", from: "1.2.0"),
                    .package(url: "https://github.com/pointfreeco/swift-nonempty", .upToNextMinor(from: "0.5.0")),
                ]
            )
            """
        let dir = NSTemporaryDirectory() + "adrelease-writer-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/Package.swift"
        try manifest.write(toFile: path, atomically: true, encoding: .utf8)

        try ManifestFloorWriter().rewriteFloor(
            manifestPath: path,
            applying: ManifestFloorEdit(
                dependencyURL: "git@github.com:example-org/dep.git",
                dependent: "consumer",
                dependency: "dep",
                oldFloor: try #require(VersionFloor("1.2.0")),
                newFloor: try #require(VersionFloor("2.0.0"))))

        let result = try String(contentsOfFile: path, encoding: .utf8)
        let expected = manifest.replacingOccurrences(of: "from: \"1.2.0\"", with: "from: \"2.0.0\"")
        #expect(result == expected)
        #expect(result.contains(".upToNextMinor(from: \"0.5.0\")"))  // untouched
    }
}
