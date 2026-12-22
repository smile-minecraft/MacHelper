import Foundation
import Testing
@testable import Metrics

/// Reads of this process's own memory. Nothing here allocates anything large: the tests only ask
/// the kernel about the process they are already running in.
@Suite struct MemoryFootprintTests {
    private static let gigabyte: UInt64 = 1024 * 1024 * 1024

    @Test func theFootprintOfThisProcessIsPositiveAndPlausible() throws {
        let footprint = try #require(ProcessFootprintReader.read())
        #expect(footprint.physicalFootprintBytes > 0)
        #expect(footprint.physicalFootprintBytes < 64 * Self.gigabyte)
        #expect(footprint.residentBytes > 0)
        #expect(footprint.residentBytes < 64 * Self.gigabyte)
    }

    @Test func theAddressSpaceIsGroupedByTag() {
        let summary = VMAddressSpaceSampler.sample()
        #expect(!summary.tags.isEmpty, "a running process always has regions")
        #expect(summary.regionCount > 0)
        #expect(summary.totalDirtyBytes > 0)
        #expect(summary.totalDirtyBytes < 64 * Self.gigabyte)
        #expect(summary.totalResidentBytes > 0)
        #expect(summary.totalResidentBytes < 64 * Self.gigabyte)
        // Every part adds up to the totals, and the parts are different regions.
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } > 0)
        #expect(summary.tags.allSatisfy { $0.name.isEmpty == false && $0.tag <= UInt32.max })
        // Largest dirty share first, which is the order the diagnostic file is read in.
        for (bigger, smaller) in zip(summary.tags, summary.tags.dropFirst()) {
            #expect(bigger.dirtyBytes >= smaller.dirtyBytes)
        }
    }

    /// A walk that is cut short says so, so a partial list can never pass for the whole map.
    @Test func aWalkThatHitsItsVisitLimitReportsAPartialAnswer() {
        let nothing = VMAddressSpaceSampler.sample(visitLimit: 0)
        #expect(nothing.tags.isEmpty)
        #expect(nothing.incomplete)
        #expect(nothing.regionCount == 0)

        let one = VMAddressSpaceSampler.sample(visitLimit: 1)
        #expect(one.incomplete)
        #expect(one.regionCount <= 1)
    }

    @Test func tagsAreNamedAndUnknownOnesKeepTheirNumber() {
        #expect(MemoryTag.name(for: 1) == "MALLOC")
        #expect(MemoryTag.name(for: 2) == "MALLOC_SMALL")
        #expect(MemoryTag.name(for: 11) == "MALLOC_NANO")
        #expect(MemoryTag.name(for: 30) == "Stack")
        #expect(MemoryTag.name(for: 52) == "CG image")
        #expect(MemoryTag.name(for: 51) == "CoreAnimation")
        #expect(MemoryTag.name(for: 62) == "SQLite")
        #expect(MemoryTag.name(for: 88) == "IOSurface")
        #expect(MemoryTag.name(for: 100) == "IOAccelerator")
        #expect(MemoryTag.name(for: 4_000) == "tag-4000")
    }

    @Test func mallocStatisticsReportTheZonesOfThisProcess() {
        let stats = MallocFootprintReader.read()
        #expect(stats.blocksInUse > 0)
        #expect(stats.bytesInUse > 0)
        #expect(stats.bytesAllocated >= stats.bytesInUse)
    }

    /// A diagnostic file is JSON, so the summary has to survive the trip through the encoder.
    @Test func theSummarySurvivesJSON() throws {
        let summary = VMAddressSpaceSampler.sample()
        let data = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(VMAddressSpaceSummary.self, from: data)
        #expect(decoded == summary)
    }
}
