import AppKit
import Foundation
@testable import Metrics
import SwiftUI
import Testing
@testable import MacHelper

@Suite("PanelTrendChart and stacked layout")
@MainActor
struct PanelTrendChartTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func stackedLayoutComputesCumulativeBandsAndPreservesIndividualValues() {
        let t0 = base
        let t1 = base.addingTimeInterval(2)
        let cpu = TrendSeries(id: "cpu", name: "CPU", color: Theme.blue, points: [
            ChartPoint(date: t0, value: 4),
            ChartPoint(date: t1, value: 6),
        ])
        let gpu = TrendSeries(id: "gpu", name: "GPU", color: Theme.amber, points: [
            ChartPoint(date: t0, value: 2),
            ChartPoint(date: t1, value: 8),
        ])
        let rest = TrendSeries(id: "rest", name: "Rest of system", color: Theme.violet, points: [
            ChartPoint(date: t0, value: 10),
            ChartPoint(date: t1, value: 5),
        ])

        let result = StackedTrendLayout.build(series: [cpu, gpu, rest], gap: 15)
        #expect(result.bands.count == 3)
        #expect(result.maxY == 19)

        #expect(result.bands[0].points == [
            StackedChartPoint(date: t0, yStart: 0, yEnd: 4, value: 4),
            StackedChartPoint(date: t1, yStart: 0, yEnd: 6, value: 6),
        ])
        #expect(result.bands[1].points == [
            StackedChartPoint(date: t0, yStart: 4, yEnd: 6, value: 2),
            StackedChartPoint(date: t1, yStart: 6, yEnd: 14, value: 8),
        ])
        #expect(result.bands[2].points == [
            StackedChartPoint(date: t0, yStart: 6, yEnd: 16, value: 10),
            StackedChartPoint(date: t1, yStart: 14, yEnd: 19, value: 5),
        ])
    }

    @Test func stackedLayoutSplitsRunsAcrossGaps() {
        let s1 = TrendSeries(id: "cpu", name: "CPU", color: Theme.blue, points: [
            ChartPoint(date: base, value: 3),
            ChartPoint(date: base.addingTimeInterval(2), value: 4),
            ChartPoint(date: base.addingTimeInterval(40), value: 5),
            ChartPoint(date: base.addingTimeInterval(42), value: 6),
        ])
        let result = StackedTrendLayout.build(series: [s1], gap: 15)
        #expect(result.bands[0].runs.count == 2)
        #expect(result.bands[0].runs[0].count == 2)
        #expect(result.bands[0].runs[1].count == 2)
    }

    @Test func panelSeriesAverageAlignsBucketsAcrossSeries() {
        let a = PanelSeries.average([
            ChartPoint(date: base.addingTimeInterval(0.2), value: 2),
            ChartPoint(date: base.addingTimeInterval(1.1), value: 4),
            ChartPoint(date: base.addingTimeInterval(2.3), value: 6),
        ], bucket: 2)
        let b = PanelSeries.average([
            ChartPoint(date: base.addingTimeInterval(0.8), value: 10),
            ChartPoint(date: base.addingTimeInterval(2.7), value: 20),
        ], bucket: 2)
        #expect(a.map(\.date) == b.map(\.date))
        #expect(a.map(\.value) == [3, 6])
        #expect(b.map(\.value) == [10, 20])
    }

    @Test func stackedPowerTrendChartRendersAtPanelWidth() throws {
        let cpu = TrendSeries(id: "cpu", name: "CPU", color: Theme.blue, points: [
            ChartPoint(date: base.addingTimeInterval(-60), value: 5),
            ChartPoint(date: base.addingTimeInterval(-30), value: 12),
            ChartPoint(date: base, value: 8),
        ])
        let gpu = TrendSeries(id: "gpu", name: "GPU", color: Theme.amber, points: [
            ChartPoint(date: base.addingTimeInterval(-60), value: 3),
            ChartPoint(date: base.addingTimeInterval(-30), value: 9),
            ChartPoint(date: base, value: 6),
        ])
        let rest = TrendSeries(id: "rest", name: "Rest of system", color: Theme.violet, points: [
            ChartPoint(date: base.addingTimeInterval(-60), value: 10),
            ChartPoint(date: base.addingTimeInterval(-30), value: 11),
            ChartPoint(date: base, value: 9),
        ])

        let view = PanelTrendChart(series: [cpu, gpu, rest], range: .live,
                                   format: { Fmt.wattsLong($0) }, minimumMax: 5,
                                   stacked: true, stackedTotalTitle: "System")
            .frame(width: 420)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.nsImage)
        #expect(image.size.width == 420)
        #expect(image.size.height == 150)
    }

    @Test func diskActivityModelWarmsUpFirstRateBeforeSteadyInterval() async throws {
        let probe = SamplingProbe()
        let model = DiskActivityModel(sample: {
            let n = probe.countOneRound()
            return ProcessDiskIOSnapshot(
                capturedAt: Date(),
                items: [
                    ProcessDiskIOUsage(id: "app", name: "App", path: nil, appPath: nil, processCount: 1,
                                       readBytesPerSecond: n >= 2 ? 1_000 : nil,
                                       writeBytesPerSecond: n >= 2 ? 500 : nil,
                                       totalReadBytes: UInt64(n * 1_000),
                                       totalWriteBytes: UInt64(n * 500)),
                ],
                hasRates: n >= 2,
                hiddenCount: 0)
        })
        let task = Task { await model.run(interval: .seconds(10)) }
        defer { task.cancel() }

        // Even with a 10 s steady interval, the warmup should produce the second (rated) sample in < 2 s.
        try await waitUntil(timeout: 2) { model.snapshot?.hasRates == true }
        #expect(model.snapshot?.hasRates == true)
        #expect(probe.count >= 2)
    }

    @Test func chineseCablePortStringsUseInterfaceTerminology() throws {
        let zhHant = try AppTestResources.localization("zh-Hant")
        let zhHans = try AppTestResources.localization("zh-Hans")

        func localized(_ key: String, in bundle: Bundle) -> String {
            bundle.localizedString(forKey: key, value: nil, table: "Localizable")
        }

        #expect(localized("USB-C Ports", in: zhHant) == "USB-C 接口")
        #expect(localized("USB-C & Thunderbolt Ports", in: zhHant) == "USB-C 與 Thunderbolt 接口")
        #expect(localized("Unused Ports", in: zhHant) == "未連接的接口")
        #expect(localized("Port %lld", in: zhHant) == "%lld 號接口")
        #expect(localized("Port unknown", in: zhHant) == "接口不明")
        #expect(localized("%@ · Port %lld", in: zhHant) == "%@ · %lld 號接口")

        #expect(localized("USB-C Ports", in: zhHans) == "USB-C 接口")
        #expect(localized("Port %lld", in: zhHans) == "%lld 号接口")

        for key in ["USB-C and Thunderbolt ports, cable ratings, charging diagnostics, devices and displays.",
                    "Inspect USB-C ports, cable ratings, charging diagnostics, devices and displays.",
                    "No USB-C or Thunderbolt ports reported on this Mac."] {
            let value = localized(key, in: zhHant)
            #expect(!value.contains("埠"), "\(key) still contains 埠: \(value)")
            #expect(value.contains("接口"), "\(key) should use 接口: \(value)")
        }
    }
}
