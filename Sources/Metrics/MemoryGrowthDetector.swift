import Darwin
import Foundation

/// One reading of this process's footprint, on the monotonic clock the growth window uses.
public struct MemorySample: Sendable, Hashable, Codable {
    /// Seconds since boot, not counting sleep (`MemoryClock.uptimeSeconds()`).
    public var uptimeSeconds: Double
    public var footprintBytes: UInt64

    public init(uptimeSeconds: Double, footprintBytes: UInt64) {
        self.uptimeSeconds = uptimeSeconds
        self.footprintBytes = footprintBytes
    }
}

/// Monotonic seconds that stop while the Mac sleeps.
///
/// `mach_absolute_time` does not advance in sleep, which is what a growth window needs: hours the
/// app spent suspended must not stretch into hours of "growth", and a sleep-wake pair must not
/// look like a cliff in either direction.
public enum MemoryClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public static func uptimeSeconds() -> Double {
        let ticks = mach_absolute_time()
        let base = timebase
        let denominator = base.denom == 0 ? 1 : base.denom
        return Double(ticks) * Double(base.numer) / Double(denominator) / 1_000_000_000
    }
}

/// Why a diagnostic file is being written.
public enum MemoryGrowthTrigger: String, Sendable, Hashable, Codable {
    /// The footprint grew steadily over the whole window.
    case sustainedGrowth
    /// The footprint crossed the high-water mark, or doubled past the last high water.
    case highWater
}

/// Thresholds of the detector. The values are the ones the feature was decided with, and every
/// one of them can be replaced so a test can exercise a curve without waiting for real minutes.
public struct MemoryGrowthConfiguration: Sendable, Hashable {
    /// How far back the growth window reaches.
    public var windowSeconds: Double = 45 * 60
    /// Growth across the window that is worth a file.
    public var minimumGrowthBytes: UInt64 = 200 * 1024 * 1024
    /// Samples the window needs before its shape means anything.
    public var minimumSamplesInWindow: Int = 20
    /// How many parts the window is split into to tell steady growth from a single step.
    public var segments: Int = 4
    /// The high-water mark, 1.5 GB.
    public var highWaterBytes: UInt64 = 1_500_000_000
    /// Least time between two files that are not high-water doublings.
    public var minimumRecordIntervalSeconds: Double = 2 * 60 * 60
    /// Files one run of the app may write.
    public var maximumRecordsPerRun: Int = 6
    /// Samples kept for the diagnostic file and for the window.
    public var maximumRetainedSamples: Int = 720
    /// A gap this long between samples means the app was suspended or asleep; the window restarts.
    public var maximumSampleGapSeconds: Double = 5 * 60

    public init() {}
}

/// Decides when the footprint is worth a diagnostic file. Pure logic: it is handed a clock reading
/// and a byte count, keeps the samples, and answers with a reason or nothing.
///
/// Two shapes are recorded. Steady growth over the last 45 minutes — the 2026-12-17 run that went
/// from 481 MB to 10.2 GB at about 7.6 MB a minute — and a high water mark, which is recorded when
/// it is first crossed and then once per doubling. Everything else, including a single jump that
/// then stays flat, is left alone: a file the user never has a reason to read is noise.
public struct MemoryGrowthDetector: Sendable {
    public let configuration: MemoryGrowthConfiguration

    /// The samples kept so far, oldest first.
    public private(set) var samples: [MemorySample] = []
    public private(set) var lastRecordUptime: Double?
    public private(set) var lastHighWaterBytes: UInt64?
    public private(set) var recordCount = 0

    public init(configuration: MemoryGrowthConfiguration = MemoryGrowthConfiguration()) {
        self.configuration = configuration
    }

