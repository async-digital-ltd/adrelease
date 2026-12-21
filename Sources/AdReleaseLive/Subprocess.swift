import Foundation

/// A lock-guarded box so each concurrent pipe drain writes its own storage rather than a shared
/// `var` captured across closures — unambiguously data-race-free for the reader and the compiler.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }
    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// A minimal subprocess runner that drains stdout and stderr concurrently before waiting on exit.
/// The concurrent drain is load-bearing: a serial read of one pipe can deadlock if the child fills
/// the other pipe's buffer (~64 KB on Darwin), for example a git or swift command emitting many
/// warnings.
///
/// `run` is synchronous and blocks its calling thread on the pipe drain, so call it off any
/// cooperative executor (not from `@MainActor` or an actor's executor). Because it blocks, the
/// drains deliberately do NOT run on the shared dispatch pool: see `startDrain`.
enum Subprocess {
    struct Result {
        let standardOutput: Data
        let standardError: Data
        let terminationStatus: Int32

        var standardErrorText: String {
            String(data: standardError, encoding: .utf8) ?? "(no stderr)"
        }

        var standardOutputText: String {
            String(data: standardOutput, encoding: .utf8) ?? ""
        }
    }

    /// Runs `executable` (resolved via `/usr/bin/env`) with `arguments`.
    static func run(_ executable: String, _ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        try process.run()

        let outputBox = DataBox()
        let errorBox = DataBox()
        let drained = DispatchSemaphore(value: 0)
        startDrain(of: standardOutput, into: outputBox, signalling: drained)
        startDrain(of: standardError, into: errorBox, signalling: drained)
        drained.wait()
        drained.wait()
        process.waitUntilExit()

        return Result(
            standardOutput: outputBox.value(),
            standardError: errorBox.value(),
            terminationStatus: process.terminationStatus)
    }

    /// Drains one pipe on a dedicated `Thread`, deliberately not on a `DispatchQueue`.
    ///
    /// Dispatch's default pool is capped near the active core count and does not overcommit. Every
    /// caller of `run` blocks a thread waiting on these drains, so once enough callers are in
    /// flight (a parallel test suite does exactly this) all of the pool's slots are held by blocked
    /// callers and the drain blocks can never be scheduled. The reads then never happen, the wait
    /// never returns, and the process hangs with no output at all. A dedicated thread is outside
    /// that pool and cannot be starved by it.
    private static func startDrain(
        of pipe: Pipe,
        into box: DataBox,
        signalling semaphore: DispatchSemaphore
    ) {
        let thread = Thread {
            box.set(pipe.fileHandleForReading.readDataToEndOfFile())
            semaphore.signal()
        }
        thread.name = "adrelease.subprocess.io"
        thread.start()
    }
}
