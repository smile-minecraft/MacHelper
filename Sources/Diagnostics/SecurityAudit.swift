import Darwin
import Foundation

/// One macOS security setting, read without changing anything.
public struct SecurityCheck: Codable, Sendable, Identifiable, Equatable {
    public enum State: String, Codable, Sendable { case on, off, partial, unknown, info }

    public let id: String
    public let state: State
    /// A short reading such as "Version 5347, installed 18 June 2026" (English; the app shows its own text per id and state).
    public let detail: String?

    public init(id: String, state: State, detail: String? = nil) {
        self.id = id
        self.state = state
        self.detail = detail
    }
}

/// Reads Gatekeeper, FileVault, the firewall, System Integrity Protection, XProtect and automatic
/// security updates with Apple's own read-only status commands. Nothing here needs administrator rights.
public enum SecurityAudit {
    public static let ids = ["gatekeeper", "filevault", "firewall", "sip", "updates", "xprotect"]

    /// One check. `body` may block; `run` stops waiting after `timeout` and reports `.unknown`
    /// for that id so a stuck tool cannot hold the rest of the audit.
    struct Job: Sendable {
        var id: String
        var body: @Sendable () -> SecurityCheck
    }

    /// Reads every setting. The checks run together on the concurrent queue. Each tool stops
    /// itself after 10 s, and the batch stops waiting after 12 s, so one stuck command cannot
    /// hold the rest. The array follows `ids`. Dedicated threads are not used here: creating
    /// one per check cost more than the tools themselves.
    public static func run() -> [SecurityCheck] {
        run(jobs: liveJobs(), timeout: 12)
    }

    /// Runs `jobs` together and stops waiting after `timeout`. Checks come back in job order and
    /// a job that cannot answer in time reports `.unknown` with "timed out" instead of holding the
    /// others. This is the path `run()` itself takes, so a test exercises the shipped scheduler.
    static func run(jobs: [Job], timeout: TimeInterval) -> [SecurityCheck] {
        let box = CheckBox()
        let group = DispatchGroup()
        for job in jobs {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.add(job.body())
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + timeout)
        return ordered(box.all(), ids: jobs.map(\.id))
    }

