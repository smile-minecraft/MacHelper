import Foundation
import Testing
@testable import Telemetry

/// Consent, bounded buffer, and retry/cancellation state of the telemetry client.
@Suite struct MonitorStateMachineTelemetryTests {
    @Test func cancellationStopsFurtherSends() async {
        let root = MonitorStateMachineTelemetryHarness.rootSeed()
        var rng = MonitorStateMachineTelemetryHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineTelemetryHarness.iterations(20) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineTelemetryHarness.SplitMix64(state: sampleSeed)
            let plan = MonitorStateMachineCancelPlan.random(using: &local)
            let outcome = await plan.run()
            guard let failure = outcome else { continue }
            Issue.record("seed \(sampleSeed) root \(root) \(plan) :: \(failure)")
            return
        }
    }

    @Test func retryBudgetMatchesThePolicy() async {
        let root = MonitorStateMachineTelemetryHarness.rootSeed()
        var rng = MonitorStateMachineTelemetryHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineTelemetryHarness.iterations(20) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineTelemetryHarness.SplitMix64(state: sampleSeed)
            let failures = Int(local.next() % 6)
            let delays = Int(local.next() % 5)
            let rejected = local.next() % 4 == 0
            let transport = MonitorStateMachineScriptTransport(failuresBeforeSuccess: failures,
                                                               rejected: rejected)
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
        let root = MonitorStateMachineTelemetryHarness.rootSeed()
        var rng = MonitorStateMachineTelemetryHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineTelemetryHarness.iterations(25) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineTelemetryHarness.SplitMix64(state: sampleSeed)
            let events = (0..<Int(8 + local.next() % 12)).map { _ in MonitorStateMachineClientEvent.random(using: &local) }
            if let failure = await MonitorStateMachineTelemetryHarness.runClient(events, limit: 3, seed: sampleSeed) {
                let shrunk = await MonitorStateMachineTelemetryHarness.shrink(events) { candidate in
                    await MonitorStateMachineTelemetryHarness.runClient(candidate, limit: 3, seed: sampleSeed) != nil
                }
                Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(failure)")
                return
            }
        }
    }
}

private struct MonitorStateMachineCancelPlan: Equatable, CustomStringConvertible {
    var preCancel: Bool
    var delayCount: Int
    var cancelOnSleep: Bool

    var description: String { "preCancel=\(preCancel) delays=\(delayCount) cancelOnSleep=\(cancelOnSleep)" }

    static func random(using rng: inout MonitorStateMachineTelemetryHarness.SplitMix64) -> Self {
        let preCancel = rng.next() % 2 == 0
        return Self(preCancel: preCancel,
                    delayCount: preCancel ? Int(rng.next() % 4) : 1 + Int(rng.next() % 4),
                    cancelOnSleep: true)
    }

    func run() async -> String? {
        let transport = MonitorStateMachineScriptTransport(failuresBeforeSuccess: 99, rejected: false)
        let retry = RetryingTelemetryTransport(
            base: transport,
            policy: TelemetryRetryPolicy(delays: Array(repeating: .milliseconds(1), count: delayCount)),
            sleep: { _ in
                if self.cancelOnSleep {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        let task = Task {
            if preCancel {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            try await retry.send(MonitorStateMachineTelemetryHarness.envelope())
        }
        let result = await task.result
        let sends = await transport.sends
        if preCancel {
            guard sends == 0 else { return "cancelled task still sent \(sends) time(s)" }
            guard case .failure(let error) = result, error is CancellationError else {
                return "pre-cancel result \(result)"
            }
            return nil
        }
        guard delayCount > 0, cancelOnSleep else { return nil }
        guard sends == 1 else { return "sleep cancellation still sent \(sends) time(s)" }
        guard case .failure(let error) = result, error is CancellationError else {
            return "post-sleep result \(result)"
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

    static func random(using rng: inout MonitorStateMachineTelemetryHarness.SplitMix64) -> Self {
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

    init(failuresBeforeSuccess: Int, rejected: Bool) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
        self.rejected = rejected
    }

    func send(_ envelope: TelemetryEnvelope) async throws {
        sends += 1
        if rejected { throw TelemetryTransportError.rejectedStatus(400) }
        if sends <= failuresBeforeSuccess { throw MockTransportError.transient }
    }
}

private actor MonitorStateMachineFailSwitch: TelemetryTransport {
    private var fail = false
    private(set) var batches: [[String]] = []

    func setFail(_ fail: Bool) { self.fail = fail }

    func send(_ envelope: TelemetryEnvelope) async throws {
        batches.append(envelope.events.map(\.name))
        if fail { throw MockTransportError.transient }
    }
}

private enum MonitorStateMachineTelemetryHarness {
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func iterations(_ fallback: Int) -> Int {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_ITERATIONS"],
           let value = Int(raw), value > 0 {
            return value
        }
        return fallback
    }

    static func rootSeed() -> UInt64 {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_SEED"],
           let value = UInt64(raw) {
            return value
        }
        return 0x4D4F4E5354415445
    }

    static func envelope() -> TelemetryEnvelope {
        TelemetryEnvelope(installId: "monitor-state-machine", events: [])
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
        var periodic = false

        for event in events {
            switch event {
            case .enable:
                await client.setEnabled(true)
                enabled = true
            case .disable:
                await client.setEnabled(false)
                enabled = false
                buffered = 0
                periodic = false
            case .record:
                await client.recordAppLaunch(coldStartMsBucket: 10)
                if enabled {
                    if buffered >= limit { buffered -= 1 }
                    buffered += 1
                }
            case .flushOK:
                await transport.setFail(false)
                let before = await transport.batches.count
                await client.flush()
                let after = await transport.batches.count
                if enabled && buffered > 0 {
                    if after != before + 1 { return "successful flush did not send" }
                    buffered = 0
                } else if after != before {
                    return "flush sent while there was nothing to send"
                }
            case .flushFail:
                await transport.setFail(true)
                let before = await transport.batches.count
                await client.flush()
                let after = await transport.batches.count
                if enabled && buffered > 0 {
                    if after != before + 1 { return "failed flush did not attempt a send" }
                    buffered = 0
                } else if after != before {
                    return "failed flush sent an empty or disabled buffer"
                }
            case .startPeriodic:
                await client.startPeriodicFlush(interval: .seconds(60))
                periodic = enabled || periodic
            case .stopPeriodic:
                await client.stopPeriodicFlush()
                periodic = false
            }
            let actual = await client.bufferedEventCount
            if actual != buffered { return "buffer \(actual) != \(buffered) after \(event)" }
            if await client.isEnabled != enabled { return "enabled flag drifted after \(event)" }
            if !enabled && defaults.string(forKey: TelemetryPreferences.installIDKey) != nil {
                return "install id survived opt-out"
            }
        }
        await client.stopPeriodicFlush()
        _ = periodic
        return nil
    }

    static func shrink(_ events: [MonitorStateMachineClientEvent],
                       fails: ([MonitorStateMachineClientEvent]) async -> Bool) async -> [MonitorStateMachineClientEvent] {
        var current = events
        var index = 0
        while index < current.count {
            var trial = current
            trial.remove(at: index)
            let failed = await fails(trial)
            if !trial.isEmpty && failed {
                current = trial
            } else {
                index += 1
            }
        }
        return current
    }
}


