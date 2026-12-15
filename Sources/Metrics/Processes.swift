import Darwin
import Foundation

public struct ProcessUsage: Sendable, Hashable, Codable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    /// Path of the executable, when readable.
    public let path: String?
    /// CPU use since the previous sample, in cores (1.0 = one core fully busy).
    public let cpu: Double
    /// Physical footprint, the number Activity Monitor shows as "Memory".
    public let memoryBytes: UInt64

    /// The .app bundle the executable lives in, if any.
    public var appPath: String? {
        path.flatMap(ProcessGrouping.outermostApp)
    }
}

public struct ProcessSnapshot: Sendable, Hashable {
    public let byCPU: [ProcessUsage]
    public let byMemory: [ProcessUsage]
    /// Processes that could not be read (other users' and system processes need root).
    public let hiddenCount: Int

    public init(byCPU: [ProcessUsage], byMemory: [ProcessUsage], hiddenCount: Int) {
        self.byCPU = byCPU
        self.byMemory = byMemory
        self.hiddenCount = hiddenCount
    }
}

/// Where one process sample comes from: which pids to consider, their cumulative counters, and how
/// a pid is named. Production reads the kernel; a test supplies its own values, so a sample never
/// depends on which processes happen to run on the machine or how long they live.
public protocol ProcessDataSource: Sendable {
    /// Pids the sample may include. A process can end at any point after this returns.
    func pids() -> [Int32]
    /// Cumulative CPU nanoseconds and physical footprint for `pid`, or nil when it cannot be read
    /// (another user's process, or one that just ended).
    func counters(pid: Int32) -> (cpuNanos: UInt64, footprint: UInt64)?
    /// The executable's path, when readable.
    func executablePath(pid: Int32) -> String?
    /// The kernel's name for the process, used when the path cannot be read.
    func name(pid: Int32) -> String
    /// A monotonic clock in nanoseconds, the unit `counters` reports cumulative CPU in.
    func uptime() -> UInt64
    /// The kernel's start time for `pid`, read alongside `counters`. It identifies the process
    /// instance, so a reused pid never answers with the previous process's identity.
    ///
    /// A source that cannot supply it still samples correctly, it just resolves the path and
    /// name from `executablePath`/`name` on every round.
    func startAbstime(pid: Int32) -> UInt64?
}

extension ProcessDataSource {
    /// The default for a source that has no start time to report.
    func startAbstime(pid: Int32) -> UInt64? { nil }
}

/// The kernel: proc_listallpids, proc_pid_rusage and proc_pidpath.
///
/// `proc_pidpath` is the slowest call in a round, so paths and names are served from
/// `ProcessIdentityStore` and only re-read when the pid's start time changes.
final class SystemProcessDataSource: ProcessDataSource, @unchecked Sendable {
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()
    private let identities = ProcessIdentityStore.shared

    func pids() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return Array(pids.prefix(Int(max(n, 0))))
    }

    func counters(pid: Int32) -> (cpuNanos: UInt64, footprint: UInt64)? {
        // RUSAGE_INFO_V1 is the cheapest flavor that still has user/system time, physical
        // footprint and the process start time (V0 recomputes more; V4 costs several times
        // more per pid and is only needed for the disk-I/O counters).
        var info = rusage_info_v1()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V1, $0) }
        }
        guard ok == 0 else {
            // A pid that has left the process table has no trustworthy start time either: drop
            // the recorded one so a later lookup cannot answer for a pid that has since been
            // reused. An unreadable process still exists, so its cached identity stays valid.
            if errno == ESRCH { identities.record(start: nil, for: pid) }
            return nil
        }
        identities.record(start: info.ri_proc_start_abstime, for: pid)
        // ri_user_time / ri_system_time are mach ticks on Apple Silicon.
        return ((info.ri_user_time + info.ri_system_time) * timebase.numer / timebase.denom,
                info.ri_phys_footprint)
    }

    func startAbstime(pid: Int32) -> UInt64? {
        identities.recordedStart(pid: pid)
    }

    func executablePath(pid: Int32) -> String? {
        identities.identity(pid: pid).path
    }

    func name(pid: Int32) -> String {
        identities.identity(pid: pid).name
    }

    func uptime() -> UInt64 {
        mach_absolute_time() * timebase.numer / timebase.denom
    }
}

