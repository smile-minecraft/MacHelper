import AppKit
import Foundation
import Metrics
import QuartzCore
import SwiftUI
import Testing
@testable import MacHelper
@testable import Metrics
@testable import Storage

/// Behavioral coverage for the menu bar panel. The offscreen probe renders the real chart so a
/// sampling update is observed through SwiftUI rather than through a test-only forwarding layer.
@Suite("MonitorPanel motion contracts")
@MainActor
struct MonitorPanelMotionContractTests {
    @Test func chartDomainRoundsUpSoALargeBucketKeepsTheNewestSample() {
        let now = Date(timeIntervalSince1970: 1_800_000_123.4)
        let lastSample = now.addingTimeInterval(-600)
        let series = [TrendSeries(id: "power", name: "Power", color: .blue,
                                 points: [ChartPoint(date: lastSample, value: 1)])]
        let domain = PanelTrendChart.xDomain(for: series, range: .day, now: now)
        let distanceFromNow = abs(now.timeIntervalSince(domain.upperBound))
        #expect(distanceFromNow <= PanelRange.day.bucket)
        #expect(domain.contains(lastSample))
        #expect(domain.upperBound.timeIntervalSince(domain.lowerBound) == PanelRange.day.seconds)
    }

    @Test func chartDomainDoesNotMoveWithinTheSameBucket() {
        let bucketStart = Date(timeIntervalSince1970: 1_800_000_000)
        let firstNow = bucketStart.addingTimeInterval(0.25)
        let secondNow = bucketStart.addingTimeInterval(1.75)
        let series = [TrendSeries(id: "cpu", name: "CPU", color: .blue,
                                 points: [ChartPoint(date: firstNow, value: 1)])]
        #expect(PanelTrendChart.xDomain(for: series, range: .live, now: firstNow)
                == PanelTrendChart.xDomain(for: series, range: .live, now: secondNow))
    }

    @Test func networkRateCardsKeepTheirSparklineInHistoricTrendRanges() throws {
        let store = MonitorStore.makeForTests(modules: [.network])
        for index in 0..<20 {
            store.seed(.network(NetworkReading(inBytesPerSecond: 8_500_000 + Double(index),
                                               outBytesPerSecond: 1_250_000 + Double(index))))
        }
        let live = try render(PanelNetworkTabContent(store: store, model: NetworkPanelModel(),
                                                     history: PanelHistory(), range: .constant(.live)))
        let hour = try render(PanelNetworkTabContent(store: store, model: NetworkPanelModel(),
                                                     history: PanelHistory(), range: .constant(.hour)))
        // The 1 h trend is empty, but the rate cards above it must still draw their live sparks.
        #expect(live.pixelsWide == hour.pixelsWide)
        #expect(live.pixelsHigh == hour.pixelsHigh)
    }

    @Test func liveSeriesMatchesTheBucketedReference() {
        let store = MonitorStore.makeForTests(modules: [.network])
        for i in 0..<600 {
            store.seed(.network(NetworkReading(inBytesPerSecond: Double(i), outBytesPerSecond: Double(i) * 2)))
        }
        let actual = PanelSeries.live(store, .netIn, bucket: 2)
        let filtered = (store.history[.netIn] ?? []).filter { $0.date >= Date().addingTimeInterval(-300) }
        let expected = PanelSeries.average(filtered, bucket: 2)
        #expect(actual == expected)
        #expect(!actual.isEmpty)
    }

    @Test func liveHistoryTailAndMaxMatchTheOrderedSeries() throws {
        let store = MonitorStore.makeForTests(modules: [.network])
        for index in 0..<30 {
            store.seed(.network(NetworkReading(inBytesPerSecond: 8_500_000 + Double(index),
                                               outBytesPerSecond: 1_250_000 + Double(index))))
        }
        let ordered = try #require(store.history[.netIn])
        #expect(store.history.suffix(.netIn, maxCount: 12) == Array(ordered.suffix(12)))
        #expect(store.history.suffix(.netIn, maxCount: 99) == ordered)
        #expect(store.history.maxValue(.netIn) == ordered.map(\.value).max())
        #expect(store.history.suffix(.cpu, maxCount: 12).isEmpty)
        #expect(store.history.maxValue(.cpu) == nil)
    }

    @Test func menuBarModelsKeepOnlyTheSamplesTheirStyleDraws() {
        let store = MonitorStore.makeForTests(modules: [.cpu, .memory, .network])
        var config = MonitorConfiguration.default
        config.modules[.cpu] = ModuleConfig(enabled: true, inMenuBar: true, style: .sparkline, interval: 1)
        config.modules[.memory] = ModuleConfig(enabled: true, inMenuBar: true, style: .columns, interval: 1)
        config.modules[.network] = ModuleConfig(enabled: true, inMenuBar: true, style: .text, interval: 1)
        config.modules[.temperature] = ModuleConfig(enabled: true, inMenuBar: true, style: .text, interval: 1)
        store.settings.configuration = config
        for i in 0..<300 {
            store.seed(.cpu(CPUReading(total: 0.5, performance: nil, efficiency: nil,
                                       perCore: [0.5], coreKinds: [], system: 0.2, user: 0.3)))
            store.seed(.memory(MemoryReading(totalBytes: 16, usedBytes: 8, appBytes: 4, wiredBytes: 2,
                                             compressedBytes: 2, swapUsedBytes: 0, pressure: .normal)))
            store.seed(.network(NetworkReading(inBytesPerSecond: Double(i), outBytesPerSecond: Double(i))))
        }
        let items = store.menuBarItems()
        let cpu = items.first { $0.module == .cpu }
        let memory = items.first { $0.module == .memory }
        let network = items.first { $0.module == .network }
        #expect(cpu?.series.count == 40)
        #expect(memory?.series.count == 12)
        #expect(network?.series.isEmpty == true)
        #expect(network?.secondarySeries == nil)
    }

    @Test func trendChartSamplingUpdateDoesNotAnimateLayout() async {
        let fixture = TrendSamplingFixture()
        let host = OffscreenWindowHost(rootView: MonitorPanelTrendSamplingProbe(fixture: fixture),
                                       width: 360, height: 180)
        host.layout()
        let initialFrame = host.contentView.frame
        let initialPosition = host.contentView.layer?.position
        #expect(host.distinctForegroundPixelCount() > 20)
        #expect(layerAnimationKeys(in: host.contentView).isEmpty)

        let expectedCount = fixture.points.count + 1
        fixture.appendSample()
        #expect(await eventually { fixture.renderedSampleCount == expectedCount })
        host.layout()

        #expect(host.contentView.frame == initialFrame)
        #expect(host.contentView.layer?.position == initialPosition)
        #expect(layerAnimationKeys(in: host.contentView).isEmpty)
    }
}

