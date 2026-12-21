import AdReleaseKit
import AdReleaseLive
import Foundation
import Testing

/// Hermetic fixtures for the `Verifier` seam itself: throwaway SwiftPM packages in a temp
/// directory, driven through the real `swift build` + `swift test` (the same pattern as the live
/// cascade harness, scoped down to the one stage under test).
///
/// `.serialized` for the same reason as the live cascade suite: each test shells out to real `swift`
/// invocations that contend on the shared global SwiftPM cache — serialising keeps the runtime
/// predictable. Slow by nature (real builds); that is the cost of covering the live seam.
@Suite("Verifier integration", .serialized)
struct VerifierIntegrationTests {
    @Test("A package with no test target passes VERIFY — building cleanly with no tests is not a failure")
    func testlessPackagePasses() throws {
        // Regression: `swift test` on a test-less package exits non-zero with
        // "error: no tests found; create a target in the 'Tests' directory", which used to fail
        // the test stage and abort the node ("no applicable repair").
        let fixture = try makePackage(named: "testless", module: "Testless", testBody: nil)
        defer { try? FileManager.default.removeItem(atPath: fixture) }

        let result = Verifier().verify(packagePath: fixture)

        #expect(result == .passed)
    }

    @Test("A genuinely failing test still fails VERIFY at the test stage")
    func failingTestStillFailsTestStage() throws {
        // Guards the test-less carve-out from over-matching: only the no-tests condition passes; a real
        // test failure must keep returning a structured test-stage failure.
        let fixture = try makePackage(
            named: "failing", module: "Failing",
            testBody: "#expect(failingValue() == 2)")  // failingValue() returns 1
        defer { try? FileManager.default.removeItem(atPath: fixture) }

        let result = Verifier().verify(packagePath: fixture)

        #expect(result.failedStage == .test)
    }

    /// Writes a minimal single-target package under a unique temp root and returns its path.
    /// `testBody` nil → no `Tests/` directory and no test target at all (the test-less shape);
    /// non-nil → a trivial Swift Testing target whose single test asserts `testBody`.
    private func makePackage(named name: String, module: String, testBody: String?) throws -> String {
        let root = NSTemporaryDirectory() + "adrelease-verifier-" + UUID().uuidString
        let targets = if testBody != nil {
            """
            .target(name: "\(module)"),
                    .testTarget(name: "\(module)Tests", dependencies: ["\(module)"])
            """
        } else {
            ".target(name: \"\(module)\")"
        }
        try write(
            """
            // swift-tools-version:6.0
            import PackageDescription
            let package = Package(
                name: "\(name)",
                targets: [
                    \(targets)
                ]
            )

            """, to: root + "/Package.swift")
        try write(
            "public func \(name)Value() -> Int { 1 }\n",
            to: root + "/Sources/\(module)/\(module).swift")
        if let testBody {
            try write(
                """
                import Testing
                @testable import \(module)

                @Test func \(name)Check() {
                    \(testBody)
                }

                """, to: root + "/Tests/\(module)Tests/\(module)Tests.swift")
        }
        return root
    }

    private func write(_ contents: String, to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