/// Per-process CPU and memory, from proc_pid_rusage. Only processes this user may inspect are
/// included; CPU needs two samples, so the first call reports 0.
public final class ProcessSampler: @unchecked Sendable {
    private let lock = NSLock()
    /// The previous round's counters, keyed by pid. The start time records which process
    /// instance the counters belong to, so a reused pid has no baseline.
    private var last: [Int32: (cpuNanos: UInt64, at: UInt64, start: UInt64?)] = [:]
    /// This round's counters, reused as the next round's `last` instead of allocating.
    private var current: [Int32: (cpuNanos: UInt64, at: UInt64, start: UInt64?)] = [:]
    private var usages: [ProcessUsage] = []
    /// Monotonic round counter. A sample collects outside the lock and only publishes while
    /// it still holds the newest generation, so a slow round that finishes late can never
    /// overwrite a newer round's baseline.
    private var generation: UInt64 = 0
    /// Hidden count of the most recently published round (for stale rounds that must not diff).
    private var lastHiddenCount = 0
    /// Counter snapshot collected outside the lock, waiting to be diffed against `last`.
    /// A newer collect replaces a pending older one: only the latest round is ever diffed.
    private var pending: (generation: UInt64, now: UInt64,
                          rows: [Int32: (cpuNanos: UInt64, footprint: UInt64, start: UInt64?,
                                         name: String, path: String?)],
                          hidden: Int)?
    private let source: any ProcessDataSource

    public init() {
        source = SystemProcessDataSource()
    }

    /// Samples supplied values instead of the kernel's. Used by tests to prove the delta, ordering
    /// and drop rules without depending on the processes running on this machine.
    init(source: any ProcessDataSource) {
        self.source = source
    }

    /// - Parameter privileged: counters read by the root Helper (pid → cumulative CPU nanoseconds and
    ///   footprint), used for processes this user can't inspect. Without them those processes are
    ///   counted in `hiddenCount`.
    public func sample(top: Int = 8, privileged: [Int32: (cpuNanos: UInt64, footprint: UInt64)]? = nil) -> ProcessSnapshot {
        let round = lock.withLock { () -> UInt64 in
            generation &+= 1
            return generation
        }
        // Collect outside the lock: pids, counters and identity resolution are the expensive
        // kernel round trip and must not block other callers (or a concurrent round).
        let now = source.uptime()
        var rows: [Int32: (cpuNanos: UInt64, footprint: UInt64, start: UInt64?, name: String, path: String?)] = [:]
        var hidden = 0
        for pid in source.pids() where pid > 0 {
            let cpuNanos: UInt64, footprint: UInt64
            if let counter = source.counters(pid: pid) {
                (cpuNanos, footprint) = counter
            } else if let counter = privileged?[pid] {
                cpuNanos = counter.cpuNanos
                footprint = counter.footprint
            } else {
                hidden += 1
                continue
            }
            let start = source.startAbstime(pid: pid)
            rows[pid] = (cpuNanos, footprint, start, "", nil)
        }
        // Identity resolution also runs outside the lock (it may exec proc_pidpath on a cache
        // miss); only named rows are kept, matching the old drop rule for vanished processes.
        var named: [Int32: (cpuNanos: UInt64, footprint: UInt64, start: UInt64?, name: String, path: String?)] = [:]
        named.reserveCapacity(rows.count)
        for (pid, row) in rows {
            let executablePath: String?
            let name: String
            if let start = row.start {
                // The kernel's start time identifies this process instance: the cached path
                // and name stay valid until the pid is handed to a new process.
                let identity = ProcessIdentityStore.shared.identity(pid: pid, start: start)
                executablePath = identity.path
                name = identity.name
            } else {
                // A source without start times (tests, or a process whose counters are read by
                // the Helper) resolves through the source itself.
                executablePath = source.executablePath(pid: pid)
                name = executablePath.map(ProcessGrouping.lastPathComponent) ?? source.name(pid: pid)
            }
            // A process that ended between its counters and its path lookup has no name left to
            // show, and no next sample either. Dropping it keeps a blank row out of the list
            // instead of counting it as a process this user cannot inspect.
            guard !name.isEmpty else { continue }
            named[pid] = (row.cpuNanos, row.footprint, row.start, name, executablePath)
        }
        return publish(round: round, now: now, rows: named, hidden: hidden, top: top)
    }

    /// Diffs a collected round against the previous baseline and publishes the snapshot.
    /// The lock is held only for the bookkeeping (diff, ordering, baseline swap): a round
    /// that was overtaken by a newer generation returns the newest snapshot instead of
    /// overwriting it with stale counters.
    private func publish(round: UInt64, now: UInt64,
                         rows: [Int32: (cpuNanos: UInt64, footprint: UInt64, start: UInt64?, name: String, path: String?)],
                         hidden: Int, top: Int) -> ProcessSnapshot {
        lock.withLock {
            if round < generation {
                // A newer round already claimed the newest generation. Serve its snapshot;
                // our collected counters describe an older instant and must not become
                // the baseline the next round diffs against.
                return snapshotLocked(top: top)
            }
            pending = (round, now, rows, hidden)
            guard let ready = pending, ready.generation == round else {
                return snapshotLocked(top: top)
            }
            pending = nil
            return diffLocked(ready: ready, top: top)
        }
    }

