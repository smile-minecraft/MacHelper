import Foundation
import Telemetry
import Testing
@testable import Telemetry

/// Consent, bounded buffer, and retry/cancellation state of the telemetry client.
@Suite struct MonitorStateMachineTelemetryTests {
    @Test func cancellationStopsFurtherSends() async {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(20) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let plan = MonitorStateMachineCancelPlan.random(using: &local)
            guard let failure = await plan.run() else { continue }
            Issue.record("seed \(sampleSeed) root \(root) \(plan) :: \(failure)")
            return
        }
    }

    @Test func retryBudgetMatchesThePolicy() async {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(20) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let failures = Int(local.next() % 6)
            let delays = Int(local.next() % 5)
            let rejected = local.next() % 4 == 0
            let transport = MonitorStateMachineScriptTransport(failuresBeforeSuccess: failures, rejected: rejected)
            let retry = RetryingTelemetryTransport(
                base: transport,
                policy: TelemetryRetryPolicy(delays: Array(repeating: .milliseconds(1), count: delays)),
                sleep: { _ in })
            var sawRejection = false
            var sawTransient = false
            do {
                try await retry.send(MonitorStateMachineTelemetryHarness.envelope())
            } catch TelemetryTransportError.rejectedStatus(400) {
                sawRejection = true
            } catch MockTransportError.transient {
                sawTransient = true
            } catch {
                Issue.record("seed \(sampleSeed) unexpected \(error)")
                return
            }
            let sends = await transport.sends
            if rejected {
                if sends != 1 || !sawRejection {
                    Issue.record("seed \(sampleSeed) rejection sends=\(sends) saw=\(sawRejection)")
                    return
                }
            } else if failures > delays {
                if sends != delays + 1 || !sawTransient {
                    Issue.record("seed \(sampleSeed) budget sends=\(sends) delays=\(delays) failures=\(failures)")
                    return
                }
            } else if sends != failures + 1 || sawTransient || sawRejection {
                Issue.record("seed \(sampleSeed) success sends=\(sends) failures=\(failures)")
                return
            }
        }
    }

    @Test func consentBufferAndFlush() async {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(25) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let events = (0..<Int(8 + local.next() % 12)).map { _ in MonitorStateMachineClientEvent.random(using: &local) }
            guard let failure = await MonitorStateMachineTelemetryHarness.runClient(events, limit: 3, seed: sampleSeed) else {
                continue
            }
            let shrunk = await MonitorStateMachineTelemetryHarness.shrink(events) {
                await MonitorStateMachineTelemetryHarness.runClient($0, limit: 3, seed: sampleSeed) != nil
            }
            let replayed = await MonitorStateMachineTelemetryHarness.runClient(shrunk, limit: 3, seed: sampleSeed)
            Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(replayed ?? failure)")
            return
        }
    }

    @Test func theBufferDropsTheOldestEventFirst() async {
        let suite = "machelper.monitor-state-machine.fifo"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = TelemetryPreferences(suiteName: suite, infoDictionary: [:])
        let transport = MonitorStateMachineFailSwitch()
        let client = TelemetryClient(preferences: preferences, transport: transport, bufferLimit: 3)
        await client.setEnabled(true)
        await client.stopPeriodicFlush()
        for value in 1...5 {
            await client.recordAppLaunch(coldStartMsBucket: value)
        }
        #expect(await client.bufferedEventCount == 3)
        await client.flush()
        let batches = await transport.batches
        #expect(batches.count == 1)
        #expect(batches.first == ["3", "4", "5"],
                "the ring buffer keeps the newest events in order")
    }

    @Test func periodicFlushSendsBufferedEventsAndStops() async throws {
        let suite = "machelper.monitor-state-machine.periodic"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = TelemetryPreferences(suiteName: suite, infoDictionary: [:])
        let transport = MonitorStateMachineFailSwitch()
        let client = TelemetryClient(preferences: preferences, transport: transport, bufferLimit: 10)
        // Opting in starts the launch cadence; replace it with a fast one for the test.
        await client.setEnabled(true)
        await client.stopPeriodicFlush()
        await client.recordAppLaunch(coldStartMsBucket: 1)
        await client.recordAppLaunch(coldStartMsBucket: 2)
        await client.startPeriodicFlush(interval: .milliseconds(1))
        // Waits for the event the test is about — the transport receiving a batch — and returns
        // as soon as it happens. The timeout is only a ceiling for a busy machine, not the wait:
        // the flush loop is a utility task, so a crowded runner can delay its first slice.
        try await MonitorStateMachineTelemetryHarness.waitFor(timeout: 30) { await transport.count >= 1 }
        #expect(await client.bufferedEventCount == 0)
        let sent = await transport.count
        await client.stopPeriodicFlush()
        try await Task.sleep(for: .milliseconds(60))
        #expect(await transport.count == sent, "a stopped periodic flush must not send again")
    }
}

