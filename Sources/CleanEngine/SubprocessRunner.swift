import Darwin
import Foundation

/// One safe way to run a helper command and collect its output: stdin is the null device (a
/// tool can never block waiting for input from the terminal), stdout and stderr are drained
/// with a hard deadline on the calling thread, and a process that outlives its deadline gets
/// SIGTERM, then SIGKILL shortly after. Reading stops at the deadline instead of waiting for a
/// pipe end-of-file a helper of the tool might hold open forever. Output collected before a
/// timeout is reported as a failure: callers parsing tool output cannot tell a half answer
/// from a whole one.
///
/// This is the shared executor behind `MaintenanceRunner.exec`,
/// `ExpiredTempClean.execSeparated` and `ProjectGitIndex.lsFiles`. It mirrors the hardened
/// runner in `SecurityAudit` (poll + deadline + null stdin + SIGTERM/SIGKILL + closed read end)
/// without depending on the Diagnostics module.
enum SubprocessRunner {
    struct Result: Sendable {
        /// Exit status, or -1 when the process could not start or was killed at the deadline.
        let status: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let launchError: String?

        var succeeded: Bool { status == 0 && !timedOut && launchError == nil }
    }

    /// Runs `argv` (element 0 is the executable) capturing stdout and stderr separately.
    /// When `mergeStderr` is true both streams share one pipe and land in `stdout`, which is
    /// what `MaintenanceRunner.exec` has always returned to its caller. `onRunCreated` hands the
    /// run's bookkeeping to a caller that wants to watch its lifetime; production passes nothing.
    static func run(_ argv: [String], timeout: TimeInterval, mergeStderr: Bool = false,
                    onRunCreated: ((SubprocessRun) -> Void)? = nil) -> Result {
        guard let executable = argv.first,
              FileManager.default.isExecutableFile(atPath: executable) else {
            return Result(status: -1, stdout: Data(), stderr: Data(), timedOut: false,
                          launchError: "not executable: \(argv.first ?? "")")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(argv.dropFirst())
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = mergeStderr ? stdoutPipe : Pipe()
        // Both pipes stay alive for the whole run (they are locals): `Pipe` must not be
        // deallocated while the child still owns a write end. The read ends are closed in
        // `read` (its defer), after which closing the write ends here cannot throw.
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: Data(), stderr: Data(), timedOut: false,
                          launchError: "\(error)")
        }
        let run = SubprocessRun(pid: process.processIdentifier)
        onRunCreated?(run)
        // The reaper tells the reader when the tool itself has ended, without waiting for an
        // end-of-file the tool may never produce because a helper of its own holds the write end.
        let reaper = Thread {
            process.waitUntilExit()
            run.markExited()
        }
        reaper.name = "subprocess exit"
        reaper.start()
        let watchdog = DispatchWorkItem {
            // False when the tool already ended: no signal may follow the exit (a reaped pid can
            // have been handed to an unrelated process).
            guard run.beginTimeout() else { return }
            kill(run.pid, SIGTERM)
            let killer = DispatchWorkItem { if !run.hasExited { kill(run.pid, SIGKILL) } }
            run.store(killer: killer)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2, execute: killer)
        }
        run.store(watchdog: watchdog)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        // One slice of grace past the timeout for a tool that answers right at its deadline.
        let stdout = read(stdoutPipe.fileHandleForReading, until: run, deadline: .now() + timeout + 0.5)
        let stderr = mergeStderr ? Data() : read(stderrPipe.fileHandleForReading, until: run, deadline: .now() + 0.1)
        if !run.hasExited {
            // Still running: the watchdog was late or its signal never reached the tool. An
            // unreaped process keeps its number, so this pid is still ours to kill.
            kill(run.pid, SIGKILL)
        }
        let timedOut = run.didTimeOut
        // `terminationStatus` is only valid once the process has ended; before that it raises.
        // When the run timed out the status is reported as -1 regardless (a partial answer is
        // a failure), and when the watchdog killed the process the reaper marks it in time in
        // practice; the extra wait here is bounded by the kill already sent above.
        if !run.hasExited {
            process.waitUntilExit()
            run.markExited()
        }
        let status = timedOut ? -1 : process.terminationStatus
        return Result(status: status, stdout: stdout, stderr: stderr, timedOut: timedOut, launchError: nil)
    }

    /// Reads a pipe without ever waiting for an end-of-file that may never come: 100 ms poll
    /// slices, a stop as soon as the process has exited and drained, and a stop at `deadline`
    /// whatever the process is doing. The read end is closed on the way out so a lingering
    /// write end can never keep this reader (or a later timeout) waiting.
    private static func read(_ handle: FileHandle, until run: SubprocessRun, deadline: DispatchTime) -> Data {
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        func pastDeadline() -> Bool {
            guard DispatchTime.now() >= deadline else { return false }
            run.markTimedOut()
            return true
        }
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                // Nothing arrived for 100 ms. Everything a finished tool printed has already
                // been read, so there is nothing left to wait for. A tool that is still running
                // is out of time at its deadline and is not read any further.
                if run.hasExited { break }
                if pastDeadline() { break }
                continue
            }
            let count = buffer.withUnsafeMutableBufferPointer { buf in
                Darwin.read(fd, buf.baseAddress, buf.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if run.hasExited {
                // The tool is gone; drain what is already buffered, then stop. A helper holding
                // the write end must not extend this read.
                var extra = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&extra, 1, 0) > 0 {
                    let more = buffer.withUnsafeMutableBufferPointer { buf in
                        Darwin.read(fd, buf.baseAddress, buf.count)
                    }
                    if more > 0 { data.append(buffer, count: more) }
                }
                break
            }
            if pastDeadline() { break }
        }
        return data
    }
}

