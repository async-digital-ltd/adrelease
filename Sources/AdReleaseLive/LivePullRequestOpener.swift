import AdReleaseKit
import Foundation

/// The production `PullRequestOpening`: a thin `gh pr create` wrapper (via the merged
/// `PullRequestPublisher`) bound to one node's `owner/repo`.
public struct LivePullRequestOpener: PullRequestOpening {
    private let repository: String

    public init(repository: String) {
        self.repository = repository
    }

    public func openPullRequest(title: String, body: String, head: String, base: String) throws -> String {
        // Idempotent: a resumed node may already have its branch + open PR from a prior killed run.
        // Re-creating would fail, so reuse the existing PR's URL when one is open for this head.
        if let existing = try existingPullRequestURL(head: head) {
            return existing
        }
        return try PullRequestPublisher(repository: repository).open(title: title, body: body, head: head, base: base)
    }

    private func existingPullRequestURL(head: String) throws -> String? {
        let result = try Subprocess.run(
            "gh",
            ["pr", "list", "--repo", repository, "--head", head, "--state", "open", "--json", "url",
             "--jq", ".[0].url"])
        guard result.terminationStatus == 0 else { return nil }  // no auth / none — fall through to create
        let url = result.standardOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.hasPrefix("https://") ? url : nil
    }
}

/// Resolves a checkout's `owner/repo` from its `origin` remote — the slug `gh` needs and the one place
/// the cascade learns which repo (and owner namespace) a node lives in, rather than hardcoding it.
public enum GitRemoteSlug {
    public static func resolve(checkoutPath: String) throws -> String {
        let result = try Subprocess.run("git", ["-C", checkoutPath, "remote", "get-url", "origin"])
        guard result.terminationStatus == 0 else {
            throw AdReleaseError.gitCommandFailed(
                command: "git remote get-url origin (\(checkoutPath))", detail: result.standardErrorText)
        }
        let url = result.standardOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        return try parse(url)
    }

    /// Parse `owner/repo` from either remote form:
    /// `git@github.com:owner/repo.git` or `https://github.com/owner/repo(.git)`.
    ///
    /// The host is matched *anchored* (`@github.com:` / `://github.com/`), not as a bare substring, so a
    /// GitHub Enterprise or lookalike host (`github.company.com`, `notgithub.com`) is rejected rather
    /// than mis-parsed into a wrong `--repo` slug.
    public static func parse(_ url: String) throws -> String {
        var trimmed = url
        if trimmed.hasSuffix(".git") { trimmed = String(trimmed.dropLast(4)) }
        let tail: Substring
        if let range = trimmed.range(of: "@github.com:") {
            tail = trimmed[range.upperBound...]
        } else if let range = trimmed.range(of: "://github.com/") {
            tail = trimmed[range.upperBound...]
        } else {
            throw AdReleaseError.commandFailed(command: "parse remote", detail: "not a github.com remote: '\(url)'")
        }
        let parts = tail.split(separator: "/").map(String.init)
        guard parts.count >= 2 else {
            throw AdReleaseError.commandFailed(command: "parse remote", detail: "cannot read owner/repo from '\(url)'")
        }
        return parts.suffix(2).joined(separator: "/")
    }
}
