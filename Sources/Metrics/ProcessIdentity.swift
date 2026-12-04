import Darwin
import Foundation

/// The immutable identity of one process instance: its executable path, the display name
/// derived from it, and the app bundle that contains it.
struct ProcessIdentity: Sendable, Hashable {
    var path: String?
    var name: String
    var appPath: String?
    var appName: String?
}

/// Resolves and caches process identity.
///
/// `proc_pidpath` is one of the most expensive calls in a sampling round: every sampler that
/// walks the process table pays it once per pid (and the disk-I/O sampler used to pay it twice).
/// The path and name are reused until the kernel reports a different start time for the pid, or
/// until the cached answer expires.
///
/// `exec()` does not change a pid's start time, it only replaces the executable: launchd starts
/// an XPC service as `xpcproxy` which then execs the real service, and `/usr/bin/env node` or a
/// shell script that execs its target do the same. A cache keyed by pid and start time alone
/// would report the pre-exec binary for the rest of that process's life, so every entry also
/// expires after a few seconds and is resolved again.
///
/// Two caches live here:
/// - a start-time keyed cache, used by readers that already called `proc_pid_rusage` (the CPU,
///   disk-I/O and GPU samplers);
/// - a pid-keyed cache for processes whose counters this user may not read, where no start
///   time is available; the sampler that walks them evicts the entry when the pid disappears.
final class ProcessIdentityStore: @unchecked Sendable {
    static let shared = ProcessIdentityStore()

    /// A session that watches the process table for days can see more pids than this; the cap
    /// only keeps the caches bounded. Clearing is cheap and correct (entries are re-resolved).
    private static let capacity = 4096

    private struct KeyedEntry {
        var start: UInt64
        var identity: ProcessIdentity
        var resolvedAt: Date
    }

    private struct UnkeyedEntry {
        var identity: ProcessIdentity
        var resolvedAt: Date
    }

    private let lock = NSLock()
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private let resolveIdentity: @Sendable (Int32) -> ProcessIdentity
    /// `pid` → the start time read by the most recent `proc_pid_rusage` call.
    private var starts: [Int32: UInt64] = [:]
    private var keyed: [Int32: KeyedEntry] = [:]
    private var unkeyed: [Int32: UnkeyedEntry] = [:]

    /// `ttl`, `now` and `resolve` are injectable so the expiry can be tested without an exec.
    init(ttl: TimeInterval = 10,
         now: @escaping @Sendable () -> Date = { Date() },
         resolve: @escaping @Sendable (Int32) -> ProcessIdentity = ProcessIdentityStore.resolve) {
        self.ttl = ttl
        self.now = now
        resolveIdentity = resolve
    }

    /// Records the kernel's start time for a pid. When the pid now belongs to a different
    /// process, the cached identity is dropped instead of answering for the old instance.
    ///
    /// A nil start means the pid's counters cannot be read any more, so nothing cached for that
    /// pid can be trusted: every fact is dropped, the way `forget(pid:)` drops it.
    func record(start: UInt64?, for pid: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard let start else {
            starts[pid] = nil
            keyed[pid] = nil
            unkeyed[pid] = nil
            return
        }
        if let known = starts[pid], known != start {
            keyed[pid] = nil
            unkeyed[pid] = nil
        }
        starts[pid] = start
        evictIfNeededLocked()
    }

