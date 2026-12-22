import Foundation
import Testing
@testable import Metrics

/// The curves the detector was decided on. Every case feeds real numbers minute by minute, the
/// way the watch does, so nothing here waits for real time and nothing allocates real memory.
@Suite struct MemoryGrowthDetectorTests {
    private static let megabyte: UInt64 = 1024 * 1024

    /// Feeds one sample per minute and collects the reasons the detector fired.
    private func run(_ detector: inout MemoryGrowthDetector, minutes: Int, startingAt start: Double,
                     footprint: (Int) -> UInt64) -> [(minute: Int, trigger: MemoryGrowthTrigger)] {
        var fired: [(minute: Int, trigger: MemoryGrowthTrigger)] = []
        for minute in 0..<minutes {
            let uptime = start + Double(minute) * 60
            if let trigger = detector.record(uptimeSeconds: uptime, footprintBytes: footprint(minute)) {
                fired.append((minute, trigger))
            }
        }
        return fired
    }

    /// What the app did on 2026-12-17: 481 MB at launch, then about 7.6 MB a minute until it
    /// reached 10.2 GB. The file has to be written inside the first hour, long before then.
    @Test func theDecemberRunIsRecordedWithinAnHour() throws {
        var detector = MemoryGrowthDetector()
        let fired = run(&detector, minutes: 60, startingAt: 1_000) { minute in
            481 * Self.megabyte + UInt64(Double(minute) * 7.6 * Double(Self.megabyte))
        }
        let first = try #require(fired.first)
        #expect(first.trigger == .sustainedGrowth)
        #expect(first.minute <= 60, "recorded at minute \(first.minute)")
    }

    /// A normal long session: the footprint wanders between 200 and 350 MB for hours. Nothing
    /// about that is a leak, so no file may be written.
    @Test func anOrdinarySessionWanderingInTheLowHundredsStaysQuiet() {
        var detector = MemoryGrowthDetector()
        let fired = run(&detector, minutes: 6 * 60, startingAt: 1_000) { minute in
            // A slow sawtooth that reaches both ends of the range twice an hour.
            let phase = Double(minute % 30) / 30
            let wave = 200 + 150 * (phase < 0.5 ? phase * 2 : (1 - phase) * 2)
            return UInt64(wave * Double(Self.megabyte))
        }
        #expect(fired.isEmpty)
    }

    /// Opening one big page jumps the footprint by 300 MB and then it stays there. A single step
    /// is not growth, so the detector must not write a file for it.
    @Test func oneJumpFollowedByAPlateauStaysQuiet() {
        var detector = MemoryGrowthDetector()
        let fired = run(&detector, minutes: 3 * 60, startingAt: 1_000) { minute in
            (minute < 30 ? 200 : 500) * Self.megabyte
        }
        #expect(fired.isEmpty)
    }

    /// The high-water mark is recorded when it is first crossed, and then once per doubling. A
    /// doubling is recorded even inside the two-hour quiet period, because a run that keeps
    /// doubling is the one worth reading about.
    @Test func highWaterIsRecordedOnCrossingAndOnEveryDoubling() {
        var detector = MemoryGrowthDetector()
        let footprints: [UInt64] = [
            1_200 * Self.megabyte,  // under the mark
            1_600 * Self.megabyte,  // over it: record
            1_700 * Self.megabyte,  // still the same mark
            3_200 * Self.megabyte,  // doubled: record again
            3_300 * Self.megabyte,
            6_400 * Self.megabyte,  // doubled again: record again
        ]
        var triggers: [MemoryGrowthTrigger] = []
        for (index, footprint) in footprints.enumerated() {
            let trigger = detector.record(uptimeSeconds: 500 + Double(index) * 60, footprintBytes: footprint)
            if let trigger { triggers.append(trigger) }
        }
        #expect(triggers == [.highWater, .highWater, .highWater])
    }