    /// Adds one reading and returns the reason to write a file, or nil to stay quiet.
    @discardableResult
    public mutating func record(uptimeSeconds: Double, footprintBytes: UInt64) -> MemoryGrowthTrigger? {
        // A clock that went backwards says nothing about growth. The sample is still dropped
        // rather than kept, so the window never holds a reading newer than the one before it.
        if let last = samples.last, uptimeSeconds < last.uptimeSeconds { return nil }

        if let last = samples.last, uptimeSeconds - last.uptimeSeconds > configuration.maximumSampleGapSeconds {
            // The app was asleep or suspended. What happened across the gap is not a curve, so
            // the window starts again here instead of drawing a line over the hole.
            samples.removeAll(keepingCapacity: true)
        }

        samples.append(MemorySample(uptimeSeconds: uptimeSeconds, footprintBytes: footprintBytes))
        if samples.count > configuration.maximumRetainedSamples {
            samples.removeFirst(samples.count - configuration.maximumRetainedSamples)
        }

        guard recordCount < configuration.maximumRecordsPerRun else { return nil }

        // High water first: a doubling is recorded even inside the two-hour quiet period, because
        // a footprint that keeps doubling is the run worth reading about.
        if footprintBytes >= configuration.highWaterBytes, isHighWaterDoubling(footprintBytes) {
            lastHighWaterBytes = footprintBytes
            return fire(.highWater, at: uptimeSeconds)
        }

        if let lastRecordUptime,
           uptimeSeconds - lastRecordUptime < configuration.minimumRecordIntervalSeconds {
            return nil
        }

        return isSustainedGrowth() ? fire(.sustainedGrowth, at: uptimeSeconds) : nil
    }

    /// True when `footprintBytes` has doubled past the last recorded high water, or is the first
    /// reading over the mark.
    private func isHighWaterDoubling(_ footprintBytes: UInt64) -> Bool {
        guard let lastHighWaterBytes else { return true }
        // Written this way so a huge last reading can never overflow the comparison.
        return lastHighWaterBytes > 0 && footprintBytes >= lastHighWaterBytes && footprintBytes / 2 >= lastHighWaterBytes
    }

    private mutating func fire(_ trigger: MemoryGrowthTrigger, at uptimeSeconds: Double) -> MemoryGrowthTrigger {
        lastRecordUptime = uptimeSeconds
        recordCount += 1
        return trigger
    }

    /// Steady growth means every part of the window sits higher than the part before it, and the
    /// window as a whole gained the configured amount. A step that stays flat fails the first
    /// test, an oscillation around one level fails both.
    private func isSustainedGrowth() -> Bool {
        guard let latest = samples.last else { return false }
        let windowStart = latest.uptimeSeconds - configuration.windowSeconds
        let window = samples.filter { $0.uptimeSeconds >= windowStart }
        let segmentCount = configuration.segments
        guard segmentCount >= 2, window.count >= configuration.minimumSamplesInWindow,
              window.count >= segmentCount * 2 else { return false }
        guard let first = window.first, let last = window.last,
              last.footprintBytes >= first.footprintBytes,
              last.footprintBytes - first.footprintBytes >= configuration.minimumGrowthBytes else { return false }
        let medians = Self.segmentMedians(of: window, segments: segmentCount)
        return zip(medians, medians.dropFirst()).allSatisfy { pair in pair.0 < pair.1 }
    }

    /// Splits the samples into equal time-ordered parts and returns the median footprint of each.
    /// The median, not the mean: one spike inside a part must not change what that part says.
    static func segmentMedians(of samples: [MemorySample], segments: Int) -> [UInt64] {
        let count = samples.count
        guard segments > 0, count >= segments else { return [] }
        var medians: [UInt64] = []
        medians.reserveCapacity(segments)
        for index in 0..<segments {
            let lower = index * count / segments
            let upper = (index + 1) * count / segments
            guard upper > lower else { return [] }
            let values = samples[lower..<upper].map(\.footprintBytes).sorted()
            medians.append(values[values.count / 2])
        }
        return medians
    }
}
