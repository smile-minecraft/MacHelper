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

    // MARK: - Walks driven by a stand-in kernel

    /// The macOS 15 loop: inside a submap a call made at depth 0 hands back the submap container
    /// and pulls the address back to where that submap starts. A walk that resets its own depth
    /// descends into the same submap again and again, counting the same entries until it hits the
    /// visit limit.
    @Test func everyRegionInsideASubmapIsVisitedOnce() {
        let kernel = FakeKernel(roots: [
            .region(0x1000, size: 0x1000, tag: 1, dirtied: 1, swapped: 2, resident: 3),
            .submap(0x2000, size: 0x3000, children: [
                .region(0x2000, size: 0x1000, tag: 1, dirtied: 4, swapped: 5, resident: 6),
                .region(0x3000, size: 0x1000, tag: 2, dirtied: 7, swapped: 8, resident: 9),
                .region(0x4000, size: 0x1000, tag: 1, dirtied: 10, swapped: 11, resident: 12),
            ]),
            .region(0x5000, size: 0x1000, tag: 2, dirtied: 13, swapped: 14, resident: 15),
        ])

        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, depth in
            calls += 1
            return kernel.step(&address, &depth)
        }

        #expect(!summary.incomplete)
        // Two outer regions, the submap container and its three entries, then one call that walks
        // off the end of the map. The walk never comes back for a second helping.
        #expect(summary.regionCount == 6)
        #expect(calls == 7)
        // The container is a visit, not a region: five entries carry pages.
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } == 5)

        let malloc = summary.tags.first { $0.tag == 1 }
        #expect(malloc?.regionCount == 3)
        #expect(malloc?.dirtyBytes == 15 * 4096)
        #expect(malloc?.swappedBytes == 18 * 4096)
        #expect(malloc?.residentBytes == 21 * 4096)

        let other = summary.tags.first { $0.tag == 2 }
        #expect(other?.regionCount == 2)
        #expect(other?.dirtyBytes == 20 * 4096)
        #expect(other?.swappedBytes == 22 * 4096)
        #expect(other?.residentBytes == 24 * 4096)
    }

    /// Two levels of nesting: the entries of the inner submap are counted once each, and the walk
    /// climbs back out through the outer one on its way to the last region.
    @Test func nestedSubmapsAreWalkedInAndOutOfWithoutCountingTwice() {
        let kernel = FakeKernel(roots: [
            .region(0x1000, size: 0x1000, tag: 1, dirtied: 1),
            .submap(0x2000, size: 0x4000, children: [
                .region(0x2000, size: 0x1000, tag: 1, dirtied: 2),
                .submap(0x3000, size: 0x2000, children: [
                    .region(0x3000, size: 0x1000, tag: 2, dirtied: 3),
                    .region(0x4000, size: 0x1000, tag: 2, dirtied: 4),
                ]),
                .region(0x5000, size: 0x1000, tag: 1, dirtied: 5),
            ]),
            .region(0x6000, size: 0x1000, tag: 2, dirtied: 6),
        ])

        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, depth in
            calls += 1
            return kernel.step(&address, &depth)
        }

        #expect(!summary.incomplete)
        #expect(summary.regionCount == 8, "six regions and two containers")
        #expect(calls == 9)
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } == 6)
        #expect(summary.tags.first { $0.tag == 1 }?.dirtyBytes == 8 * 4096)
        #expect(summary.tags.first { $0.tag == 2 }?.dirtyBytes == 13 * 4096)
    }

    /// A map nested deeper than the cap: the container that is too deep is skipped from end to
    /// end, the walk still reaches the regions after it, and the summary admits it is partial.
    @Test func aMapNestedPastTheDepthCapIsSkippedAndReportedAsPartial() {
        let kernel = FakeKernel(
            roots: MemoryFootprintTests.submaps(nestedLevels: Int(VMAddressSpaceSampler.maximumDepth) + 1))
        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, depth in
            calls += 1
            return kernel.step(&address, &depth)
        }

        #expect(summary.incomplete)
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } == 1)
        #expect(summary.tags.first?.tag == 2, "the region after the container is still reached")
        #expect(calls < 32, "a capped walk must not grind through the map one address at a time")
    }

    /// A submap nested exactly as deep as the cap allows is still walked to its end.
    @Test func aMapNestedExactlyToTheDepthCapIsWalkedInFull() {
        let kernel = FakeKernel(
            roots: MemoryFootprintTests.submaps(nestedLevels: Int(VMAddressSpaceSampler.maximumDepth)))
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, depth in
            kernel.step(&address, &depth)
        }

        #expect(!summary.incomplete)
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } == 2)
    }

    /// A region that reports no length would leave the address where it is; the walk stops after
    /// counting it once rather than asking for the same region forever.
    @Test func aRegionWithNoLengthEndsTheWalk() {
        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, _ in
            calls += 1
            address = 0x1000
            return .region(VMAddressSpaceSampler.RegionInfo(isSubmap: false, size: 0, tag: 1, pagesDirtied: 1,
                                                            pagesSwappedOut: 0, pagesResident: 1))
        }

        #expect(calls == 1)
        #expect(summary.incomplete)
        #expect(summary.regionCount == 1)
        #expect(summary.tags.first?.regionCount == 1)
    }

    /// The last region of the map ends at the top of the address space, where `address + size`
    /// overflows. That is the end of the map, not a reason to trap or to loop.
    @Test func aRegionThatRunsPastTheTopOfTheAddressSpaceEndsTheWalk() {
        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, _ in
            calls += 1
            address = 0xFFFF_FFFF_FFFF_F000
            return .region(VMAddressSpaceSampler.RegionInfo(isSubmap: false, size: 0x2000, tag: 1, pagesDirtied: 1,
                                                            pagesSwappedOut: 0, pagesResident: 1))
        }

        #expect(calls == 1)
        #expect(summary.regionCount == 1)
        #expect(!summary.incomplete)
    }

    /// A reply that lands on an address the walk has already passed would count the same regions a
    /// second time, so the walk stops and says its totals are partial.
    @Test func aReplyThatWalksBackwardsEndsTheWalkInsteadOfCountingTwice() {
        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { address, _ in
            calls += 1
            address = 0x1000
            return .region(VMAddressSpaceSampler.RegionInfo(isSubmap: false, size: 0x1000, tag: 1, pagesDirtied: 1,
                                                            pagesSwappedOut: 0, pagesResident: 1))
        }

        #expect(calls == 2, "the second reply is the one that lands back on the same address")
        #expect(summary.incomplete)
        #expect(summary.tags.reduce(0) { $0 + $1.regionCount } == 1)
    }

    /// The kernel refusing a call is the one way a walk stops without knowing it reached the end.
    @Test func aRefusedCallStopsTheWalkAndSaysSo() {
        var calls = 0
        let summary = VMAddressSpaceSampler.sample(pageSize: 4096) { _, _ in
            calls += 1
            return .failure
        }

        #expect(calls == 1)
        #expect(summary.incomplete)
        #expect(summary.regionCount == 0)
        #expect(summary.tags.isEmpty)
    }

    /// A submap nested `levels` times over one span, holding a single region, followed by the
    /// region that comes after the outermost container.
    private static func submaps(nestedLevels levels: Int, base: mach_vm_address_t = 0x1_0000,
                                span: mach_vm_size_t = 0x1000) -> [FakeEntry] {
        var entries: [FakeEntry] = [.region(base, size: span, tag: 1, dirtied: 1)]
        for _ in 0..<levels {
            entries = [.submap(base, size: span, children: entries)]
        }
        return entries + [.region(base + span, size: span, tag: 2, dirtied: 2)]
    }
}

