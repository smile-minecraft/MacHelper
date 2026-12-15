import CSystemBridge
import Foundation
import SMCKit

public struct PowerReading: Sendable, Hashable, Codable {
    // nil = not reported on this machine/OS. On macOS 27 (M4) IOReport's CPU/ANE/DRAM channels
    // stay at zero for non-root callers; CPU falls back to the SMC rails on the base M4.
    public var cpuWatts: Double?
    public var gpuWatts: Double?
    public var aneWatts: Double?
    public var dramWatts: Double?
    /// Whole-system power from the SMC (`PSTR`), when available.
    public var systemWatts: Double?
    /// Whether this Mac has the `PSTR` system rail at all, independent of this sample's value.
    /// History uses it to keep the `power` column meaning system watts on such Macs even when
    /// one reading drops out. nil (older encoded readings) means unknown.
    public var hasSystemRail: Bool?
    /// Every energy-model channel, in watts, keyed by channel name.
    public var channels: [String: Double]
}

/// Samples the IOReport "Energy Model" group. Works without root, unlike `powermetrics`.
/// Each `sample()` returns average power since the previous call.
///
/// IOReport only has that group on Apple Silicon. Intel Macs have no per-rail channel to
/// subscribe to, so there the SMC `PSTR` system rail is the one measurement and a reading
/// carries the whole-system wattage with no split.
public final class PowerSampler: @unchecked Sendable {
    /// nil when this Mac has no "Energy Model" group (Intel) or the subscription could not be
    /// created. `sample()` then reads the SMC rails only.
    private let ioReport: (subscription: IOReportSubscriptionRef, channels: CFMutableDictionary)?
    private var previous: (CFDictionary, Date)?
    /// The subscription's channel names and unit divisors, rebuilt only if the list changes.
    /// Keyed by channel name (with its unit divisor), never by position alone: a rebuilt
    /// channel list with the same count but different names must not answer from stale slots.
    private var channelMetadata: [String: Double] = [:]
    /// Channel names in the order the last delta reported them, so an order change with the
    /// same names still rebuilds the positional pairing.
    private var channelOrder: [String?] = []
    private let smc: SMC?
    private let hasSystemRail: Bool
    private let lock = NSLock()

    /// nil only when this Mac has neither IOReport's energy model nor the SMC `PSTR` rail,
    /// i.e. when there is nothing power could be measured from.
    public convenience init?(smc: SMC? = nil) {
        self.init(smc: smc, energyModel: Self.subscribeEnergyModel())
    }

    /// One source is enough: the per-rail channels on Apple Silicon, the SMC `PSTR` rail on Intel.
    /// A nil `energyModel` is the Intel case; tests use it to run that path on a Mac that does
    /// have IOReport.
    init?(smc: SMC?, energyModel: (subscription: IOReportSubscriptionRef, channels: CFMutableDictionary)?) {
        let systemRail = smc?.keyExists("PSTR") == true
        guard Self.canMeasure(ioReport: energyModel != nil, systemRail: systemRail) else { return nil }
        ioReport = energyModel
        self.smc = smc
        hasSystemRail = systemRail
        // A new subscription's channel list has not been read yet; metadata cached from a
        // previous subscription must not answer for it.
        channelMetadata = [:]
    }

    /// One source is enough: the per-rail channels on Apple Silicon, or `PSTR` on Intel.
    static func canMeasure(ioReport: Bool, systemRail: Bool) -> Bool {
        ioReport || systemRail
    }

    public func sample() -> PowerReading? {
        lock.withLock {
            Self.reading(watts: ioReportWatts(),
                         systemWatts: smc.flatMap { SMCPowerRail.watts($0, key: "PSTR") },
                         cpuFallback: ChipFamily.current.isBaseM4 ? smc.flatMap(Self.cpuRailWatts) : nil,
                         hasSystemRail: hasSystemRail)
        }
    }

