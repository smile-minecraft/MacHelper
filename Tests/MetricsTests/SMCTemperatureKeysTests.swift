import Foundation
import SMCKit
import Testing
@testable import Metrics

/// A value the injected closures share with the test. The provider may be asked from another
/// thread in the app; here it keeps the bookkeeping simple.
private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value { lock.withLock { storage } }

    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&storage) } }
}

/// A clock the test moves by hand, so no test waits for real time to pass.
private final class TestClock: @unchecked Sendable {
    private let current = Box(Date(timeIntervalSince1970: 1_700_000_000))

    var now: @Sendable () -> Date { { self.current.value } }

    func advance(by interval: TimeInterval) {
        current.update { $0 = $0.addingTimeInterval(interval) }
    }
}

/// On Apple Silicon HID covers CPU and device sensors but has no GPU sensor, so the SMC `Tg*`
/// keys are the only source of GPU temperature. When the first key-table walk came back empty or
/// without a GPU key, the empty answer was kept for the lifetime of the process and the GPU
/// readings stayed unavailable until the app was restarted. These pin that an incomplete answer
/// is retried instead of being frozen.
@Suite struct SMCTemperatureKeysTests {
    private static let gpuKey = FourCC("Tg0G")
    private static let cpuKey = FourCC("TC0P")

    @Test func emptyDiscoveryIsRetriedAfterTheBackoffAndThenYieldsGPUKeys() {
        let clock = TestClock()
        let runs = Box(0)
        let provider = SMCTemperatureKeys(now: clock.now, needsGPUKeys: { true }, discover: {
            runs.update { $0 += 1 }
            return runs.value == 1 ? [] : [Self.cpuKey, Self.gpuKey]
        })

        #expect(provider.keys.isEmpty, "the first, empty answer is served but not settled")
        #expect(runs.value == 1)

        clock.advance(by: 10)
        #expect(provider.keys.isEmpty)
        #expect(runs.value == 1, "no key-table walk inside the backoff window")

        clock.advance(by: 25)
        #expect(provider.keys == [Self.cpuKey, Self.gpuKey])
        #expect(runs.value == 2)

        clock.advance(by: 3600)
        #expect(provider.keys == [Self.cpuKey, Self.gpuKey])
        #expect(runs.value == 2, "a complete answer settles and is not discovered again")
    }

    @Test func aFailedDiscoveryIsRetriedAfterTheBackoff() {
        let clock = TestClock()
        let runs = Box(0)
        let provider = SMCTemperatureKeys(now: clock.now, needsGPUKeys: { true }, discover: {
            runs.update { $0 += 1 }
            if runs.value == 1 { throw SMCError.serviceNotFound }
            return [Self.cpuKey, Self.gpuKey]
        })

        #expect(provider.keys.isEmpty, "a failed walk answers with nothing, for now")
        #expect(runs.value == 1)

        clock.advance(by: 29)
        #expect(provider.keys.isEmpty)
        #expect(runs.value == 1, "no key-table walk inside the backoff window")

        clock.advance(by: 1)
        #expect(provider.keys == [Self.cpuKey, Self.gpuKey])
        #expect(runs.value == 2)
    }

    @Test func aResultWithoutGPUKeysIsRetriedUntilTheAttemptLimit() {
        let clock = TestClock()
        let runs = Box(0)
        let backoff = SMCTemperatureKeys.Backoff(initialInterval: 30, multiplier: 2, maxAttempts: 5)
        let cpuOnly = [FourCC("TC0P"), FourCC("Te05")]
        let provider = SMCTemperatureKeys(backoff: backoff, now: clock.now, needsGPUKeys: { true }, discover: {
            runs.update { $0 += 1 }
            return cpuOnly
        })

        #expect(provider.keys == cpuOnly, "a CPU-only answer is served while it is retried")
        #expect(runs.value == 1)

        for attempt in 1..<backoff.maxAttempts {
            clock.advance(by: backoff.delay(afterAttempt: attempt) - 1)
            #expect(provider.keys == cpuOnly)
            #expect(runs.value == attempt, "no key-table walk inside the backoff window")

            clock.advance(by: 1)
            #expect(provider.keys == cpuOnly)
            #expect(runs.value == attempt + 1)
        }
        #expect(runs.value == backoff.maxAttempts)

        // The attempt limit is reached: the answer on hand is accepted and the SMC is left alone.
        clock.advance(by: 24 * 3600)
        #expect(provider.keys == cpuOnly)
        #expect(runs.value == backoff.maxAttempts, "an exhausted provider stops walking the table")
    }

    @Test func aMachineThatNeedsNoGPUKeysSettlesOnTheFirstAnswer() {
        let clock = TestClock()
        let runs = Box(0)
        let keys = [FourCC("TC0P")]
        let provider = SMCTemperatureKeys(now: clock.now, needsGPUKeys: { false }, discover: {
            runs.update { $0 += 1 }
            return keys
        })

        #expect(provider.keys == keys)
        clock.advance(by: 3600)
        #expect(provider.keys == keys)
        #expect(runs.value == 1)
    }

    @Test func failuresAndRetriesLeaveALogLine() {
        let clock = TestClock()
        let runs = Box(0)
        let events = Box<[SMCTemperatureKeys.LogEvent]>([])
        let provider = SMCTemperatureKeys(now: clock.now, needsGPUKeys: { true }, discover: {
            runs.update { $0 += 1 }
            if runs.value == 1 { throw SMCError.serviceNotFound }
            return [Self.cpuKey]
        }, log: { event in events.update { $0.append(event) } })

        _ = provider.keys
        clock.advance(by: 30)
        _ = provider.keys

        let lines = events.value.map(\.message)
        #expect(lines.count == 2, "one line for the failed walk and one for the retry")
        #expect(lines.first?.contains("AppleSMC service not found") == true, "the failure names the error")
        #expect(lines.first?.contains("keys=0") == true, "the failure reports how many keys came back")
        #expect(lines.last?.contains("keys=1") == true, "the retry reports how many keys came back")
        #expect(lines.last?.contains("retrying in 60s") == true, "the retry reports when it runs next")
    }
}
