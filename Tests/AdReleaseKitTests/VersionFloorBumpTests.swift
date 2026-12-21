import AdReleaseKit
import Testing

@Suite("VersionFloor bump arithmetic")
struct VersionFloorBumpTests {
    @Test(
        "A bump moves exactly the right component and zeroes the lower ones",
        arguments: [
            ("1.2.3", SemverLevel.patch, "1.2.4"),
            ("1.2.3", SemverLevel.minor, "1.3.0"),
            ("1.2.3", SemverLevel.major, "2.0.0"),
            ("2.1.0", SemverLevel.patch, "2.1.1"),
            ("0.5.2", SemverLevel.major, "1.0.0"),  // 0.x major → 1.0.0
            ("0.5.2", SemverLevel.minor, "0.6.0"),
            ("0.0.0", SemverLevel.patch, "0.0.1")
        ])
    func bump(from start: String, by level: SemverLevel, to expected: String) throws {
        let base = try #require(VersionFloor(start))
        let want = try #require(VersionFloor(expected))
        #expect(base.bumped(level) == want)
    }

    @Test("A major bump always lands on x.0.0 regardless of the minor/patch it started from")
    func majorZeroesLowerComponents() {
        #expect(VersionFloor(major: 4, minor: 9, patch: 7).bumped(.major) == VersionFloor(major: 5, minor: 0, patch: 0))
    }
}
