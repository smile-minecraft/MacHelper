import AppKit
import Foundation
import Metrics
import QuartzCore
import SwiftUI
import Testing
@testable import MacHelper
@testable import Metrics
@testable import Storage

/// Animation contracts for the menu bar panel. The assertions use the explicit `reduced:` seams
/// because the real Reduce Motion switch is a machine setting and cannot be changed in a test.
@Suite("MonitorPanelMotion contracts")
@MainActor
struct MonitorPanelMotionContractTests {
    @Test func pageSwitchUsesMotionMarkersInBothAccessibilityModes() {
        #expect(MonitorPanelMotion.pageSwitch(reduced: false) == Motion.pageSwitch(reduced: false))
        #expect(MonitorPanelMotion.pageSwitch(reduced: true) == Motion.pageSwitch(reduced: true))
        #expect(MonitorPanelMotion.pageTransitionKind(reduced: false) == .pageIn(10))
        #expect(MonitorPanelMotion.pageTransitionKind(reduced: true) == .opacityOnly)
    }

    @Test func reduceMotionRemovesDisplacementButKeepsFades() {
        #expect(MonitorPanelMotion.press(reduced: false) != nil)
        #expect(MonitorPanelMotion.press(reduced: true) == nil)
        #expect(MonitorPanelMotion.hover == Motion.hover)
        #expect(MonitorPanelMotion.meter(0.5, animates: true, reduced: true, isPixel: false) == nil)
        #expect(MonitorPanelMotion.meter(0.5, animates: true, reduced: false, isPixel: true) == nil)
        #expect(MonitorPanelMotion.meter(0.5, animates: false, reduced: false, isPixel: false) == nil)
        #expect(MonitorPanelMotion.meter(0.5, animates: true, reduced: false, isPixel: false) != nil)
    }

    @Test func samplingUpdatesNeverInstallAnImplicitAnimation() {
        #expect(MonitorPanelMotion.samplingUpdate == nil)
    }

    @Test func chartDomainStaysNearNowWhenSamplingStops() {
        let now = Date(timeIntervalSince1970: 1_800_000_123.4)
        let lastSample = now.addingTimeInterval(-600)
        let series = [TrendSeries(id: "cpu", name: "CPU", color: .blue,
                                 points: [ChartPoint(date: lastSample, value: 1)])]
        let domain = PanelTrendChart.xDomain(for: series, range: .live, now: now)
        let distanceFromNow = now.timeIntervalSince(domain.upperBound)
        #expect(distanceFromNow >= 0)
        #expect(distanceFromNow <= PanelRange.live.bucket)
        #expect(domain.upperBound.timeIntervalSince(domain.lowerBound) == PanelRange.live.seconds)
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

    @Test func samplingStateChangeDoesNotAnimateOrMoveItsFrame() async {
        let fixture = SamplingFixture()
        let host = OffscreenWindowHost(rootView: MonitorPanelMotionSamplingProbe(fixture: fixture), width: 180, height: 44)
        let frame = host.contentView.frame
        #expect(host.distinctForegroundPixelCount() > 20)
        fixture.value += 1
        host.layout()
        #expect(host.contentView.frame == frame)
        #expect(host.contentView.layer?.animationKeys()?.isEmpty ?? true)
        #expect(await eventually { fixture.value == 1 })
    }
}

@MainActor
@Observable
private final class SamplingFixture {
    var value = 0
}

private struct MonitorPanelMotionSamplingProbe: View {
    let fixture: SamplingFixture

    var body: some View {
        Text(verbatim: "Sample \(fixture.value)")
            .font(.system(size: 12))
            .frame(width: 160, height: 30)
            .animation(MonitorPanelMotion.samplingUpdate, value: fixture.value)
    }
}