    /// Pure state diff under the lock: CPU deltas vs. `last`, vanished-pid forget, baseline swap.
    private func diffLocked(ready: (generation: UInt64, now: UInt64,
                               rows: [Int32: (cpuNanos: UInt64, footprint: UInt64, start: UInt64?, name: String, path: String?)],
                               hidden: Int), top: Int) -> ProcessSnapshot {
        usages.removeAll(keepingCapacity: true)
        current.removeAll(keepingCapacity: true)
        for (pid, row) in ready.rows {
            current[pid] = (row.cpuNanos, ready.now, row.start)
            var cpu = 0.0
            // A pid with a different start time belongs to another process, whose counters are
            // not a baseline for this one.
            if let prev = last[pid], prev.start == row.start {
                cpu = Self.cpuUsage(previous: (prev.cpuNanos, prev.at), current: (row.cpuNanos, ready.now))
            }
            usages.append(ProcessUsage(pid: pid, name: row.name, path: row.path, cpu: cpu,
                                       memoryBytes: row.footprint))
        }
        // A pid that vanished may be handed to a new process later; forget its cached identity
        // so the newcomer is never answered from the old instance's entry.
        for pid in last.keys where current[pid] == nil {
            ProcessIdentityStore.shared.forget(pid: pid)
        }
        // Hand this round's counters to the next round instead of building a new dictionary:
        // swapping exchanges the two buffers, then the old baseline is cleared in place.
        swap(&last, &current)
        current.removeAll(keepingCapacity: true)
        lastHiddenCount = ready.hidden
        return ProcessSnapshot(byCPU: Self.top(usages, by: { $0.cpu > $1.cpu }, count: top),
                               byMemory: Self.top(usages, by: { $0.memoryBytes > $1.memoryBytes }, count: top),
                               hiddenCount: ready.hidden)
    }

    /// The snapshot from the most recently published round, re-top'd for `top`. Used when a
    /// stale round finishes collecting after a newer round already published.
    private func snapshotLocked(top: Int) -> ProcessSnapshot {
        ProcessSnapshot(byCPU: Self.top(usages, by: { $0.cpu > $1.cpu }, count: top),
                        byMemory: Self.top(usages, by: { $0.memoryBytes > $1.memoryBytes }, count: top),
                        hiddenCount: hiddenCountLocked())
    }

    /// Hidden count of the last diffed round, kept beside `usages` by `diffLocked`.
    private func hiddenCountLocked() -> Int { lastHiddenCount }
    /// CPU use between two counters, in cores. A new process, a clock that did not advance, or
    /// a counter that went backwards (the pid was reused) has no interval and reports 0.
    static func cpuUsage(previous: (cpuNanos: UInt64, at: UInt64),
                         current: (cpuNanos: UInt64, at: UInt64)) -> Double {
        guard current.at > previous.at, current.cpuNanos >= previous.cpuNanos else { return 0 }
        return Double(current.cpuNanos - previous.cpuNanos) / Double(current.at - previous.at)
    }

    /// The first `count` entries in `order`, without sorting the whole table or copying it.
    /// Equal entries keep the first one seen, so the result does not depend on sort internals.
    static func top(_ usages: [ProcessUsage],
                    by order: (ProcessUsage, ProcessUsage) -> Bool,
                    count: Int) -> [ProcessUsage] {
        guard count > 0, !usages.isEmpty else { return [] }
        var best: [ProcessUsage] = []
        best.reserveCapacity(min(count, usages.count))
        for usage in usages {
            guard best.count == count else {
                best.append(usage)
                continue
            }
            guard let worst = best.indices.max(by: { order(best[$0], best[$1]) }) else { continue }
            if order(usage, best[worst]) { best[worst] = usage }
        }
        best.sort(by: order)
        return best
    }

    static func name(_ pid: Int32) -> String {
        let source = SystemProcessDataSource()
        return name(pid, path: source.executablePath(pid: pid), source: source)
    }

    /// Display name for a process whose executable path is already known. Falls back
    /// to proc_name (limited to 32 characters) only when the path is unreadable.
    static func name(_ pid: Int32, path: String?, source: any ProcessDataSource = SystemProcessDataSource()) -> String {
        if let path { return ProcessGrouping.lastPathComponent(path) }
        return source.name(pid: pid)
    }

    static func path(_ pid: Int32) -> String? {
        SystemProcessDataSource().executablePath(pid: pid)
    }
}
