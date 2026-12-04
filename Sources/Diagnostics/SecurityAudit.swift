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
        let jobs = liveJobs()
        let box = CheckBox()
        let group = DispatchGroup()
        for job in jobs {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.add(job.body())
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 12)
        return ordered(box.all(), ids: jobs.map(\.id))
    }

    /// Runs `jobs` in `parallel` or one after another. Both use the same per-job timeout and
    /// return checks in job order, so a slow or failed check cannot change the others or the order.
    static func run(jobs: [Job], timeout: TimeInterval, parallel: Bool) -> [SecurityCheck] {
        let finished = parallel ? runParallel(jobs, timeout: timeout) : jobs.map { runOne($0, timeout: timeout) }
        return ordered(finished, ids: jobs.map(\.id))
    }

    /// What a finished, failed or timed-out subprocess means. Parallel and serial collection
    /// both go through here, then `ordered`, so the report does not depend on which finished first.
    static func resolve(id: String, output: String?, failed: Bool, duration: TimeInterval,
                        timeout: TimeInterval) -> SecurityCheck {
        if failed || duration >= timeout || output == nil {
            return SecurityCheck(id: id, state: .unknown, detail: duration >= timeout ? "timed out" : nil)
        }
        let text = output ?? ""
        switch id {
        case "gatekeeper": return gatekeeper(text)
        case "filevault": return fileVault(text)
        case "firewall": return firewall(text, stealth: nil)
        case "sip": return sip(text)
        case "xprotect": return xprotect(text, bundleVersion: nil)
        default: return SecurityCheck(id: id, state: .unknown, detail: text.isEmpty ? nil : text)
        }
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

    private static func runParallel(_ jobs: [Job], timeout: TimeInterval) -> [SecurityCheck] {
        let box = CheckBox()
        let group = DispatchGroup()
        for job in jobs {
            group.enter()
            let thread = Thread {
                box.add(runOne(job, timeout: timeout))
                group.leave()
            }
            thread.name = "security-\(job.id)"
            thread.start()
        }
        _ = group.wait(timeout: .now() + timeout + 1)
        return box.all()
    }

    private static func runOne(_ job: Job, timeout: TimeInterval) -> SecurityCheck {
        let box = OneCheck()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.set(job.body())
            done.signal()
        }
        thread.name = "security-job-\(job.id)"
        thread.start()
        if done.wait(timeout: .now() + timeout) == .success, let value = box.get() {
            return value
        }
        return SecurityCheck(id: job.id, state: .unknown, detail: "timed out")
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

    /// Reads a command until it exits or `timeout` passes. `readDataToEndOfFile` returns as
    /// soon as the child closes the pipe, which is the fast path. A child that ignores SIGTERM
    /// is killed so the read cannot sit there for the whole timeout.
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
        let stop = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        stop.cancel()
        // The read returns as soon as the child closes the pipe, which can be a moment before it
        // is reaped. Do not terminate it here: asking a finished command to stop cost a steady
        // 0.2 s on every check. The timer above still stops a child that never closes the pipe.
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? nil : text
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

    private final class OneCheck: @unchecked Sendable {
        private let lock = NSLock()
        private var value: SecurityCheck?
        func set(_ check: SecurityCheck) { lock.lock(); value = check; lock.unlock() }
        func get() -> SecurityCheck? { lock.lock(); defer { lock.unlock() }; return value }
    }
}