/// The state one subprocess run shares between its reader, its reaper thread and its watchdog.
/// Everything sits behind one lock: the reader asks whether the tool is gone while the reaper
/// sets it, and a late signal must never land on a pid that has already been reaped.
///
/// The run holds the watchdog and SIGKILL work items, and each item's closure holds the run:
/// the pair is a cycle until `markExited` drops the stored items. Internal rather than private
/// only so a test can hold one weakly and watch a finished run being released.
final class SubprocessRun: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var exited = false
    private var timedOut = false
    private var watchdog_: DispatchWorkItem?
    private var killer_: DispatchWorkItem?

    init(pid: pid_t) { self.pid = pid }

    var hasExited: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exited
    }

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    /// Marks the run as over its deadline and answers whether its pid is still the watchdog's to
    /// stop: false once the tool has ended, so no signal follows the exit.
    func beginTimeout() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !exited else { return false }
        timedOut = true
        return true
    }

    /// The deadline passed while reading: the answer is a failure from here on.
    func markTimedOut() {
        lock.lock()
        defer { lock.unlock() }
        timedOut = true
    }

    /// Keeps the watchdog while the run may still need it. A watchdog that arrives after the
    /// exit is cancelled and dropped instead: the run it captured is over, and its timer must
    /// not outlive the pid it would have signalled.
    func store(watchdog item: DispatchWorkItem) {
        lock.lock()
        let abandoned = exited
        if !abandoned { watchdog_ = item }
        lock.unlock()
        if abandoned { item.cancel() }
    }

    /// Keeps the SIGKILL follow-up while the run may still need it, on the same terms as
    /// `store(watchdog:)`: refused once the tool has ended.
    func store(killer item: DispatchWorkItem) {
        lock.lock()
        let abandoned = exited
        if !abandoned { killer_ = item }
        lock.unlock()
        if abandoned { item.cancel() }
    }

    /// Ends the run's bookkeeping, cancels the watchdog and the SIGKILL follow-up and drops both,
    /// so no timer outlives the process whose pid it would signal. Dropping them is what ends the
    /// cycle between the run and its work items (each item's closure captures the run): cancelling
    /// alone leaves the pair holding each other, and every run would stay alive for the life of
    /// the process that executed it.
    func markExited() {
        lock.lock()
        exited = true
        let pending = [watchdog_, killer_].compactMap { $0 }
        watchdog_ = nil
        killer_ = nil
        lock.unlock()
        pending.forEach { $0.cancel() }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