private enum MonitorStateMachineCancelPoint: CaseIterable {
    /// The task is already cancelled when the first attempt would start.
    case beforeSend
    /// The transport itself is cancelled, which URLSession reports as `URLError(.cancelled)`.
    case duringSend
    /// The first attempt fails transiently and the task is cancelled during the delay.
    case duringSleep
}

private struct MonitorStateMachineCancelPlan: Equatable, CustomStringConvertible {
    var point: MonitorStateMachineCancelPoint
    var delayCount: Int

    var description: String { "point=\(point) delays=\(delayCount)" }

    static func random(using rng: inout MonitorStateMachinePropertySupport.SplitMix64) -> Self {
        let points = MonitorStateMachineCancelPoint.allCases
        let point = points[Int(rng.next() % UInt64(points.count))]
        return Self(point: point, delayCount: 1 + Int(rng.next() % 4))
    }

    func run() async -> String? {
        let transport = MonitorStateMachineScriptTransport(failuresBeforeSuccess: 99,
                                                           rejected: false,
                                                           cancelInsideSend: point == .duringSend)
        let retry = RetryingTelemetryTransport(
            base: transport,
            policy: TelemetryRetryPolicy(delays: Array(repeating: .milliseconds(1), count: delayCount)),
            sleep: { _ in
                if self.point == .duringSleep {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        let task = Task {
            if point == .beforeSend {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            try await retry.send(MonitorStateMachineTelemetryHarness.envelope())
        }
        let result = await task.result
        let sends = await transport.sends
        switch point {
        case .beforeSend:
            guard sends == 0 else { return "a cancelled task still sent \(sends) time(s)" }
        case .duringSend, .duringSleep:
            guard sends == 1 else { return "cancellation still sent \(sends) time(s)" }
        }
        guard case .failure(let error) = result, error is CancellationError else {
            return "cancellation surfaced as \(result)"
        }
        return nil
    }
}

private enum MonitorStateMachineClientEvent: Equatable, CustomStringConvertible {
    case enable
    case disable
    case record
    case flushOK
    case flushFail
    case startPeriodic
    case stopPeriodic

    var description: String {
        switch self {
        case .enable: "enable"
        case .disable: "disable"
        case .record: "record"
        case .flushOK: "flushOK"
        case .flushFail: "flushFail"
        case .startPeriodic: "startPeriodic"
        case .stopPeriodic: "stopPeriodic"
        }
    }

    static func random(using rng: inout MonitorStateMachinePropertySupport.SplitMix64) -> Self {
        switch rng.next() % 7 {
        case 0: .enable
        case 1: .disable
        case 2: .record
        case 3: .flushOK
        case 4: .flushFail
        case 5: .startPeriodic
        default: .stopPeriodic
        }
    }
}

private actor MonitorStateMachineScriptTransport: TelemetryTransport {
    private(set) var sends = 0
    private let failuresBeforeSuccess: Int
    private let rejected: Bool
    private let cancelInsideSend: Bool

    init(failuresBeforeSuccess: Int, rejected: Bool, cancelInsideSend: Bool = false) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
        self.rejected = rejected
        self.cancelInsideSend = cancelInsideSend
    }

    func send(_ envelope: TelemetryEnvelope) async throws {
        sends += 1
        if rejected { throw TelemetryTransportError.rejectedStatus(400) }
        if cancelInsideSend {
            withUnsafeCurrentTask { $0?.cancel() }
            throw URLError(.cancelled)
        }
        if sends <= failuresBeforeSuccess { throw MockTransportError.transient }
    }
}

private actor MonitorStateMachineFailSwitch: TelemetryTransport {
    private var fail = false
    /// The `cold_start_ms` of every event in each batch, in wire order.
    private(set) var batches: [[String]] = []

    var count: Int { batches.count }

    func setFail(_ fail: Bool) { self.fail = fail }

    func send(_ envelope: TelemetryEnvelope) async throws {
        batches.append(envelope.events.compactMap { $0.properties["cold_start_ms"] })
        if fail { throw MockTransportError.transient }
    }
}

private enum MonitorStateMachineTelemetryHarness {
    static func envelope() -> TelemetryEnvelope {
        TelemetryEnvelope(installId: "monitor-state-machine", events: [])
    }

    static func waitFor(timeout: TimeInterval = 3, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw MonitorStateMachineTimeout()
    }

    static func runClient(_ events: [MonitorStateMachineClientEvent], limit: Int, seed: UInt64) async -> String? {
        let suite = "machelper.monitor-state-machine.\(seed)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = TelemetryPreferences(suiteName: suite, infoDictionary: [:])
        let transport = MonitorStateMachineFailSwitch()
        let client = TelemetryClient(preferences: preferences, transport: transport, bufferLimit: limit)
        var enabled = false
        var buffered = 0

        for event in events {
            switch event {
            case .enable:
                await client.setEnabled(true)
                enabled = true
            case .disable:
                await client.setEnabled(false)
                enabled = false
                buffered = 0
            case .record:
                await client.recordAppLaunch(coldStartMsBucket: 10)
                if enabled {
                    if buffered >= limit { buffered -= 1 }
                    buffered += 1
                }
            case .flushOK:
                await transport.setFail(false)
                let before = await transport.count
                await client.flush()
                let after = await transport.count
                if enabled && buffered > 0 {
                    if after != before + 1 { return "successful flush did not send" }
                    buffered = 0
                } else if after != before {
                    return "flush sent while there was nothing to send"
                }
            case .flushFail:
                await transport.setFail(true)
                let before = await transport.count
                await client.flush()
                let after = await transport.count
                if enabled && buffered > 0 {
                    if after != before + 1 { return "failed flush did not attempt a send" }
                    buffered = 0
                } else if after != before {
                    return "failed flush sent an empty or disabled buffer"
                }
            case .startPeriodic, .stopPeriodic:
                // The periodic cadence is asserted by its own test: the random sequence cannot
                // observe a background flush without waiting on wall-clock time.
                break
            }
            let actual = await client.bufferedEventCount
            if actual != buffered { return "buffer \(actual) != \(buffered) after \(event)" }
            if await client.isEnabled != enabled { return "enabled flag drifted after \(event)" }
            if !enabled && defaults.string(forKey: TelemetryPreferences.installIDKey) != nil {
                return "install id survived opt-out"
            }
        }
        await client.stopPeriodicFlush()
        return nil
    }

    static func shrink(_ events: [MonitorStateMachineClientEvent],
                       fails: ([MonitorStateMachineClientEvent]) async -> Bool) async -> [MonitorStateMachineClientEvent] {
        var current = events
        var progressed = true
        while progressed {
            progressed = false
            var index = 0
            while index < current.count {
                var trial = current
                trial.remove(at: index)
                let failed = await fails(trial)
                if !trial.isEmpty && failed {
                    current = trial
                    progressed = true
                } else {
                    index += 1
                }
            }
        }
        return current
    }
}

private struct MonitorStateMachineTimeout: Error {}
