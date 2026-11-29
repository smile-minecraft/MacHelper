import Foundation
import Testing
@testable import Metrics

/// The minute history keeps one meaning per column for both writers, so the power mapping has to
/// carry the split from the same reading as the total.
@Suite struct MonitorHistorySampleTests {
    private func reading(cpu: Double?, gpu: Double?, system: Double?, hasSystemRail: Bool) -> PowerReading {
        PowerReading(cpuWatts: cpu, gpuWatts: gpu, aneWatts: nil, dramWatts: nil,
                     systemWatts: system, hasSystemRail: hasSystemRail, channels: [:])
    }

    @Test func powerStoresTheTotalAndTheSplitFromOneReading() {
        let values = MonitorHistorySample.power(reading(cpu: 8, gpu: 2, system: 30, hasSystemRail: true))
        #expect(values["power"] == 30)
        #expect(values["cpuPower"] == 8)
        #expect(values["gpuPower"] == 2)
    }

    @Test func powerWithoutSystemRailKeepsTheGPUAsTheMainColumn() {
        let values = MonitorHistorySample.power(reading(cpu: 8, gpu: 2, system: nil, hasSystemRail: false))
        #expect(values["power"] == 2)
        #expect(values["cpuPower"] == 8)
        #expect(values["gpuPower"] == 2)
    }

    @Test func aDroppedSystemRailLeavesTheTotalOutWithoutInventingOne() {
        let values = MonitorHistorySample.power(reading(cpu: 8, gpu: 2, system: nil, hasSystemRail: true))
        #expect(values["power"] == nil)
        #expect(values["cpuPower"] == 8)
        #expect(values["gpuPower"] == 2)
    }

    @Test func aReadingWithoutRailsStoresNothing() {
        let values = MonitorHistorySample.power(reading(cpu: nil, gpu: nil, system: nil, hasSystemRail: true))
        #expect(values.isEmpty)
    }
}
