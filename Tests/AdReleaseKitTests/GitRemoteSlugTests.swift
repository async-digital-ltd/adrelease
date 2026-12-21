import AdReleaseKit
import AdReleaseLive
import Testing

@Suite("Git remote slug parsing")
struct GitRemoteSlugTests {
    @Test(
        "Parses SSH and HTTPS remotes, with or without a .git suffix",
        arguments: [
            ("git@github.com:example-org/tools.git", "example-org/tools"),
            ("git@github.com:example-user/symbol-kit", "example-user/symbol-kit"),
            ("https://github.com/example-org/sample-app.git", "example-org/sample-app"),
            ("https://github.com/example-org/sample-app", "example-org/sample-app")
        ])
    func parsesKnownForms(_ url: String, _ expected: String) throws {
        #expect(try GitRemoteSlug.parse(url) == expected)
    }

    @Test(
        "Rejects a non-github or lookalike host rather than mis-parsing it into a wrong slug",
        arguments: [
            "git@github.company.com:acme/repo.git",  // GitHub Enterprise
            "https://notgithub.com/acme/repo",        // lookalike
            "git@gitlab.com:acme/repo.git"            // different host
        ])
    func rejectsLookalikeHosts(_ url: String) {
        #expect(throws: AdReleaseError.self) { try GitRemoteSlug.parse(url) }
    }
}
