import Darwin
import Foundation
import Metrics
import Testing
@testable import MacHelper
@testable import Metrics
@testable import Storage

/// CPU-time probe for the once-per-second menu bar work. It calls the production functions and
/// writes the medians (one sample per process run) under the checkout's ignored `tmp/` folder so
/// baseline and optimized runs can be compared without asserting machine-specific thresholds.
@Suite("MonitorPanelMotion benchmark")
@MainActor
struct MonitorPanelMotionBenchmarkTests {
    @Test func sampleWorkPerSecond() throws {
        let store = MonitorStore.makeForTests(modules: [.cpu, .memory, .network])
        var config = MonitorConfiguration.default
        config.modules[.cpu] = ModuleConfig(enabled: true, inMenuBar: true, style: .sparkline, interval: 1)
        config.modules[.memory] = ModuleConfig(enabled: true, inMenuBar: true, style: .columns, interval: 1)
        config.modules[.network] = ModuleConfig(enabled: true, inMenuBar: true, style: .dual, interval: 1)
        store.settings.configuration = config
        for i in 0..<660 {
            store.seed(.cpu(CPUReading(total: 0.4, performance: nil, efficiency: nil,
                                       perCore: [0.4], coreKinds: [], system: 0.1, user: 0.3)))
            store.seed(.memory(MemoryReading(totalBytes: 16, usedBytes: 8, appBytes: 4, wiredBytes: 2,
                                             compressedBytes: 2, swapUsedBytes: 0, pressure: .normal)))
            store.seed(.network(NetworkReading(inBytesPerSecond: Double(i), outBytesPerSecond: Double(i) * 2)))
        }
        let cached = store.menuBarItems()
        let pointsInModels = cached.reduce(0) { $0 + $1.series.count + ($1.secondarySeries?.count ?? 0) }

        let seriesIterations = 2_000
        let itemIterations = 2_000
        let compareIterations = 2_000
        var checksum = 0.0

        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        func nanoseconds(_ ticks: UInt64) -> Double {
            Double(ticks) * Double(info.numer) / Double(info.denom)
        }

        var start = mach_absolute_time()
        for _ in 0..<seriesIterations {
            let points = PanelSeries.live(store, .netIn)
            checksum += points.first?.value ?? 0
        }
        let seriesNs = nanoseconds(mach_absolute_time() - start) / Double(seriesIterations)

        start = mach_absolute_time()
        for _ in 0..<itemIterations {
            let items = store.menuBarItems()
            checksum += Double(items.count)
        }
        let itemsNs = nanoseconds(mach_absolute_time() - start) / Double(itemIterations)

        start = mach_absolute_time()
        for _ in 0..<compareIterations {
            if store.menuBarItems() == cached { checksum += 1 }
        }
        let compareNs = nanoseconds(mach_absolute_time() - start) / Double(compareIterations)

        #expect(checksum.isFinite)

        let source = URL(fileURLWithPath: #filePath)
        let root = source.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let output = root.appendingPathComponent("tmp").appendingPathComponent("monitor-panel-motion-benchmark.json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = """
        {"seriesNsPerCall":\(seriesNs),"itemsNsPerCall":\(itemsNs),"compareNsPerCall":\(compareNs),"pointsInModels":\(pointsInModels),"seriesIterations":\(seriesIterations),"itemIterations":\(itemIterations),"compareIterations":\(compareIterations)}
        """
        try payload.write(to: output, atomically: true, encoding: .utf8)
    }
}
