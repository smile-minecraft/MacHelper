import Foundation
import Testing
@testable import Tweaks

/// The XPC connection to the privileged Helper: when it is reused, when it is dropped, and which
/// failures are retried.
@Suite struct TweaksHelperStateMachineHelperConnectionTests {
    private typealias Lifecycle = HelperConnectionLifecycle

    private enum Event: Equatable {
        case call
        case failConnection(UInt64)
        case failTimeout(UInt64)
        case invalidate(UInt64)
        case drop
    }

    private func violation(_ events: [Event]) -> String? {
        var lifecycle = Lifecycle()
        var live: Set<UInt64> = []
        for event in events {
            switch event {
            case .call:
                let generation = lifecycle.open()
                live.insert(generation)
                if live.count > 1 { return "opened a second connection while one was cached" }
            case .failConnection(let generation):
                let retry = lifecycle.fail(.connection, generation: generation)
                if retry != live.contains(generation) {
                    return "retry \(retry) for generation \(generation) (live: \(live.contains(generation)))"
                }
                live.remove(generation)
            case .failTimeout(let generation):
                let retry = lifecycle.fail(.timedOut, generation: generation)
                if retry { return "a timeout was retried" }
                live.remove(generation)
            case .invalidate(let generation):
                let cleared = lifecycle.invalidate(generation: generation)
                if cleared != live.contains(generation) {
                    return "invalidate of generation \(generation) reported \(cleared) (live: \(live.contains(generation)))"
                }
                live.remove(generation)
            case .drop:
                lifecycle.drop()
                live.removeAll()
            }
            // The invariant: the cache is open exactly while the lifecycle believes it has a
            // connection, and never more than one.
            if lifecycle.isOpen != !live.isEmpty { return "cache and lifecycle disagree after \(event)" }
            if live.count > 1 { return "more than one connection after \(event)" }
        }
        return nil
    }

    private func events(_ generator: inout TweaksStateMachineFuzz.SeededGenerator) -> [Event] {
        var nextGeneration: UInt64 = 1
        var known: [UInt64] = [0, 1]
        return (0..<(4 + generator.int(below: 12))).map { _ in
            switch generator.int(below: 10) {
            case 0, 1, 2: return .call
            case 3, 4:
                let generation = known[generator.int(below: known.count)]
                return .failConnection(generation)
            case 5:
                return .failTimeout(known[generator.int(below: known.count)])
            case 6, 7:
                return .invalidate(known[generator.int(below: known.count)])
            case 8:
                nextGeneration += 1; known.append(nextGeneration)
                return .call
            default: return .drop
            }
        }
    }

    @Test func oneConnectionAtATimeAndNeverASecondLiveOne() {
        TweaksStateMachineFuzz.check(events, violation)
    }

    /// A cached connection is reused for every call until it fails: opening one per call would hold
    /// several connections to the daemon and defeat launchd's idle exit.
    @Test func aCallReusesTheOpenConnection() {
        var lifecycle = Lifecycle()
        let first = lifecycle.open()
        let second = lifecycle.open()
        #expect(second == first)
        let third = lifecycle.open()
        #expect(third == first)
        #expect(lifecycle.isOpen)
    }

    /// The failure of an old connection never drops the one opened after it: the invalidation handler
    /// runs asynchronously, long after the client moved on.
    @Test func aLateInvalidationOfAnOldConnectionIsIgnored() {
        var lifecycle = Lifecycle()
        let old = lifecycle.open()
        lifecycle.drop()
        let new = lifecycle.open()
        #expect(new != old)
        let oldCleared = lifecycle.invalidate(generation: old)
        #expect(!oldCleared)
        #expect(lifecycle.openGeneration == new)
        // The new connection's own failure does clear it.
        let newCleared = lifecycle.invalidate(generation: new)
        #expect(newCleared)
        #expect(!lifecycle.isOpen)
    }

    /// A connection failure is retried once on a fresh connection; a timeout is not. A retried
    /// request that already ran would delete twice or show the authorization dialog twice.
    @Test func onlyConnectionFailuresAreRetried() {
        var lifecycle = Lifecycle()
        let generation = lifecycle.open()
        let connectionFailureRetried = lifecycle.fail(.connection, generation: generation)
        #expect(connectionFailureRetried)
        #expect(!lifecycle.isOpen)
        let retryGeneration = lifecycle.open()
        #expect(retryGeneration != generation)
        let timeoutRetried = lifecycle.fail(.timedOut, generation: retryGeneration)
        #expect(!timeoutRetried)
        #expect(!lifecycle.isOpen)
    }

    /// Dropping a connection before a repair or an update leaves nothing to reconnect to, and the
    /// answered failure of the dropped connection does not clear the one that replaces it.
    @Test func droppingBeforeARepairKeepsTheReplacement() {
        var lifecycle = Lifecycle()
        let before = lifecycle.open()
        lifecycle.drop()
        #expect(!lifecycle.isOpen)
        let after = lifecycle.open()
        #expect(after != before)
        let staleInvalidationCleared = lifecycle.invalidate(generation: before)
        #expect(!staleInvalidationCleared)
        #expect(lifecycle.openGeneration == after)
    }

    /// A timeout that arrives after the call already returned is stale and must not clear a newer
    /// connection.
    @Test func aTimeoutForAnOldGenerationIsIgnored() {
        var lifecycle = Lifecycle()
        let old = lifecycle.open()
        lifecycle.drop()
        let new = lifecycle.open()
        let staleTimeoutRetried = lifecycle.fail(.timedOut, generation: old)
        #expect(!staleTimeoutRetried)
        #expect(lifecycle.openGeneration == new)
    }

    /// The same for a connection failure: the client reported it for the connection it was calling
    /// on, and a repair or an update already opened another one. Clearing the cache unconditionally
    /// would drop the connection in use and open a second one to the same daemon.
    @Test func aConnectionFailureForAnOldGenerationIsIgnored() {
        var lifecycle = Lifecycle()
        let old = lifecycle.open()
        lifecycle.drop()
        let new = lifecycle.open()
        let staleRetried = lifecycle.fail(.connection, generation: old)
        #expect(!staleRetried)
        #expect(lifecycle.openGeneration == new)
    }
}
