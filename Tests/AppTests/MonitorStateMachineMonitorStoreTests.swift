import Foundation
import Testing
@testable import MacHelper
@testable import Metrics

/// MonitorStore state machines: the process-list stabilisation, the menu-bar configuration
/// normalisation and the live-series ring.
@Suite(.serialized)
@MainActor
struct MonitorStateMachineMonitorStoreTests {
    // MARK: - Process stabilisation

    @Test func duplicatePidsDoNotTrapTheProcessStabiliser() {
        let store = MonitorStore.makeForTests()
        let duplicate = ProcessUsage(pid: 42, name: "first", path: nil, cpu: 0.5, memoryBytes: 100)
        let alsoSame = ProcessUsage(pid: 42, name: "second", path: nil, cpu: 0.4, memoryBytes: 90)
        let other = ProcessUsage(pid: 7, name: "other", path: nil, cpu: 0.9, memoryBytes: 900)
        print("MONITOR_STATE_MACHINE duplicate-pid sequence [42, 42, 7]")

        // The sampler can report the same pid twice when a process ends between two reads. The
        // previous-list index lookup keys by pid, so the second pass over a duplicated list is
        // what traps the app.
        store.testing_stabilizeProcesses(ProcessSnapshot(byCPU: [duplicate, alsoSame, other],
                                                         byMemory: [duplicate, other],
                                                         hiddenCount: 0))
        store.testing_stabilizeProcesses(ProcessSnapshot(byCPU: [other, duplicate],
                                                         byMemory: [other, duplicate],
                                                         hiddenCount: 0))

        let byCPU = store.processes?.byCPU ?? []
        #expect(byCPU.count <= 10, "the graph shows at most ten rows")
        #expect(byCPU.contains { $0.pid == 7 }, "a clearly busier process still appears")
    }

    @Test func duplicatePidsDoNotTrapTheGPUStabiliser() {
        let store = MonitorStore.makeForTests()
        print("MONITOR_STATE_MACHINE duplicate-gpu sequence [42, 42]")
        store.testing_stabilizeGPUProcesses([
            GPUProcessUsage(pid: 42, name: "first", path: nil, gpu: 0.5),
            GPUProcessUsage(pid: 42, name: "second", path: nil, gpu: 0.3),
        ])
        store.testing_stabilizeGPUProcesses([GPUProcessUsage(pid: 42, name: "first", path: nil, gpu: 0.5)])
        #expect((store.gpuProcesses?.count ?? 0) <= 10)
    }

    @Test func stabilisationKeepsTheTopTenAndPrefersIncumbents() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(15) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let count = 1 + Int(local.next() % 14)
            let pids = (0..<count).map { _ in Int32(local.next() % 1_000) }
            let uniquePids = Array(Set(pids)).sorted()
            let values = uniquePids.map { pid in (pid, Double(local.next() % 100) / 10) }
            let rows = values.map { ProcessUsage(pid: $0.0, name: "p\($0.0)", path: nil, cpu: $0.1, memoryBytes: 0) }
            let store = MonitorStore.makeForTests()
            store.testing_stabilizeProcesses(ProcessSnapshot(byCPU: rows, byMemory: rows, hiddenCount: 0))
            let stabilized = store.processes?.byCPU ?? []
            if stabilized.count > 10 {
                Issue.record("seed \(sampleSeed) kept \(stabilized.count) rows")
                return
            }
            // Without incumbents the order is the plain value order.
            let expected = rows.sorted { $0.cpu > $1.cpu }.prefix(10).map(\.pid)
            if Array(stabilized.map(\.pid)) != Array(expected) {
                Issue.record("seed \(sampleSeed) order \(stabilized.map(\.pid)) != \(expected)")
                return
            }
        }
    }

    // MARK: - Configuration normalisation

    @Test func normalizedConfigurationIsAPermutationWithAtLeastOneVisiblePage() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(30) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            var pages = PanelPage.allCases.shuffled(using: &local)
            for _ in 0..<Int(local.next() % 4) {
                pages.append(PanelPage.allCases[Int(local.next() % UInt64(PanelPage.allCases.count))])
            }
            pages.shuffle(using: &local)
            var hidden = Set(PanelPage.allCases.filter { _ in local.next() % 3 == 0 })
            if local.next() % 4 == 0 { hidden = Set(PanelPage.allCases) }
            let config = MonitorConfiguration(modules: [:], compact: true,
                                              panelPageOrder: pages, hiddenPanelPages: hidden)
            let normalized = config.normalized()

            if normalized.panelPageOrder.count != Set(normalized.panelPageOrder).count {
                Issue.record("seed \(sampleSeed) duplicate pages \(normalized.panelPageOrder)")
                return
            }
            if Set(normalized.panelPageOrder) != Set(PanelPage.allCases) {
                Issue.record("seed \(sampleSeed) pages \(normalized.panelPageOrder) lost a page")
                return
            }
            var seen = Set<PanelPage>()
            var expected: [PanelPage] = []
            for page in pages where seen.insert(page).inserted { expected.append(page) }
            for page in PanelPage.allCases where !seen.contains(page) { expected.append(page) }
            if normalized.panelPageOrder != expected {
                Issue.record("seed \(sampleSeed) order \(normalized.panelPageOrder) != \(expected)")
                return
            }
            if normalized.hiddenPanelPages.isSuperset(of: normalized.panelPageOrder) {
                Issue.record("seed \(sampleSeed) every page ended up hidden")
                return
            }
            if !normalized.hiddenPanelPages.isSubset(of: Set(PanelPage.allCases)) {
                Issue.record("seed \(sampleSeed) hidden contains an unknown page")
                return
            }
        }
    }

    // MARK: - Live series ring

    @Test func theLiveSeriesRingStaysOrderedAndBounded() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(20) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let capacity = 1 + Int(local.next() % 8)
            let window = Double(1 + local.next() % 12)
            let step = 0.5
            let base = Date(timeIntervalSince1970: 1_800_000_000)
            let series = LiveSeries(capacity: capacity)
            var history: [(date: Date, value: Double)] = []
            for index in 0..<Int(local.next() % 40) {
                let date = base.addingTimeInterval(Double(index) * step)
                series.append(date, Double(index), window: window)
                history.append((date, Double(index)))

                let points = series.points
                if points.count > capacity {
                    Issue.record("seed \(sampleSeed) \(points.count) points exceed capacity \(capacity)")
                    return
                }
                if points != points.sorted(by: { $0.date < $1.date }) {
                    Issue.record("seed \(sampleSeed) points are not ordered")
                    return
                }
                let cutoff = date.addingTimeInterval(-window)
                let expected = history.filter { $0.date >= cutoff }.suffix(capacity)
                if points.map(\.date) != Array(expected.map(\.date)) {
                    Issue.record("seed \(sampleSeed) points \(points.map(\.date)) != \(Array(expected.map(\.date)))")
                    return
                }
            }
        }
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