@MainActor
@Observable
private final class TrendSamplingFixture {
    var points: [ChartPoint]
    var renderedSampleCount = 0

    init() {
        let now = Date()
        points = (0..<24).map { index in
            ChartPoint(date: now.addingTimeInterval(Double(index - 23)), value: Double(index))
        }
    }

    func appendSample() {
        points.append(ChartPoint(date: Date(), value: Double(points.count)))
    }
}

private struct MonitorPanelTrendSamplingProbe: View {
    let fixture: TrendSamplingFixture

    var body: some View {
        PanelTrendChart(
            series: [TrendSeries(id: "cpu", name: "CPU", color: .blue, points: fixture.points)],
            range: .live,
            format: { String(format: "%.0f", $0) },
            minimumMax: 1,
            height: 120
        )
        .frame(width: 320)
        .onChange(of: fixture.points.count) { _, count in
            fixture.renderedSampleCount = count
        }
    }
}

@MainActor
private func render(_ view: some View, width: CGFloat = 420) throws -> NSBitmapImageRep {
    let content = ZStack {
        Color.white
        view
    }
    .frame(width: width)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 1
    let image = try #require(renderer.nsImage, "ImageRenderer produced no image")
    let tiff = try #require(image.tiffRepresentation, "ImageRenderer produced no TIFF data")
    return try #require(NSBitmapImageRep(data: tiff), "ImageRenderer produced no bitmap")
}

@MainActor
private func layerAnimationKeys(in view: NSView) -> [String] {
    guard let layer = view.layer else { return [] }
    func collect(_ layer: CALayer) -> [String] {
        var keys = layer.animationKeys() ?? []
        for sublayer in layer.sublayers ?? [] {
            keys.append(contentsOf: collect(sublayer))
        }
        return keys
    }
    return collect(layer)
}
