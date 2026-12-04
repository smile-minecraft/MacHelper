import Darwin
import Foundation
import Testing
@testable import Metrics

/// The cases an external review of the sampling branch asked for: a name lookup that fails must
/// not answer with the previous process's name, the identity caches must stay bounded and must
/// never overwrite a newer start time, the sensor cache must be keyed by the sensor instead of an
/// object address, and a kernel reply that is too small must be measured again instead of trusted.
@Suite struct MetricsPerfReviewFindingsTests {
    /// `proc_name` writes nothing and returns 0 for a pid that has ended, so the buffer still
    /// holds whatever the previous lookup put there.
    @Test func aNameLookupThatFailsDoesNotReuseThePreviousName() {
        let own = ProcessIdentityStore.processName(pid: getpid())
        #expect(!own.isEmpty, "this process must have a kernel name to leave in the buffer")
        #expect(ProcessIdentityStore.processName(pid: Self.unusedPid()).isEmpty,
                "a pid with no process must not answer with the previous process's name")
    }

    /// A pid whose counters could not be read may already be gone, so neither cache may keep
    /// answering for it.
    @Test func droppingARecordedStartDropsBothCachedIdentities() {
        let clock = ReviewClock()
        let startKeyed = ReviewNames(["first", "second"])
        let startStore = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { startKeyed.next(pid: $0) })

        #expect(startStore.identity(pid: 9, start: 1).name == "first")
        startStore.record(start: nil, for: 9)
        #expect(startStore.identity(pid: 9, start: 1).name == "second",
                "the start-time entry belonged to a process whose counters are gone")

        let pidKeyed = ReviewNames(["first", "second"])
        let pidStore = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { pidKeyed.next(pid: $0) })

        #expect(pidStore.identity(pid: 7).name == "first")
        pidStore.record(start: nil, for: 7)
        #expect(pidStore.identity(pid: 7).name == "second",
                "the pid-keyed entry belonged to a process whose counters are gone")
    }

    /// A session that watches the process table for days sees more pids than the cap; the start
    /// times have to be bounded like the identities are.
    @Test func theStartTimesAreEvictedWithTheCaches() {
        let clock = ReviewClock()
        let names = ReviewNames(["name"])
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { names.next(pid: $0) })

        let capacity = 4_096
        for pid in Int32(1)...Int32(capacity + 500) {
            store.record(start: UInt64(pid), for: pid)
        }
        #expect(store.recordedStart(pid: Int32(capacity + 500)) == UInt64(capacity + 500),
                "the most recently recorded start time is kept")
        #expect(store.recordedStart(pid: 1) == nil, "an old start time does not outlive the cap")
    }

    /// `identity(pid:start:)` resolves outside the lock. A start time recorded while it was
    /// resolving means the pid already belongs to another process and must win.
    @Test func aStartTimeRecordedDuringResolutionIsNotOverwritten() {
        let clock = ReviewClock()
        let box = ReviewStoreBox()
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { pid in
            if let start = box.takePendingStart() { box.store?.record(start: start, for: pid) }
            return ProcessIdentity(path: "/bin/resolved", name: "resolved", appPath: nil, appName: nil)
        })
        box.store = store
        box.pendingStart = 3

        #expect(store.identity(pid: 9, start: 1).name == "resolved")
        #expect(store.recordedStart(pid: 9) == 3,
                "the newer start time survived the write-back of the resolved identity")
    }

    /// The event system hands back a service object it owns, so its address is not the sensor's
    /// identity: a recycled address must not answer with another sensor's name.
    @Test func theSensorCacheIsKeyedByRegistryID() {
        // Intel Macs have no HID temperature sensors; there is nothing to key there.
        guard let sensors = HIDTemperatureSensors() else { return }
        _ = sensors.read()
        let cached = sensors.cachedSensorKeys
        guard !cached.isEmpty else { return }
        #expect(cached == sensors.serviceRegistryKeys,
                "the cache is keyed by the sensors' registry IDs, not by their object addresses")
    }

    /// The routing table can grow between the size query and the copy; the kernel then reports
    /// `ENOMEM` and the size it now needs. One retry with the bigger buffer covers it.
    @Test func theInterfaceBufferIsMeasuredAgainWhenItWasTooSmall() {
        var queries = 0
        let call: InterfaceListReader.SysctlCall = { _, data, size in
            if data == nil {
                queries += 1
                size = queries == 1 ? 64 : 128
                return 0
            }
            // The table grew after the size query, so the copy does not fit.
            if size < 128 {
                size = 128
                errno = ENOMEM
                return -1
            }
            size = 128
            return 0
        }
        var buffer: [UInt8] = []
        #expect(InterfaceListReader.fill(&buffer, call: call) == 128)
        #expect(buffer.count >= 128)
    }

    /// `host_processor_info` reports the length of its reply separately from the core count.
    @Test func aShortProcessorInfoReplyIsRejected() {
        let source: [integer_t] = [1, 2, 3, 4, 5, 6, 7, 8]
        var buffer: [UInt32] = []
        let states = Int(CPU_STATE_MAX)

        #expect(CPUSampler.copyTicks(from: source, infoCount: source.count, cores: 2, into: &buffer) == 2)
        #expect(Array(buffer.prefix(states * 2)) == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(CPUSampler.copyTicks(from: source, infoCount: states, cores: 2, into: &buffer) == nil,
                "a reply that cannot hold every core's ticks is not trusted")
    }

    /// A pid that came back belongs to a new process, so the previous process's counters are not
    /// a baseline for it.
    @Test func aReusedPidDoesNotInheritItsPredecessorsCPU() {
        // A pid this machine really has: the sampler resolves a real start time's identity from
        // the kernel, so a made-up pid would have no name and be dropped from the sample.
        let pid = getpid()
        let table = FakeProcessTable([
            pid: .init(cpuNanos: 1_000_000_000, footprint: 500, path: "/bin/seven", name: "seven", start: 1),
        ])
        let sampler = ProcessSampler(source: table)
        #expect(sampler.sample(top: 10).byCPU.first?.cpu == 0)

        table.setCPUNanos(pid, to: 3_000_000_000)
        #expect(sampler.sample(top: 10).byCPU.first?.cpu == 2, "two seconds of CPU over one second")

        table.insert(pid, .init(cpuNanos: 5_000_000_000, footprint: 500, path: "/bin/seven", name: "seven", start: 2))
        #expect(sampler.sample(top: 10).byCPU.first?.cpu == 0,
                "the same pid with a new start time has no baseline")
    }

    /// A pid the kernel does not know: `kill(pid, 0)` reports `ESRCH` instead of success or
    /// `EPERM`, which is what makes it safe to look up.
    static func unusedPid() -> Int32 {
        for candidate in Int32(99_999)...Int32(99_999 + 4_096) where kill(candidate, 0) != 0 && errno == ESRCH {
            return candidate
        }
        return Int32.max
    }
}

private final class ReviewClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 2_000)

    var now: Date { lock.withLock { date } }
}

private final class ReviewNames: @unchecked Sendable {
    private let lock = NSLock()
    private let names: [String]
    private var calls = 0

    init(_ names: [String]) { self.names = names }

    func next(pid: Int32) -> ProcessIdentity {
        let name: String = lock.withLock {
            calls += 1
            return names[min(calls, names.count) - 1]
        }
        return ProcessIdentity(path: "/tmp/metrics-perf/review/\(name)", name: name, appPath: nil, appName: nil)
    }
}

/// Lets a test act on the store from inside a resolution, which runs outside its lock.
private final class ReviewStoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var start: UInt64?
    private weak var recorded: ProcessIdentityStore?

    var store: ProcessIdentityStore? {
        get { lock.withLock { recorded } }
        set { lock.withLock { recorded = newValue } }
    }

    var pendingStart: UInt64? {
        get { lock.withLock { start } }
        set { lock.withLock { start = newValue } }
    }

    func takePendingStart() -> UInt64? {
        lock.withLock {
            defer { start = nil }
            return start
        }
    }
}