    /// Turns the two sources into one reading. `watts` is nil when IOReport is unavailable
    /// (Intel) or still warming up; the SMC `PSTR` value then stands on its own, with no per-rail
    /// split. nil when nothing could be measured, so a missing sensor never becomes a row of zeros.
    static func reading(watts: [String: Double]?, systemWatts: Double?, cpuFallback: Double?,
                        hasSystemRail: Bool) -> PowerReading? {
        let channels = watts ?? [:]
        // One pass over the channels: four filtered dictionaries per round cost more than
        // the arithmetic they feed. A rail stays nil when nothing matched or every match
        // reported exactly zero (a real rail is never exactly 0 J over an interval).
        var cpuExact = 0.0, cpuSuffix = 0.0, gpuEnergy = 0.0, gpuBare = 0.0, ane = 0.0, dram = 0.0
        for (name, value) in channels where value > 0 {
            if name == "CPU Energy" {
                cpuExact += value
            } else if name.hasSuffix("CPU Energy") {
                cpuSuffix += value
            }
            if name == "GPU Energy" {
                gpuEnergy += value
            } else if name == "GPU" {
                gpuBare += value
            }
            if name.hasPrefix("ANE") { ane += value }
            if name == "DRAM" { dram += value }
        }
        func positive(_ value: Double) -> Double? { value > 0 ? value : nil }
        // macOS 27 leaves IOReport's CPU energy frozen for unprivileged readers on the base M4.
        // The SMC still reports the CPU cluster rails there: PP0b (P cores), PPbb (E cores)
        // and PP7b (CPU SRAM). `PZC0` is not used because it also rises with GPU load.
        let reading = PowerReading(
            cpuWatts: cpuFallback ?? positive(cpuExact) ?? positive(cpuSuffix),
            gpuWatts: positive(gpuEnergy) ?? positive(gpuBare),
            aneWatts: positive(ane),
            dramWatts: positive(dram),
            systemWatts: systemWatts,
            hasSystemRail: hasSystemRail,
            channels: channels
        )
        let measured = [reading.cpuWatts, reading.gpuWatts, reading.aneWatts, reading.dramWatts,
                        reading.systemWatts]
        return measured.contains { $0 != nil } ? reading : nil
    }

    /// Per-channel watts averaged over the interval since the previous call, or nil when this Mac
    /// has no energy model or the first sample has no interval to divide by yet.
    private func ioReportWatts() -> [String: Double]? {
        guard let ioReport,
              let current = IOReportCreateSamples(ioReport.subscription, ioReport.channels, nil)
        else { return nil }
        let now = Date()
        defer { previous = (current, now) }
        guard let (prev, prevTime) = previous,
              let delta = IOReportCreateSamplesDelta(prev, current, nil)
        else { return nil }
        let seconds = now.timeIntervalSince(prevTime)
        guard seconds > 0 else { return nil }

        let items = (delta as NSDictionary)["IOReportChannels"] as? [CFDictionary] ?? []
        // The subscription's channel list is fixed. Reading its name and unit label every round
        // built a String and trimmed it per channel; remember them keyed by name and rebuild
        // only when the reported names (or their order) change — a same-count list with
        // different names must never be answered positionally from stale metadata.
        let names = items.map { IOReportChannelGetChannelName($0) as String? }
        if names != channelOrder {
            var rebuilt: [String: Double] = [:]
            rebuilt.reserveCapacity(items.count)
            for (channel, name) in zip(items, names) {
                guard let name else { continue }
                let unit = (IOReportChannelGetUnitLabel(channel) as String?)?.trimmingCharacters(in: .whitespaces) ?? ""
                rebuilt[name] = Self.energyDivisor(forUnit: unit)
            }
            channelMetadata = rebuilt
            channelOrder = names
        }
        var watts: [String: Double] = [:]
        watts.reserveCapacity(items.count)
        for (channel, name) in zip(items, names) {
            guard let name, let divisor = channelMetadata[name] else { continue }
            let raw = Double(IOReportSimpleGetIntegerValue(channel, 0))
            watts[name, default: 0] += (raw / divisor) / seconds
        }
        return watts
    }

    /// Raw IOReport energy units per joule: the label says which unit the integer value uses.
    static func energyDivisor(forUnit unit: String) -> Double {
        switch unit {
        case "mJ": 1e3
        case "uJ", "µJ": 1e6
        case "nJ": 1e9
        default: 1e3
        }
    }

    private static func subscribeEnergyModel() -> (subscription: IOReportSubscriptionRef,
                                                   channels: CFMutableDictionary)? {
        guard let energy = IOReportCopyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0),
              let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, energy)
        else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = IOReportCreateSubscription(nil, mutable, &subscribed, 0, nil),
              let subscribed
        else { return nil }
        return (subscription, subscribed.takeRetainedValue())
    }

    /// CPU-only SMC rails on the base M4: `PP0b` is the P-cluster, `PPbb` the E-cluster and
    /// `PP7b` CPU SRAM. Values that are zero or unreadable are dropped, so an unsupported rail
    /// cannot turn into a real zero wattage.
    private static func cpuRailWatts(_ smc: SMC) -> Double? {
        let keys: [FourCC] = ["PP0b", "PP7b", "PPbb"]
        let values = keys.compactMap { SMCPowerRail.watts(smc, key: $0) }
        return values.isEmpty ? nil : values.reduce(0, +)
    }
}

/// Which GPU a single-reading consumer should report on a Mac with more than one accelerator.
///
/// Intel Macs with a discrete GPU expose the integrated and the discrete GPU as two IOAccelerator
/// services, and only one of them is doing the work. Picking the busiest entry keeps the number
/// and the chart aligned with what the machine is actually running on. A tie keeps the first
/// entry, which is the order IOAccelerator itself returned; an empty list has no selection.
public enum GPUSelection {
    public static func busiest(_ readings: [GPUReading]) -> GPUReading? {
        readings.max { $0.utilization < $1.utilization }
    }
}
