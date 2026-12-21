import AdReleaseKit
import Foundation

/// Persists and loads the resume ledger as JSON. A cascade writes its progress after each node so a
/// kill leaves a durable record to resume from.
public struct LedgerStore {
    public init() {}

    /// Loads the ledger at `path`, or nil if none exists yet (a fresh cascade).
    public func load(path: String) throws -> ResumeLedger? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode(ResumeLedger.self, from: data)
    }

    public func save(_ ledger: ResumeLedger, path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(ledger)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// A completed run must not become the starting point for a later release.
    public func retire(path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        try FileManager.default.removeItem(atPath: path)
    }
}

/// Opens a pull request via the `gh` CLI and returns its URL. A thin wrapper — the cascade records
/// the returned URL in the ledger so a resume never re-opens an existing PR.
public struct PullRequestPublisher {
    private let repository: String

    public init(repository: String) {
        self.repository = repository
    }

    public func open(title: String, body: String, head: String, base: String) throws -> String {
        let result = try Subprocess.run(
            "gh",
            [
                "pr", "create", "--repo", repository,
                "--head", head, "--base", base,
                "--title", title, "--body", body
            ])
        guard result.terminationStatus == 0 else {
            throw AdReleaseError.commandFailed(
                command: "gh pr create (\(head))", detail: result.standardErrorText)
        }
        // gh may print warnings to stdout; the PR URL is the last https:// line. Persisting a junk
        // value as `pullRequestURL` would falsely mark the PR step complete on resume, so validate.
        let output = result.standardOutputText
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard let url = lines.last(where: { $0.hasPrefix("https://") }) else {
            throw AdReleaseError.commandFailed(
                command: "gh pr create (\(head))", detail: "no PR URL in gh output: \(output)")
        }
        return url
    }
}
