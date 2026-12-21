import Foundation
import Testing

@testable import AdReleaseLive

/// A lock-guarded flag the parked tasks poll, used instead of a semaphore because
/// `DispatchSemaphore.wait` is unavailable inside an async context.
private final class ReleaseFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isReleased = false

    func release() {
        lock.lock()
        isReleased = true
        lock.unlock()
    }

    var released: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isReleased
    }
}

/// Regression cover for a subprocess deadlock. `Subprocess.run` blocks its caller while waiting on its
/// two pipe drains, so if those drains are scheduled on the shared dispatch pool, a pool with no
/// free worker can never run them. Nothing fails when that happens: the call hangs forever with no
/// output, which is how it stayed hidden while the whole suite passed.
@Suite("Subprocess concurrency")
struct SubprocessConcurrencyTests {
    /// Saturates the cooperative pool with parked tasks, then requires one `Subprocess.run` to
    /// complete anyway. That is the precise claim: a drain must not depend on a worker slot that
    /// something else could be holding.
    ///
    /// The parked tasks are released *before* the assertion, not after. Leaving the pool saturated
    /// across a failing `#expect` leaves the run unable to finish cleanly, which would turn a
    /// failing test back into the silent hang this test exists to eliminate. Releasing first is what
    /// makes the failure observable: against the pre-fix implementation this fails in about 20s and
    /// the run still completes.
    @Test("A run completes even when every pool worker is occupied")
    func runCompletesWhileThePoolIsSaturated() throws {
        let parkedTaskCount = ProcessInfo.processInfo.activeProcessorCount + 2
        let flag = ReleaseFlag()
        let parked = DispatchSemaphore(value: 0)

        for _ in 0..<parkedTaskCount {
            Task.detached {
                parked.signal()
                // Polling rather than suspending is the point: a suspended task frees its worker,
                // and a free worker is exactly what this test must deny the drains.
                while !flag.released { usleep(5_000) }
            }
        }
        // Saturation only counts once the tasks are actually running on the pool, not merely
        // enqueued. Only as many as there are worker slots can ever be running, and the rest of the
        // suite holds some of those, so the number that report in is a property of the machine, not
        // something to hard-code. Stop as soon as one wait comes up empty: that is the pool telling
        // us it has nothing left to start.
        var runningParkedTasks = 0
        while runningParkedTasks < parkedTaskCount {
            guard parked.wait(timeout: .now() + 0.5) == .success else { break }
            runningParkedTasks += 1
        }

        // The run goes on a dedicated thread so this measures the drains' independence from the
        // pool, not the caller's.
        let runFinished = DispatchSemaphore(value: 0)
        let thread = Thread {
            _ = try? Subprocess.run("sh", ["-c", "echo out; echo err 1>&2"])
            runFinished.signal()
        }
        thread.start()

        let completed = runFinished.wait(timeout: .now() + 20) == .success
        flag.release()

        #expect(
            completed,
            """
            Subprocess.run did not return within 20s while \(runningParkedTasks) pool workers were \
            occupied. Its pipe drains are waiting for a worker slot that will never free up.
            """)
    }

    /// Positive control on the instrument: without it, a runner that did nothing at all would sail
    /// through the test above.
    @Test("A run returns both streams and the exit status")
    func capturesBothStreamsAndStatus() throws {
        let result = try Subprocess.run("sh", ["-c", "echo hello; echo oops 1>&2; exit 3"])

        #expect(result.standardOutputText.contains("hello"))
        #expect(result.standardErrorText.contains("oops"))
        #expect(result.terminationStatus == 3)
    }
}
