import Foundation
import Testing
@testable import MacHelper
@testable import Metrics
@testable import Storage

/// The 1 h and 24 h power charts read the same split as the live chart once the stored minutes
/// carry it, and keep the single total line for minutes recorded before it existed.
@Suite("Power history bands")
@MainActor
struct PanelPowerTabTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ offset: TimeInterval, power: Double?, cpu: Double?, gpu: Double?) -> MetricSample {
        MetricSample(time: t0.addingTimeInterval(offset), power: power, cpuPower: cpu, gpuPower: gpu)
    }

    @Test func historyStacksTheStoredSplitWithRestOfSystem() {
        let samples = [
            sample(0, power: 30, cpu: 8, gpu: 2),
            sample(60, power: 40, cpu: 10, gpu: 4),
        ]
        let series = PowerTrendSeries.history(samples, systemRail: true)
        #expect(series.map(\.id) == ["cpu", "gpu", "rest"])
        #expect(series[0].points.map(\.value) == [8, 10])
        #expect(series[1].points.map(\.value) == [2, 4])
        #expect(series[2].points.map(\.value) == [20, 26])
    }

    @Test func historyWithoutSplitKeepsTheSingleTotalLine() {
        let samples = [
            sample(0, power: 30, cpu: nil, gpu: nil),
            sample(60, power: 40, cpu: nil, gpu: nil),
        ]
        let series = PowerTrendSeries.history(samples, systemRail: true)
        #expect(series.count == 1)
        #expect(series.first?.id == "power")
        #expect(series.first?.name == String(localized: "System"))
        #expect(series.first?.points.map(\.value) == [30, 40])
    }

    @Test func historyOnAMacWithoutTheSystemRailHasNoRestBand() {
        let series = PowerTrendSeries.history([sample(0, power: 2, cpu: 8, gpu: 2)], systemRail: false)
        #expect(series.map(\.id) == ["cpu", "gpu"])
        #expect(series.last?.name == String(localized: "GPU"))
    }

    @Test func restSkipsMinutesWithoutATotalInsteadOfGuessing() {
        let samples = [
            sample(0, power: nil, cpu: 8, gpu: 2),
            sample(60, power: 40, cpu: 10, gpu: 4),
        ]
        let series = PowerTrendSeries.history(samples, systemRail: true)
        let rest = series.first { $0.id == "rest" }
        #expect(rest?.points.map(\.date) == [t0.addingTimeInterval(60)])
        #expect(rest?.points.map(\.value) == [26])
    }

    @Test func minutesRecordedBeforeTheSplitKeepTheirTotalInTheRestBand() {
        let samples = [
            sample(0, power: 30, cpu: nil, gpu: nil),
            sample(60, power: 40, cpu: 10, gpu: 4),
        ]
        let series = PowerTrendSeries.history(samples, systemRail: true)
        #expect(series.map(\.id) == ["cpu", "gpu", "rest"])
        // The old minute has no parts, so its whole total sits in the rest band; the total row
        // still reads 30 W there.
        #expect(series[2].points.map(\.value) == [30, 26])
    }

    @Test func emptyHistoryProducesNoBands() {
        #expect(PowerTrendSeries.history([], systemRail: true).isEmpty)
    }

    @Test func liveStacksCPUAndGPUWithRestOfSystem() {
        let store = MonitorStore.makeForTests()
        store.seed(.power(PowerReading(cpuWatts: 8, gpuWatts: 2, aneWatts: nil, dramWatts: nil,
                                       systemWatts: 30, hasSystemRail: true, channels: [:])))
        let series = PowerTrendSeries.live(store, systemRail: true)
        #expect(series.map(\.id) == ["cpu", "gpu", "rest"])
        #expect(series[2].points.map(\.value) == [20])
    }
}