// MARK: - Stand-in kernel

/// One entry of a map the stand-in kernel answers from: either a region or a submap container
/// with entries of its own.
private struct FakeEntry {
    enum Kind {
        case region(tag: UInt32, pagesDirtied: UInt64, pagesSwappedOut: UInt64, pagesResident: UInt64)
        case submap(children: [FakeEntry])
    }

    var address: mach_vm_address_t
    var size: mach_vm_size_t
    var kind: Kind

    var end: mach_vm_address_t { address + size }

    static func region(_ address: mach_vm_address_t, size: mach_vm_size_t, tag: UInt32,
                       dirtied: UInt64 = 0, swapped: UInt64 = 0, resident: UInt64 = 0) -> FakeEntry {
        FakeEntry(address: address, size: size,
                  kind: .region(tag: tag, pagesDirtied: dirtied, pagesSwappedOut: swapped, pagesResident: resident))
    }

    static func submap(_ address: mach_vm_address_t, size: mach_vm_size_t, children: [FakeEntry]) -> FakeEntry {
        FakeEntry(address: address, size: size, kind: .submap(children: children))
    }
}

/// A stand-in for `mach_vm_region_recurse`, keeping the parts of its contract the walk depends on:
/// - `depth` is kernel state, not caller state. A call at depth 0 for an address that sits inside
///   a submap answers with the submap container and pulls `address` back to the start of that
///   submap, which is what macOS 15 does.
/// - Once `address` passes the end of a submap the kernel climbs back out by itself, lowering
///   `depth` on the caller's behalf.
/// - A region is only ever reported at the level it sits at; the container above it is reported
///   instead while the walk is still above that level.
private struct FakeKernel {
    var roots: [FakeEntry]

    func step(_ address: inout mach_vm_address_t, _ depth: inout natural_t) -> VMAddressSpaceSampler.StepResult {
        // Follow the nesting down as far as `depth` asks and `address` allows: an address that is
        // no longer inside the submap at this level means the caller is being taken back out.
        var levels: [(entries: [FakeEntry], containerEnd: mach_vm_address_t)] = [(roots, .max)]
        while natural_t(levels.count - 1) < depth {
            let entries = levels[levels.count - 1].entries
            guard let container = entries.first(where: { $0.address <= address && address < $0.end }),
                  case .submap(let children) = container.kind
            else { break }
            levels.append((children, container.end))
        }
        depth = natural_t(levels.count - 1)

        while true {
            let level = levels[levels.count - 1]
            if let entry = level.entries.first(where: { $0.end > address }) {
                address = entry.address
                switch entry.kind {
                case .region(let tag, let dirtied, let swapped, let resident):
                    return .region(VMAddressSpaceSampler.RegionInfo(
                        isSubmap: false, size: entry.size, tag: tag,
                        pagesDirtied: dirtied, pagesSwappedOut: swapped, pagesResident: resident))
                case .submap:
                    return .region(VMAddressSpaceSampler.RegionInfo(
                        isSubmap: true, size: entry.size, tag: 0,
                        pagesDirtied: 0, pagesSwappedOut: 0, pagesResident: 0))
                }
            }
            // Nothing left at this level: the kernel climbs out and carries on from the end of the
            // submap it just finished.
            guard levels.count > 1 else { return .endOfMap }
            levels.removeLast()
            depth = natural_t(levels.count - 1)
            address = max(address, level.containerEnd)
        }
    }
}