    /// Growth files are at least two hours apart even while the footprint keeps climbing.
    @Test func growthRecordsAreAtLeastTwoHoursApart() {
        var detector = MemoryGrowthDetector()
        let fired = run(&detector, minutes: 5 * 60, startingAt: 1_000) { minute in
            400 * Self.megabyte + UInt64(Double(minute) * 5 * Double(Self.megabyte))
        }
        let minutes = fired.filter { $0.trigger == .sustainedGrowth }.map(\.minute)
        #expect(minutes.count >= 2, "a five-hour climb must be recorded more than once")
        for (earlier, later) in zip(minutes, minutes.dropFirst()) {
            #expect(later - earlier >= 120, "gap of \(later - earlier) minutes")
        }
    }

    /// One run writes at most six files, however long it runs.
    @Test func oneRunWritesAtMostSixFiles() {
        var detector = MemoryGrowthDetector()
        _ = run(&detector, minutes: 48 * 60, startingAt: 1_000) { minute in
            400 * Self.megabyte + UInt64(Double(minute) * 5 * Double(Self.megabyte))
        }
        #expect(detector.recordCount == 6)
    }

    /// A gap longer than five minutes — the Mac slept, or the app was suspended — throws the
    /// window away: the samples on the other side of the gap are not a curve with these.
    @Test func aLongGapResetsTheGrowthWindow() {
        var detector = MemoryGrowthDetector()
        _ = run(&detector, minutes: 20, startingAt: 1_000) { _ in 300 * Self.megabyte }
        #expect(detector.samples.count == 20)
        // Ten minutes later, on the far side of the gap.
        detector.record(uptimeSeconds: 1_000 + 19 * 60 + 600, footprintBytes: 300 * Self.megabyte)
        #expect(detector.samples.count == 1)
    }

    /// Without the reset a sleep would turn two flat plateaus into one 250 MB "climb" across the
    /// hole; with it, nothing is recorded.
    @Test func twoPlateausAcrossAGapNeverLookLikeGrowth() {
        var detector = MemoryGrowthDetector()
        var fired = run(&detector, minutes: 25, startingAt: 1_000) { _ in 200 * Self.megabyte }
        let resumed: Double = 1_000 + 24 * 60 + 600
        fired += run(&detector, minutes: 25, startingAt: resumed) { _ in 450 * Self.megabyte }
        #expect(fired.isEmpty)
    }

    /// A reading older than the one before it cannot describe the future of the curve.
    @Test func aSampleOlderThanTheLastOneIsIgnored() {
        var detector = MemoryGrowthDetector()
        detector.record(uptimeSeconds: 1_000, footprintBytes: 300 * Self.megabyte)
        detector.record(uptimeSeconds: 900, footprintBytes: 900 * Self.megabyte)
        #expect(detector.samples.count == 1)
        #expect(detector.samples.first?.uptimeSeconds == 1_000)
    }

    /// The sample list is bounded, so a run that lasts for weeks cannot grow the detector itself.
    @Test func theRetainedSamplesAreCapped() {
        var detector = MemoryGrowthDetector()
        for minute in 0..<(detector.configuration.maximumRetainedSamples * 3) {
            detector.record(uptimeSeconds: Double(minute) * 60, footprintBytes: 300 * Self.megabyte)
        }
        #expect(detector.samples.count == detector.configuration.maximumRetainedSamples)
        #expect(detector.samples.last?.uptimeSeconds == Double(detector.configuration.maximumRetainedSamples * 3 - 1) * 60)
    }

    /// One spike inside a part of the window must not decide what that part says.
    @Test func aSingleSpikeDoesNotMoveASegmentMedian() {
        let samples = [100, 100, 100, 100, 9_000].enumerated().map { index, value in
            MemorySample(uptimeSeconds: Double(index), footprintBytes: UInt64(value))
        }
        let medians = MemoryGrowthDetector.segmentMedians(of: samples, segments: 1)
        #expect(medians == [100])
    }
}
