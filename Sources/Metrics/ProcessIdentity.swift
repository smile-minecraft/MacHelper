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
/// A path and name never change while the same process runs, so they are resolved once and
/// reused until the kernel reports a different start time for the pid.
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
    }

    private let lock = NSLock()
    /// `pid` → the start time read by the most recent `proc_pid_rusage` call.
    private var starts: [Int32: UInt64] = [:]
    private var keyed: [Int32: KeyedEntry] = [:]
    private var unkeyed: [Int32: ProcessIdentity] = [:]

    /// Records the kernel's start time for a pid. When the pid now belongs to a different
    /// process, the cached identity is dropped instead of answering for the old instance.
    func record(start: UInt64?, for pid: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard let start else {
            starts[pid] = nil
            return
        }
        if let known = starts[pid], known != start {
            keyed[pid] = nil
            unkeyed[pid] = nil
        }
        starts[pid] = start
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
            lock.unlock()
            return identity
        }
        lock.unlock()
        let identity = Self.resolve(pid: pid)
        lock.lock()
        starts[pid] = start
        keyed[pid] = KeyedEntry(start: start, identity: identity)
        evictIfNeededLocked()
        lock.unlock()
        return identity
    }

    /// Identity for a pid without a known start time.
    ///
    /// Used by callers that have no `rusage` result (other users' processes, or code that only
    /// knows a pid). The pid-keyed entry stays until `forget(pid:)` evicts it, which the
    /// process-table walker does when the pid disappears.
    func identity(pid: Int32) -> ProcessIdentity {
        lock.lock()
        if let start = starts[pid] {
            lock.unlock()
            return identity(pid: pid, start: start)
        }
        if let cached = unkeyed[pid] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let identity = Self.resolve(pid: pid)
        // A pid that cannot be read at all is retried next round instead of caching an
        // empty identity: it may become readable later (for example when the Helper starts).
        guard identity.path != nil || !identity.name.isEmpty else { return identity }
        lock.lock()
        unkeyed[pid] = identity
        evictIfNeededLocked()
        lock.unlock()
        return identity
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
        guard keyed.count + unkeyed.count > Self.capacity else { return }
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
    private static func processName(pid: Int32) -> String {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        if nameBuffer == nil { nameBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: nameBufferSize) }
        guard let nameBuffer else { return "" }
        proc_name(pid, nameBuffer, UInt32(nameBufferSize))
        var length = 0
        while length < nameBufferSize, nameBuffer[length] != 0 { length += 1 }
        return String(decoding: UnsafeRawBufferPointer(start: nameBuffer, count: length), as: UTF8.self)
    }

    private static let bufferLock = NSLock()
    private static let pathBufferSize = Int(MAXPATHLEN) * 4
    private static let nameBufferSize = 1024
    nonisolated(unsafe) private static var pathBuffer: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var nameBuffer: UnsafeMutablePointer<CChar>?
}
