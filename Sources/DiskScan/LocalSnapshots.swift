import Darwin
import Foundation

/// Local APFS snapshots of one volume, read through `tmutil listlocalsnapshots`.
/// Read-only: nothing here can create or delete a snapshot.
///
/// A snapshot's own blocks are shared with the live volume (APFS copy-on-write), so the amount
/// one snapshot keeps cannot be measured from outside, and adding up snapshots proves nothing.
/// This type therefore never reports bytes. It reports how many snapshots there are, when they
/// were taken, or that the question could not be answered.
public enum LocalSnapshots: Sendable, Equatable {
    /// The query succeeded and the volume has no local snapshots.
    case none
    /// The query succeeded. `total` counts every snapshot line; `dates` only the ones whose
    /// names carry a date, newest first.
    case list(dates: [Date], total: Int)
    /// The query could not be answered; `reason` is the technical detail, never shown as "none".
    case unavailable(reason: String)

    public var total: Int {
        switch self {
        case .none: 0
        case .list(_, let total): total
        case .unavailable: 0
        }
    }

    public var dates: [Date] {
        if case .list(let dates, _) = self { return dates }
        return []
    }

    /// Asks the system about the volume. This is the only entry point; the query is read-only.
    public static func query(for volume: URL) -> LocalSnapshots {
        let tmutil = "/usr/bin/tmutil"
        guard FileManager.default.isExecutableFile(atPath: tmutil) else {
            return .unavailable(reason: "tmutil was not found at \(tmutil)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmutil)
        process.arguments = ["listlocalsnapshots", volume.path]
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .unavailable(reason: "tmutil could not be started: \(error.localizedDescription)")
        }
        // Drain both pipes concurrently: sequential reads deadlock when stderr fills its pipe.
        let collected = Self.readBothPipes(output.fileHandleForReading, errorOutput.fileHandleForReading, process: process, timeout: 15)
        guard let collected else {
            return .unavailable(reason: "tmutil timed out after 15 seconds")
        }
        return parse(String(decoding: collected.stdout, as: UTF8.self),
                     exitCode: collected.exitCode,
                     error: String(decoding: collected.stderr, as: UTF8.self),
                     timeZone: .current)
    }

    static func parse(_ output: String, exitCode: Int32, error: String = "",
                      timeZone: TimeZone = .current) -> LocalSnapshots {
        guard exitCode == 0 else {
            let detail = error.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = detail.isEmpty ? "tmutil exited with code \(exitCode)"
                : "tmutil exited with code \(exitCode): \(detail)"
            return .unavailable(reason: reason)
        }
        let snapshotLines = output.split(whereSeparator: \.isNewline).map { String($0) }
            .filter { $0.contains("com.apple") }
        guard !snapshotLines.isEmpty else { return .none }
        let dates = Set(snapshotLines.compactMap { snapshotDate(in: $0, timeZone: timeZone) })
        return .list(dates: dates.sorted(by: >), total: snapshotLines.count)
    }

    /// Polls both pipes until EOF or the deadline; nil (and the child terminated) on timeout.
    static func readBothPipes(_ stdoutHandle: FileHandle, _ stderrHandle: FileHandle, process: Process?, timeout: TimeInterval) -> (stdout: Data, stderr: Data, exitCode: Int32)? {
        let deadline = Date().addingTimeInterval(timeout)
        var outData = Data()
        var errData = Data()
        var outEOF = false
        var errEOF = false
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while !(outEOF && errEOF) {
            if Date() >= deadline { process?.terminate(); return nil }
            if !outEOF {
                var descriptor = pollfd(fd: stdoutHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready > 0 {
                    let n = buffer.withUnsafeMutableBytes { Darwin.read(stdoutHandle.fileDescriptor, $0.baseAddress, $0.count) }
                    if n > 0 { outData.append(buffer, count: n) } else if n == 0 { outEOF = true }
                } else if ready < 0, errno != EINTR { outEOF = true }
            }
            if !errEOF {
                var descriptor = pollfd(fd: stderrHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready > 0 {
                    let n = buffer.withUnsafeMutableBytes { Darwin.read(stderrHandle.fileDescriptor, $0.baseAddress, $0.count) }
                    if n > 0 { errData.append(buffer, count: n) } else if n == 0 { errEOF = true }
                } else if ready < 0, errno != EINTR { errEOF = true }
            }
        }
        if let process, process.isRunning {
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning {
                process.terminate()
                while process.isRunning && Date() < deadline.addingTimeInterval(1) {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return nil
            }
        }
        let code: Int32 = process.map { $0.isRunning ? 0 : $0.terminationStatus } ?? 0
        return (stdout: outData, stderr: errData, exitCode: code)
    }

    static func snapshotDate(in line: String, timeZone: TimeZone) -> Date? {
        guard let range = line.range(of: timestampPattern, options: .regularExpression) else { return nil }
        return Self.formatter(timeZone: timeZone).date(from: String(line[range]))
    }

    /// Reuses one configured formatter per time zone for the current thread instead of
    /// rebuilding it for every snapshot line. A lock guards the shared cache because
    /// DateFormatter itself is not thread-safe, so callers never share a live instance.
    private static func formatter(timeZone: TimeZone) -> DateFormatter {
        let key = String(timeZone.secondsFromGMT(for: Date()))
        lock.lock()
        if let cached = cacheByTimeZone[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let made = DateFormatter()
        made.calendar = Calendar(identifier: .gregorian)
        made.locale = Locale(identifier: "en_US_POSIX")
        made.dateFormat = "yyyy-MM-dd-HHmmss"
        made.timeZone = timeZone
        lock.lock()
        cacheByTimeZone[key] = made
        lock.unlock()
        return made
    }

    nonisolated(unsafe) private static var cacheByTimeZone: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    /// `com.apple.TimeMachine.2026-11-17-090000.local` → the timestamp part.
    static let timestampPattern = #"\d{4}-\d{2}-\d{2}-\d{6}"#
}