    static func ordered(_ checks: [SecurityCheck], ids: [String]) -> [SecurityCheck] {
        let byID = Dictionary(checks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.map { byID[$0] ?? SecurityCheck(id: $0, state: .unknown, detail: "timed out") }
    }

    private static func liveJobs() -> [Job] {
        [
            Job(id: "gatekeeper") { gatekeeper(tool("/usr/sbin/spctl", ["--status"])) },
            Job(id: "filevault") { fileVault(tool("/usr/bin/fdesetup", ["status"])) },
            Job(id: "firewall") {
                // Two reads, one after the other. Starting a second thread for the stealth read
                // made the whole audit slower: the extra exec competed with the other checks.
                firewall(tool("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"]),
                         stealth: tool("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getstealthmode"]))
            },
            Job(id: "sip") { sip(tool("/usr/bin/csrutil", ["status"])) },
            Job(id: "updates") {
                automaticUpdates(plist("/Library/Preferences/com.apple.SoftwareUpdate.plist"))
            },
            Job(id: "xprotect") {
                xprotect(tool("/usr/bin/xprotect", ["version"]),
                         bundleVersion: plist("/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist")?["CFBundleShortVersionString"] as? String)
            },
        ]
    }

    // MARK: Parsers (internal for tests)

    static func gatekeeper(_ s: String?) -> SecurityCheck {
        guard let s = s?.lowercased() else { return .init(id: "gatekeeper", state: .unknown) }
        if s.contains("assessments enabled") { return .init(id: "gatekeeper", state: .on) }
        if s.contains("assessments disabled") { return .init(id: "gatekeeper", state: .off) }
        return .init(id: "gatekeeper", state: .unknown, detail: s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func fileVault(_ s: String?) -> SecurityCheck {
        guard let s = s?.lowercased() else { return .init(id: "filevault", state: .unknown) }
        if s.contains("encryption in progress") || s.contains("decryption in progress") {
            return .init(id: "filevault", state: .partial, detail: s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if s.contains("filevault is on") { return .init(id: "filevault", state: .on) }
        if s.contains("filevault is off") { return .init(id: "filevault", state: .off) }
        return .init(id: "filevault", state: .unknown)
    }

    static func firewall(_ s: String?, stealth: String?) -> SecurityCheck {
        guard let s = s?.lowercased() else { return .init(id: "firewall", state: .unknown) }
        let stealthOn = stealth?.lowercased().contains("stealth mode is on") == true || stealth?.lowercased().contains("stealth mode enabled") == true
        // "Firewall is enabled. (State = 1)", "(State = 2)" blocks all incoming connections.
        if s.contains("disabled") || s.contains("state = 0") { return .init(id: "firewall", state: .off) }
        if s.contains("enabled") || s.contains("state = 1") || s.contains("state = 2") || s.contains("blocking all") {
            return .init(id: "firewall", state: .on, detail: stealthOn ? "stealth" : nil)
        }
        return .init(id: "firewall", state: .unknown)
    }

    static func sip(_ s: String?) -> SecurityCheck {
        guard let s = s?.lowercased() else { return .init(id: "sip", state: .unknown) }
        if s.contains("status: enabled") {
            // A custom configuration prints "enabled (Custom Configuration)" with some protections off.
            return .init(id: "sip", state: s.contains("custom") ? .partial : .on)
        }
        if s.contains("status: disabled") { return .init(id: "sip", state: .off) }
        return .init(id: "sip", state: .unknown)
    }

    /// Security responses and system data files install by themselves unless turned off; a missing key means on.
    static func automaticUpdates(_ prefs: [String: Any]?) -> SecurityCheck {
        guard let prefs else { return .init(id: "updates", state: .unknown) }
        func flag(_ k: String) -> Bool { (prefs[k] as? Bool) ?? (prefs[k] as? Int).map { $0 != 0 } ?? true }
        let critical = flag("CriticalUpdateInstall"), config = flag("ConfigDataInstall")
        if critical && config { return .init(id: "updates", state: .on) }
        if !critical && !config { return .init(id: "updates", state: .off) }
        return .init(id: "updates", state: .partial, detail: critical ? "config-off" : "critical-off")
    }

    /// "Version: 5347 Installed: 2026-06-18 01:12:21 +0000"; older systems only have the bundle.
    static func xprotect(_ s: String?, bundleVersion: String?) -> SecurityCheck {
        if let s, let r = s.range(of: #"Version:\s*(\S+)"#, options: .regularExpression) {
            let version = s[r].split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            var detail = version
            if let i = s.range(of: #"Installed:\s*\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
                detail += " " + s[i].replacingOccurrences(of: "Installed:", with: "").trimmingCharacters(in: .whitespaces)
            }
            return .init(id: "xprotect", state: .info, detail: detail)
        }
        if let bundleVersion { return .init(id: "xprotect", state: .info, detail: bundleVersion) }
        return .init(id: "xprotect", state: .unknown)
    }

    // MARK: Reading

    /// Runs one read-only tool and returns what it printed, or nil when it is missing, cannot
    /// start, prints nothing, or runs past `timeout`. Output collected before a timeout is never
    /// returned as a reading: the parsers cannot tell a half answer from a whole one.
    ///
    /// The timeout is enforced without touching the `Process` from the timing queue. Asking a
    /// process another thread is reaping whether it still runs is a race, and the watchdog only
    /// needs the pid it took at launch. The output is read on its own thread, so a tool that never
    /// closes its pipe cannot hold this call (and the audit behind it) past the timeout.
    static func tool(_ path: String, _ args: [String], timeout: TimeInterval = 10) -> String? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return nil }
        // Take the pid before anything can reap the process: a number that has been reaped can be
        // handed to another process, and a late signal would land on that one instead.
        let run = ToolRun(pid: process.processIdentifier)
        let reading = DispatchGroup()
        reading.enter()
        let reader = Thread {
            run.store(read(pipe.fileHandleForReading, until: run))
            reading.leave()
        }
        reader.name = "security-tool"
        reader.start()
        // A reaper of its own: the tool's end is what tells the reader it will never get more, and
        // that must be known without waiting for the read to return.
        let reaping = DispatchGroup()
        reaping.enter()
        let reaper = Thread {
            process.waitUntilExit()
            // Setting the flag cancels the watchdog and the SIGKILL follow-up.
            run.markExited()
            reaping.leave()
        }
        reaper.name = "security-tool exit"
        reaper.start()
        let watchdog = DispatchWorkItem {
            // False when the tool already ended: no signal may follow the exit.
            guard run.beginTimeout() else { return }
            kill(run.pid, SIGTERM)
            let killer = DispatchWorkItem { if !run.hasExited { kill(run.pid, SIGKILL) } }
            run.store(killer: killer)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2, execute: killer)
        }
        run.store(watchdog: watchdog)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        reaping.wait()
        // The reader leaves its poll loop within one 100 ms slice of the tool's end.
        guard reading.wait(timeout: .now() + 1) == .success else { return nil }
        return run.result()
    }

    /// Reads a tool's output without ever waiting for an end-of-file that may never come: 100 ms
    /// poll slices, and a stop as soon as the tool has exited. A helper the tool started can hold
    /// the pipe's write end for its own lifetime, and waiting for that made a check pay for the
    /// helper instead of the tool.
    private static func read(_ handle: FileHandle, until run: ToolRun) -> Data {
        let fd = handle.fileDescriptor
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                // Nothing arrived for 100 ms. Everything a finished tool printed has already been
                // read, so there is nothing left to wait for.
                if run.hasExited { break }
                continue
            }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                continue
            }
            if count == 0 { break }                                       // every writer is gone
            if errno == EINTR || errno == EAGAIN { continue }
            break
        }
        return data
    }

    static func plist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private final class CheckBox: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [SecurityCheck] = []
        func add(_ check: SecurityCheck) { lock.lock(); values.append(check); lock.unlock() }
        func all() -> [SecurityCheck] { lock.lock(); defer { lock.unlock() }; return values }
    }

    /// The state one tool run shares between its reader, its reaper and its watchdog. Everything
    /// sits behind one lock: the reader asks whether the tool is gone while the reaper sets it.
    private final class ToolRun: @unchecked Sendable {
        let pid: pid_t
        private let lock = NSLock()
        private var exited = false
        private var timedOut = false
        private var output = Data()
        private var watchdog: DispatchWorkItem?
        private var killer: DispatchWorkItem?

        init(pid: pid_t) { self.pid = pid }

        var hasExited: Bool {
            lock.lock()
            defer { lock.unlock() }
            return exited
        }

        /// Starts the timeout, or answers false when the tool already ended and its pid is no
        /// longer ours to signal.
        func beginTimeout() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !exited else { return false }
            timedOut = true
            return true
        }

        /// Ends the run's bookkeeping and cancels the watchdog and the SIGKILL follow-up, so no
        /// timer outlives the process whose pid it would signal.
        func markExited() {
            lock.lock()
            exited = true
            let pending = [watchdog, killer].compactMap { $0 }
            watchdog = nil
            killer = nil
            lock.unlock()
            for item in pending { item.cancel() }
        }

        func store(watchdog item: DispatchWorkItem) {
            lock.lock()
            let abandoned = exited
            if !abandoned { watchdog = item }
            lock.unlock()
            if abandoned { item.cancel() }
        }

        func store(killer item: DispatchWorkItem) {
            lock.lock()
            let abandoned = exited
            if !abandoned { killer = item }
            lock.unlock()
            if abandoned { item.cancel() }
        }

        func store(_ data: Data) {
            lock.lock()
            output = data
            lock.unlock()
        }

        /// What the tool printed, or nil when it printed nothing or ran past its timeout.
        func result() -> String? {
            lock.lock()
            defer { lock.unlock() }
            guard !timedOut, !output.isEmpty else { return nil }
            return String(decoding: output, as: UTF8.self)
        }
    }
}