    /// The start time recorded by the most recent counters read, if any.
    func recordedStart(pid: Int32) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return starts[pid]
    }

    /// Identity for a pid whose start time the caller just read.
    func identity(pid: Int32, start: UInt64) -> ProcessIdentity {
        lock.lock()
        if let entry = keyed[pid], entry.start == start {
            let identity = entry.identity
            if isFresh(entry.resolvedAt) {
                lock.unlock()
                return identity
            }
        }
        // Resolving runs without the lock. A start time recorded while it runs means the pid
        // already belongs to another process, and that newer fact is the one to keep.
        let observed = starts[pid]
        lock.unlock()
        let identity = resolveIdentity(pid)
        lock.lock()
        if starts[pid] == observed {
            starts[pid] = start
            keyed[pid] = KeyedEntry(start: start, identity: identity, resolvedAt: now())
            evictIfNeededLocked()
        }
        lock.unlock()
        return identity
    }

    /// Identity for a pid without a known start time.
    ///
    /// Used by callers that have no `rusage` result (other users' processes, or code that only
    /// knows a pid). The pid-keyed entry expires like the start-time one, and is also evicted
    /// when `forget(pid:)` sees the pid leave the process table.
    func identity(pid: Int32) -> ProcessIdentity {
        lock.lock()
        if let start = starts[pid] {
            lock.unlock()
            return identity(pid: pid, start: start)
        }
        if let cached = unkeyed[pid], isFresh(cached.resolvedAt) {
            lock.unlock()
            return cached.identity
        }
        lock.unlock()
        let identity = resolveIdentity(pid)
        // A pid that cannot be read at all is retried next round instead of caching an
        // empty identity: it may become readable later (for example when the Helper starts).
        guard identity.path != nil || !identity.name.isEmpty else { return identity }
        lock.lock()
        unkeyed[pid] = UnkeyedEntry(identity: identity, resolvedAt: now())
        evictIfNeededLocked()
        lock.unlock()
        return identity
    }

    /// The cache calls `now()` anyway, so the expiry check is the only extra work a hit does.
    private func isFresh(_ resolvedAt: Date) -> Bool {
        let age = now().timeIntervalSince(resolvedAt)
        return age >= 0 && age < ttl
    }

    /// Forgets every cached fact about a pid. Called when a pid leaves the process table, so a
    /// pid handed to a new process is never answered from the previous one's entry.
    func forget(pid: Int32) {
        lock.lock()
        defer { lock.unlock() }
        starts[pid] = nil
        keyed[pid] = nil
        unkeyed[pid] = nil
    }

    private func evictIfNeededLocked() {
        guard starts.count + keyed.count + unkeyed.count > Self.capacity else { return }
        starts.removeAll(keepingCapacity: true)
        keyed.removeAll(keepingCapacity: true)
        unkeyed.removeAll(keepingCapacity: true)
    }

    /// Reads the path once and derives the name and the enclosing app from it.
    private static func resolve(pid: Int32) -> ProcessIdentity {
        let path = executablePath(pid: pid)
        let name: String
        if let path {
            name = ProcessGrouping.lastPathComponent(path)
        } else {
            name = processName(pid: pid)
        }
        let grouping = path.map(ProcessGrouping.grouping(for:)) ?? (appPath: nil, appName: nil)
        return ProcessIdentity(path: path, name: name, appPath: grouping.appPath, appName: grouping.appName)
    }

    /// `proc_pidpath` without a per-call array: the buffer is reused while the store is locked
    /// for the call, and only the returned path is allocated.
    private static func executablePath(pid: Int32) -> String? {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        if pathBuffer == nil { pathBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: pathBufferSize) }
        guard let pathBuffer else { return nil }
        let length = proc_pidpath(pid, pathBuffer, UInt32(pathBufferSize))
        guard length > 0 else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: pathBuffer, count: Int(length)), as: UTF8.self)
    }

    /// `proc_name` (limited to 32 characters), without a per-call array.
    static func processName(pid: Int32) -> String {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        if nameBuffer == nil { nameBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: nameBufferSize) }
        guard let nameBuffer else { return "" }
        // A pid that has ended (`ESRCH`) or belongs to another user writes nothing and returns 0.
        // The buffer still holds the previous lookup's name, so only what `proc_name` reports as
        // written may be read.
        let written = proc_name(pid, nameBuffer, UInt32(nameBufferSize))
        guard written > 0 else { return "" }
        let length = min(Int(written), nameBufferSize)
        return String(decoding: UnsafeRawBufferPointer(start: nameBuffer, count: length), as: UTF8.self)
    }

    private static let bufferLock = NSLock()
    private static let pathBufferSize = Int(MAXPATHLEN) * 4
    private static let nameBufferSize = 1024
    nonisolated(unsafe) private static var pathBuffer: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var nameBuffer: UnsafeMutablePointer<CChar>?
}
