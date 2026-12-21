import AdReleaseKit
import Foundation
import Testing

@Suite("Manifest floor rewrite")
struct ManifestFloorRewriteTests {
    // network-kit's real shape: an inline `from:` caret (internal) co-located with an `.upToNextMinor`
    // (external) in the same array — the adversarial trap the writer must not corrupt.
    private let networkKit = """
        // swift-tools-version:6.0
        import PackageDescription
        let package = Package(
            name: "network-kit",
            dependencies: [
                .package(url: "git@github.com:example-org/telemetry-kit.git", from: "1.0.0"),
                .package(url: "https://github.com/pointfreeco/swift-nonempty", .upToNextMinor(from: "0.5.0")),
            ],
            targets: []
        )
        """

    // A real shape: a multi-line `.package(` with `from:` on its own line.
    private let walletKit = """
        // swift-tools-version:6.0
        import PackageDescription
        let package = Package(
            name: "wallet-kit",
            dependencies: [
                .package(
                    url: "git@github.com:example-org/media-kit.git",
                    from: "1.3.0"
                ),
                .package(url: "https://github.com/jpsim/Yams", from: "5.0.0"),
            ],
            targets: []
        )
        """

    private func floor(_ string: String) throws -> VersionFloor {
        try #require(VersionFloor(string))
    }

    @Test("Inline major bump edits only the target's from: floor; the co-located upToNextMinor is untouched")
    func inlineMajorBump() throws {
        let result = try ManifestFloorRewrite.rewrite(
            networkKit,
            applying: ManifestFloorEdit(
                dependencyURL: "git@github.com:example-org/telemetry-kit.git",
                dependent: "network-kit",
                dependency: "telemetry-kit",
                oldFloor: try floor("1.0.0"),
                newFloor: try floor("2.0.0")))

        let expected = networkKit.replacingThe("from: \"1.0.0\"", with: "from: \"2.0.0\"")
        #expect(result == expected)
        #expect(result.contains("from: \"2.0.0\""))
        #expect(result.contains(".upToNextMinor(from: \"0.5.0\")"))  // external dep untouched
    }

    @Test("Multi-line major bump changes only the version digits on the from: line")
    func multiLineMajorBump() throws {
        let result = try ManifestFloorRewrite.rewrite(
            walletKit,
            applying: ManifestFloorEdit(
                dependencyURL: "git@github.com:example-org/media-kit.git",
                dependent: "wallet-kit",
                dependency: "media-kit",
                oldFloor: try floor("1.3.0"),
                newFloor: try floor("2.0.0")))

        let expected = walletKit.replacingThe("from: \"1.3.0\"", with: "from: \"2.0.0\"")
        #expect(result == expected)
        #expect(result.contains("from: \"5.0.0\""))  // Yams untouched
    }

    @Test("Targeting an upToNextMinor dependency is rejected (writer only edits plain from: carets)")
    func upToNextMinorRejected() throws {
        #expect(throws: AdReleaseError.self) {
            try ManifestFloorRewrite.rewrite(
                networkKit,
                applying: ManifestFloorEdit(
                    dependencyURL: "https://github.com/pointfreeco/swift-nonempty",
                    dependent: "network-kit",
                    dependency: "swift-nonempty",
                    oldFloor: try floor("0.5.0"),
                    newFloor: try floor("1.0.0")))
        }
    }

    @Test("A dependency URL not present in the manifest throws targetNotFound")
    func unknownDependency() throws {
        #expect(throws: AdReleaseError.self) {
            try ManifestFloorRewrite.rewrite(
                networkKit,
                applying: ManifestFloorEdit(
                    dependencyURL: "git@github.com:example-org/not-here.git",
                    dependent: "network-kit",
                    dependency: "not-here",
                    oldFloor: try floor("1.0.0"),
                    newFloor: try floor("2.0.0")))
        }
    }

    @Test("A floor that disagrees with the manifest throws floorMismatch specifically (no edit)")
    func floorMismatch() throws {
        let edit = ManifestFloorEdit(
            dependencyURL: "git@github.com:example-org/telemetry-kit.git",
            dependent: "network-kit",
            dependency: "telemetry-kit",
            oldFloor: try floor("9.9.9"),  // wrong old floor
            newFloor: try floor("10.0.0"))
        #expect {
            try ManifestFloorRewrite.rewrite(networkKit, applying: edit)
        } throws: { error in
            guard case AdReleaseError.floorMismatch = error else { return false }
            return true
        }
    }

    @Test("A `from:` inside a comment within the span is ignored; only the real edge is bumped")
    func fromInsideCommentIgnored() throws {
        let manifest = """
            let package = Package(
                dependencies: [
                    .package(  // was bumped from: "9.9.9" last week
                        url: "git@github.com:example-org/dep.git",
                        from: "1.0.0"
                    ),
                ]
            )
            """
        let result = try ManifestFloorRewrite.rewrite(
            manifest,
            applying: ManifestFloorEdit(
                dependencyURL: "git@github.com:example-org/dep.git",
                dependent: "consumer",
                dependency: "dep",
                oldFloor: try floor("1.0.0"),
                newFloor: try floor("2.0.0")))
        #expect(result.contains("from: \"9.9.9\""))  // the comment is untouched
        #expect(result.contains("from: \"2.0.0\""))  // the real edge is bumped
    }

    @Test("Matching tolerates a .git suffix difference between the edit URL and the source")
    func gitSuffixTolerant() throws {
        // Source carries `.git`; the edit URL omits it — normalisation makes them match.
        let result = try ManifestFloorRewrite.rewrite(
            networkKit,
            applying: ManifestFloorEdit(
                dependencyURL: "git@github.com:example-org/telemetry-kit",  // no .git
                dependent: "network-kit",
                dependency: "telemetry-kit",
                oldFloor: try floor("1.0.0"),
                newFloor: try floor("2.0.0")))
        #expect(result.contains("from: \"2.0.0\""))
    }

    @Test("Two declarations of the same URL are rejected as ambiguous")
    func ambiguousDeclaration() throws {
        let duplicated = """
            let package = Package(
                name: "x",
                dependencies: [
                    .package(url: "git@github.com:example-org/dep.git", from: "1.0.0"),
                    .package(url: "git@github.com:example-org/dep.git", from: "1.0.0"),
                ]
            )
            """
        #expect(throws: AdReleaseError.self) {
            try ManifestFloorRewrite.rewrite(
                duplicated,
                applying: ManifestFloorEdit(
                    dependencyURL: "git@github.com:example-org/dep.git",
                    dependent: "x",
                    dependency: "dep",
                    oldFloor: try floor("1.0.0"),
                    newFloor: try floor("2.0.0")))
        }
    }
}

extension String {
    /// Replaces the single expected occurrence; fails loudly in tests if it isn't unique.
    fileprivate func replacingThe(_ target: String, with replacement: String) -> String {
        let parts = components(separatedByString: target)
        precondition(parts.count == 2, "expected exactly one occurrence of \(target)")
        return parts[0] + replacement + parts[1]
    }

    /// Foundation-free split on a substring (tests don't import Foundation's String.range(of:)).
    fileprivate func components(separatedByString separator: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var index = startIndex
        while index < endIndex {
            if self[index...].hasPrefix(separator) {
                pieces.append(current)
                current = ""
                index = self.index(index, offsetBy: separator.count)
            } else {
                current.append(self[index])
                index = self.index(after: index)
            }
        }
        pieces.append(current)
        return pieces
    }
}
