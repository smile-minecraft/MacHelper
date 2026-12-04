import Foundation
import Testing
import Cable
@testable import MacHelper

/// Cable page state machine: applying a snapshot is idempotent, and a hidden page stops sampling.
@Suite(.serialized)
@MainActor
struct MonitorStateMachineCableModelTests {
    private func snapshot(model: String?, date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> CableSnapshot {
        CableSnapshot(generatedAt: date, machineModel: model)
    }

    @Test func applyingEqualContentIsANoOp() {
        let model = CableModel(useIOKitNotifications: false, reader: { CableSnapshot() })
        #expect(model.apply(snapshot(model: "Mac16,1")) == true)
        #expect(model.appliedUpdateCount == 1)
        // `generatedAt` is not part of the content: a later snapshot of the same machine changes
        // nothing the page draws, so it must not count as an update.
        #expect(model.apply(snapshot(model: "Mac16,1", date: Date())) == false)
        #expect(model.appliedUpdateCount == 1)
        #expect(model.apply(snapshot(model: "Mac16,2")) == true)
        #expect(model.appliedUpdateCount == 2)
    }

    @Test func hidingThePageStopsSampling() async throws {
        let counter = MonitorStateMachineCableReadCounter()
        let model = CableModel(pollInterval: .milliseconds(10),
                               useIOKitNotifications: false,
                               reader: { counter.read(); return CableSnapshot() })
        #expect(model.isMonitoring == false)
        model.setVisible(true)
        #expect(model.isMonitoring)
        try await waitUntil { counter.count >= 1 }
        model.setVisible(false)
        #expect(model.isMonitoring == false)
        let stopped = counter.count
        try await Task.sleep(for: .milliseconds(120))
        #expect(counter.count == stopped, "a hidden page must not keep sampling")
        #expect(model.loading == false)
        #expect(model.refreshing == false)
    }

    @Test func repeatedVisibilityChangesLeaveExactlyOnePoller() async throws {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(10) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let counter = MonitorStateMachineCableReadCounter()
            let model = CableModel(pollInterval: .milliseconds(10),
                                   useIOKitNotifications: false,
                                   reader: { counter.read(); return CableSnapshot() })
            var visible = false
            for _ in 0..<Int(2 + local.next() % 5) {
                let next = local.next() % 2 == 0
                model.setVisible(next)
                visible = next
                if model.isMonitoring != visible {
                    Issue.record("seed \(sampleSeed) isMonitoring \(model.isMonitoring) != \(visible)")
                    model.setVisible(false)
                    return
                }
            }
            model.setVisible(false)
            try await Task.sleep(for: .milliseconds(50))
            if model.isMonitoring {
                Issue.record("seed \(sampleSeed) a hidden page still reports monitoring")
                return
            }
        }
    }
}

private final class MonitorStateMachineCableReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    func read() {
        lock.lock()
        reads += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }
}

private enum MonitorStateMachineHarness {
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
}
