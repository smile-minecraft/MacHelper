import Foundation
import Testing
@testable import Metrics

/// `exec()` keeps a process's pid and start time but replaces its executable, so a cache keyed
/// by (pid, start) has to resolve the identity again once its entry expires. The cases here use
/// an injected clock and resolver instead of spawning a process that execs.
@Suite struct MetricsPerfIdentityRefreshTests {
    @Test func startKeyedEntryIsResolvedAgainAfterTheTokenExpires() {
        let clock = IdentityTestClock()
        let resolver = IdentityTestResolver(names: ["xpcproxy", "RealService"])
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { resolver.identity(pid: $0) })

        let before = store.identity(pid: 42, start: 100)
        #expect(before.name == "xpcproxy", "the pre-exec name is all that is known before the exec")
        #expect(resolver.callCount() == 1)

        clock.advance(9)
        #expect(store.identity(pid: 42, start: 100).name == "xpcproxy")
        #expect(resolver.callCount() == 1, "a hit inside the TTL must not resolve again")

        clock.advance(2)
        let after = store.identity(pid: 42, start: 100)
        #expect(after.name == "RealService", "the same pid and start time, a different executable")
        #expect(after.path == "/tmp/metrics-perf/identity/RealService")
        #expect(resolver.callCount() == 2)

        clock.advance(1)
        #expect(store.identity(pid: 42, start: 100).name == "RealService")
        #expect(resolver.callCount() == 2, "the refreshed identity is cached for the next token")
    }

    @Test func pidKeyedEntryIsResolvedAgainAfterTheTokenExpires() {
        let clock = IdentityTestClock()
        let resolver = IdentityTestResolver(names: ["env", "node"])
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { resolver.identity(pid: $0) })

        #expect(store.identity(pid: 7).name == "env")
        clock.advance(10)
        #expect(store.identity(pid: 7).name == "node")
        #expect(resolver.callCount() == 2)
    }

    @Test func reusedPidIsResolvedWithoutWaitingForTheToken() {
        let clock = IdentityTestClock()
        let resolver = IdentityTestResolver(names: ["old", "new"])
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { resolver.identity(pid: $0) })

        #expect(store.identity(pid: 9, start: 1).name == "old")
        #expect(store.identity(pid: 9, start: 2).name == "new", "a new start time is a new process")
        #expect(resolver.callCount() == 2)
    }

    @Test func aClockThatWentBackwardsResolvesAgain() {
        let clock = IdentityTestClock()
        let resolver = IdentityTestResolver(names: ["first", "second"])
        let store = ProcessIdentityStore(ttl: 10, now: { clock.now }, resolve: { resolver.identity(pid: $0) })

        #expect(store.identity(pid: 5, start: 1).name == "first")
        clock.advance(-30)
        #expect(store.identity(pid: 5, start: 1).name == "second",
                "an entry dated in the future cannot be trusted")
    }
}

private final class IdentityTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000)

    var now: Date { lock.withLock { date } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }
}

private final class IdentityTestResolver: @unchecked Sendable {
    private let lock = NSLock()
    private let names: [String]
    private var calls = 0

    init(names: [String]) { self.names = names }

    func callCount() -> Int { lock.withLock { calls } }

    func identity(pid: Int32) -> ProcessIdentity {
        let index: Int = lock.withLock {
            calls += 1
            return min(calls, names.count) - 1
        }
        let name = names[index]
        return ProcessIdentity(path: "/tmp/metrics-perf/identity/\(name)", name: name,
                               appPath: nil, appName: nil)
    }
}
