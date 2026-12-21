import Foundation

/// The one way a test runs `git` to build or inspect a fixture repository, isolated from the git
/// configuration of the machine running the suite.
///
/// A fixture subprocess otherwise inherits the developer's global and system git config, and with
/// it any `core.hooksPath`. On a machine whose global pre-commit hook refuses a commit on `main`,
/// every fixture that committed twice on `main` failed with that hook's denial, while CI, whose
/// runner has no global hooks, stayed green. Routing every fixture invocation
/// through here means none of them reads a global or system config file, so none can pick up a
/// hook, a signing requirement, an excludes file, or a default identity from the host.
///
/// Scope: fixture setup and inspection only. Production git, meaning `LiveGitGateway` as the
/// integration suites drive it against these fixtures, still runs with the test process's own
/// environment and keeps honouring the user's hooks. Its commits land on release branches, not on
/// `main`, so the branch guard has nothing to refuse there.
enum FixtureGit {
    struct Failure: Error, CustomStringConvertible {
        let command: String
        let stderr: String
        var description: String { "fixture git failed: \(command)\n\(stderr)" }
    }

    /// The committer identity every fixture commit carries, since no global config supplies one.
    static let userName = "adrelease test"
    static let userEmail = "test@example.com"

    /// The environment every fixture `git` runs with. It starts from the test process's own
    /// environment (so `PATH` still finds `git`), then:
    /// - drops every inherited `GIT_*` variable, because one such as `GIT_DIR` from an enclosing
    ///   hook would redirect the fixture to another repository;
    /// - points the global config at `/dev/null` and switches the system config off, which removes
    ///   `core.hooksPath` and every other per-machine setting;
    /// - points `XDG_CONFIG_HOME` at `/dev/null`, because git reads `$XDG_CONFIG_HOME/git/ignore`
    ///   and `.../attributes` even with no global config, and a host excludes file could change
    ///   what `git add -A` stages;
    /// - sets the author and committer identity explicitly, since nothing else now provides one.
    static let environment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["XDG_CONFIG_HOME"] = "/dev/null"
        environment["GIT_AUTHOR_NAME"] = userName
        environment["GIT_AUTHOR_EMAIL"] = userEmail
        environment["GIT_COMMITTER_NAME"] = userName
        environment["GIT_COMMITTER_EMAIL"] = userEmail
        return environment
    }()

    /// Collects the stderr bytes read on a background thread. Written by exactly one detached
    /// thread and read only after that thread signals completion, so the access is ordered, hence
    /// the `@unchecked Sendable`.
    private final class StandardErrorBox: @unchecked Sendable {
        var data = Data()
    }

    /// Runs `git` with `arguments` under ``environment`` and returns its stdout, throwing
    /// ``Failure`` on a non-zero exit. When `directory` is given, the command runs as
    /// `git -C <directory> …`. stderr is drained on a background thread so a chatty command cannot
    /// fill the pipe buffer and deadlock while stdout is being read.
    @discardableResult
    static func run(_ arguments: [String], in directory: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let location = directory.map { ["-C", $0] } ?? []
        process.arguments = ["git"] + location + arguments
        process.environment = environment
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error

        let errorBox = StandardErrorBox()
        let errorDrained = DispatchSemaphore(value: 0)
        let errorReader = error.fileHandleForReading
        Thread.detachNewThread {
            errorBox.data = errorReader.readDataToEndOfFile()
            errorDrained.signal()
        }

        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errorDrained.wait()

        guard process.terminationStatus == 0 else {
            throw Failure(
                command: "git " + arguments.joined(separator: " "),
                stderr: String(data: errorBox.data, encoding: .utf8) ?? "")
        }
        return String(data: outputData, encoding: .utf8) ?? ""
    }
}
