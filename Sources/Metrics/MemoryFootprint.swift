import Darwin
import Foundation
import SMCKit

/// This process's own memory footprint: the number the system weighs when it decides an app is
/// over its limit, and the one Activity Monitor's "Memory" column shows.
public struct ProcessFootprint: Sendable, Hashable, Codable {
    /// `phys_footprint` from `task_info(TASK_VM_INFO)`.
    public var physicalFootprintBytes: UInt64
    /// Resident pages of this task.
    public var residentBytes: UInt64
    /// Compressed pages of this task.
    public var compressedBytes: UInt64

    public init(physicalFootprintBytes: UInt64, residentBytes: UInt64, compressedBytes: UInt64) {
        self.physicalFootprintBytes = physicalFootprintBytes
        self.residentBytes = residentBytes
        self.compressedBytes = compressedBytes
    }
}

public enum ProcessFootprintReader {
    /// One `task_info` call on the caller's own task: no privilege, no allocation beyond the
    /// stack, cheap enough to run on the main thread once a minute.
    ///
    /// Returns nil only when the kernel refuses the call, which never happens for a task asking
    /// about itself; a caller then simply skips that round instead of recording a zero.
    public static func read() -> ProcessFootprint? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return ProcessFootprint(
            physicalFootprintBytes: UInt64(info.phys_footprint),
            residentBytes: UInt64(info.resident_size),
            compressedBytes: UInt64(info.compressed)
        )
    }
}

/// What one VM tag accounts for in this process's address space.
public struct VMTagTotal: Sendable, Hashable, Codable {
    /// The `user_tag` the map entry carries, i.e. a `VM_MEMORY_*` value.
    public var tag: UInt32
    /// A readable name for `tag`, or `tag-<number>` when the tag is not one macOS defines.
    public var name: String
    /// Pages the kernel counts as dirtied for this tag.
    public var dirtyBytes: UInt64
    /// Pages of this tag that were pushed to swap.
    public var swappedBytes: UInt64
    /// Pages of this tag that are resident in physical memory.
    public var residentBytes: UInt64
    /// How many map entries carried this tag.
    public var regionCount: Int

    public init(tag: UInt32, name: String, dirtyBytes: UInt64, swappedBytes: UInt64, residentBytes: UInt64,
                regionCount: Int) {
        self.tag = tag
        self.name = name
        self.dirtyBytes = dirtyBytes
        self.swappedBytes = swappedBytes
        self.residentBytes = residentBytes
        self.regionCount = regionCount
    }
}

/// One walk over this process's address space, grouped by VM tag.
public struct VMAddressSpaceSummary: Sendable, Hashable, Codable {
    /// Largest dirty share first.
    public var tags: [VMTagTotal]
    /// Every map entry the walk visited, submap containers included.
    public var regionCount: Int
    /// True when the walk stopped before the end of the map: it reached the visit limit, the
    /// nesting limit, or the kernel refused a region. The totals are then partial, not wrong.
    public var incomplete: Bool

    public init(tags: [VMTagTotal], regionCount: Int, incomplete: Bool) {
        self.tags = tags
        self.regionCount = regionCount
        self.incomplete = incomplete
    }

    public var totalDirtyBytes: UInt64 { tags.reduce(0) { $0 + $1.dirtyBytes } }
    public var totalResidentBytes: UInt64 { tags.reduce(0) { $0 + $1.residentBytes } }
    public var totalSwappedBytes: UInt64 { tags.reduce(0) { $0 + $1.swappedBytes } }
}

/// Names for the `VM_MEMORY_*` tags of <mach/vm_statistics.h>.
public enum MemoryTag {
    /// The readable name for `tag`. Tags the system does not define keep their number so a new
    /// one shows up in a diagnostic file instead of being folded into a catch-all.
    public static func name(for tag: UInt32) -> String {
        names[tag] ?? "tag-\(tag)"
    }

    /// The tags worth recognising by name, with the header spelling for the rest of the list. A
    /// few of the framework tags are spelled the way their framework is, because the header name
    /// (`LAYERKIT`) is not what anyone reading the file would search for.
    static let names: [UInt32: String] = [
        1: "MALLOC",
        2: "MALLOC_SMALL",
        3: "MALLOC_LARGE",
        4: "MALLOC_HUGE",
        5: "SBRK",
        6: "REALLOC",
        7: "MALLOC_TINY",
        8: "MALLOC_LARGE_REUSABLE",
        9: "MALLOC_LARGE_REUSED",
        10: "ANALYSIS_TOOL",
        11: "MALLOC_NANO",
        12: "MALLOC_MEDIUM",
        13: "MALLOC_PROB_GUARD",
        20: "MACH_MSG",
        21: "IOKIT",
        22: "VM_RECLAIM",
        30: "Stack",
        31: "GUARD",
        32: "SHARED_PMAP",
        33: "DYLIB",
        34: "OBJC_DISPATCHERS",
        35: "UNSHARED_PMAP",
        36: "LIBCHANNEL",
        40: "APPKIT",
        41: "FOUNDATION",
        42: "CoreGraphics",
        43: "CORESERVICES",
        44: "JAVA",
        45: "CoreData",
        46: "COREDATA_OBJECTIDS",
        50: "ATS",
        51: "CoreAnimation",
        52: "CG image",
        53: "TCMALLOC",
        54: "COREGRAPHICS_DATA",
        55: "COREGRAPHICS_SHARED",
        56: "COREGRAPHICS_FRAMEBUFFERS",
        57: "COREGRAPHICS_BACKINGSTORES",
        58: "COREGRAPHICS_XALLOC",
        60: "DYLD",
        61: "DYLD_MALLOC",
        62: "SQLite",
        63: "JavaScriptCore",
        64: "JAVASCRIPT_JIT_EXECUTABLE_ALLOCATOR",
        65: "JAVASCRIPT_JIT_REGISTER_FILE",
        66: "GLSL",
        67: "OpenCL",
        68: "CoreImage",
        69: "WEBCORE_PURGEABLE_BUFFERS",
        70: "ImageIO",
        71: "COREPROFILE",
        72: "ASSETSD",
        73: "OS_ALLOC_ONCE",
        74: "LIBDISPATCH",
        75: "Accelerate",
        76: "COREUI",
        77: "COREUIFILE",
        78: "GENEALOGY",
        79: "RAWCAMERA",
        80: "CORPSEINFO",
        81: "ASL",
        82: "SWIFT_RUNTIME",
        83: "SWIFT_METADATA",
        84: "DHMM",
        85: "DFR",
        86: "SceneKit",
        87: "SKYWALK",
        88: "IOSurface",
        89: "LIBNETWORK",
        90: "AUDIO",
        91: "VIDEOBITSTREAM",
        92: "CM_XPC",
        93: "CM_RPC",
        94: "CM_MEMORYPOOL",
        95: "CM_READCACHE",
        96: "CM_CRABS",
        97: "QUICKLOOK_THUMBNAILS",
        98: "ACCOUNTS",
        99: "SANITIZER",
        100: "IOAccelerator",
        101: "CM_REGWARP",
        102: "EAR_DECODER",
        103: "COREUI_CACHED_IMAGE_DATA",
        104: "ColorSync",
        105: "BTINFO",
        106: "CM_HLS",
        107: "COMPOSITOR_SERVICES",
        108: "DEBUG",
        109: "NEURAL",
        230: "ROSETTA",
        231: "ROSETTA_THREAD_CONTEXT",
        232: "ROSETTA_INDIRECT_BRANCH_MAP",
        233: "ROSETTA_RETURN_STACK",
        234: "ROSETTA_EXECUTABLE_HEAP",
        235: "ROSETTA_USER_LDT",
        236: "ROSETTA_ARENA",
        239: "ROSETTA_10",
        240: "APPLICATION_SPECIFIC_1",
        241: "APPLICATION_SPECIFIC_2",
        242: "APPLICATION_SPECIFIC_3",
        243: "APPLICATION_SPECIFIC_4",
        244: "APPLICATION_SPECIFIC_5",
        245: "APPLICATION_SPECIFIC_6",
        246: "APPLICATION_SPECIFIC_7",
        247: "APPLICATION_SPECIFIC_8",
        248: "APPLICATION_SPECIFIC_9",
        249: "APPLICATION_SPECIFIC_10",
        250: "APPLICATION_SPECIFIC_11",
        251: "APPLICATION_SPECIFIC_12",
        252: "APPLICATION_SPECIFIC_13",
        253: "APPLICATION_SPECIFIC_14",
        254: "APPLICATION_SPECIFIC_15",
    ]
}

public enum VMAddressSpaceSampler {
    /// A healthy app has a few thousand regions; the cap only keeps a pathological map, or a
    /// submap that reports itself forever, from hanging the background task that walks it.
    public static let defaultVisitLimit = 100_000
    /// How deep the walk descends into submaps. Three or four levels is already unusual; the cap
    /// turns a broken depth reply into a partial answer instead of a loop.
    static let maximumDepth: natural_t = 8

    static let pageSize: UInt64 = UInt64(sysctlInt("hw.pagesize") ?? 16384)

    /// One `mach_vm_region_recurse` reply, narrowed to the fields the walk reads. Keeping it
    /// apart from the kernel struct lets a test drive the walk with a stand-in map.
    struct RegionInfo {
        var isSubmap: Bool
        var size: mach_vm_size_t
        var tag: UInt32
        var pagesDirtied: UInt64
        var pagesSwappedOut: UInt64
        var pagesResident: UInt64
    }

    /// What a call for `(address, depth)` came back with.
    enum StepResult {
        /// A region, or the container of a submap, that starts at `address`.
        case region(RegionInfo)
        /// `address` is past the end of the map, which is how the walk normally ends.
        case endOfMap
        /// The kernel refused the call, so the totals stop where they are.
        case failure
    }

    /// Walks this process's own map with `mach_vm_region_recurse` and adds up the pages of every
    /// region by its `user_tag`.
    ///
    /// This is the expensive half of a memory snapshot (a few thousand kernel calls and a walk
    /// through submaps), so callers run it off the main thread.
    public static func sample(visitLimit: Int = defaultVisitLimit) -> VMAddressSpaceSummary {
        sample(visitLimit: visitLimit, pageSize: pageSize) { address, depth in
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_submap_info_data_64_t>.stride / MemoryLayout<natural_t>.stride)
            var size: mach_vm_size_t = 0
            let kr = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: Int32.self, capacity: Int(count)) { rebound in
                    mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, rebound, &count)
                }
            }
            // Walking off the end of the map is how the walk normally ends.
            if kr == KERN_INVALID_ADDRESS { return .endOfMap }
            guard kr == KERN_SUCCESS else { return .failure }
            return .region(RegionInfo(isSubmap: info.is_submap != 0, size: size, tag: UInt32(info.user_tag),
                                      pagesDirtied: UInt64(info.pages_dirtied),
                                      pagesSwappedOut: UInt64(info.pages_swapped_out),
                                      pagesResident: UInt64(info.pages_resident)))
        }
    }

    /// The walk itself, with the kernel call passed in so a test can hand it a stand-in map.
    ///
    /// `address` and `depth` are the state `mach_vm_region_recurse` carries between calls, and
    /// `depth` is its to manage: the walk only ever asks to go one level deeper into a submap,
    /// and the kernel steps back out on its own once `address` passes that submap's end.
    static func sample(
        visitLimit: Int = defaultVisitLimit,
        pageSize: UInt64 = VMAddressSpaceSampler.pageSize,
        step: (_ address: inout mach_vm_address_t, _ depth: inout natural_t) -> StepResult
    ) -> VMAddressSpaceSummary {
        var totals: [UInt32: VMTagTotal] = [:]
        var address: mach_vm_address_t = 0
        var depth: natural_t = 0
        var visits = 0
        var incomplete = false
        // The lowest address the next reply may report. A reply below it means the kernel went
        // back over ground the walk has already counted, which would add the same regions a
        // second time, so the walk stops there and says its totals are partial.
        var resumeAt: mach_vm_address_t = 0
        // True right after asking for a level deeper inside a submap: a reply at or before the
        // container's own address is exactly what descending looks like.
        var descending = false

        walk: while true {
            if visits >= visitLimit {
                incomplete = true
                break walk
            }
            switch step(&address, &depth) {
            // Walking off the end of the map is how the walk normally ends.
            case .endOfMap:
                break walk
            case .failure:
                incomplete = true
                break walk
            case .region(let info):
                visits += 1
                if !descending, address < resumeAt {
                    incomplete = true
                    break walk
                }
                descending = false

                if info.isSubmap {
                    // A submap hides its own entries behind this one: descend into it at the same
                    // address. The container itself is not counted, otherwise its pages would be
                    // added twice once the entries inside it are visited.
                    if depth < maximumDepth {
                        depth += 1
                        descending = true
                        continue
                    }
                    // Too deep to descend: skip everything the container spans and leave `depth`
                    // alone, so the kernel carries on with the region after it.
                    incomplete = true
                    switch advance(from: address, by: info.size) {
                    case .to(let next):
                        address = next
                        resumeAt = next
                        continue
                    case .noLength, .endOfMap:
                        break walk
                    }
                }

                var total = totals[info.tag] ?? VMTagTotal(tag: info.tag, name: MemoryTag.name(for: info.tag),
                                                           dirtyBytes: 0, swappedBytes: 0, residentBytes: 0,
                                                           regionCount: 0)
                total.dirtyBytes = saturatedSum(total.dirtyBytes, scaledBytes(info.pagesDirtied, pageSize))
                total.swappedBytes = saturatedSum(total.swappedBytes, scaledBytes(info.pagesSwappedOut, pageSize))
                total.residentBytes = saturatedSum(total.residentBytes, scaledBytes(info.pagesResident, pageSize))
                total.regionCount += 1
                totals[info.tag] = total

                // `depth` is deliberately left as it is: `mach_vm_region_recurse` steps back out
                // of a submap by itself once `address` passes that submap's end, and asking for
                // depth 0 at an address inside a submap answers with the container of that submap
                // and an address back at its start, which walks the same entries forever.
                switch advance(from: address, by: info.size) {
                case .to(let next):
                    address = next
                    resumeAt = next
                case .noLength:
                    // A region that reports no length would leave the address where it is; stop
                    // rather than ask for the same one forever.
                    incomplete = true
                    break walk
                case .endOfMap:
                    break walk
                }
            }
        }

        let tags = totals.values.sorted { lhs, rhs in
            lhs.dirtyBytes == rhs.dirtyBytes ? lhs.tag < rhs.tag : lhs.dirtyBytes > rhs.dirtyBytes
        }
        return VMAddressSpaceSummary(tags: tags, regionCount: visits, incomplete: incomplete)
    }

    /// Where the walk goes after a region of `size` at `address`.
    private enum Advance {
        /// The region had a length and the map carries on from here.
        case to(mach_vm_address_t)
        /// The region reported no length, so there is no way past it.
        case noLength
        /// `address + size` ran past the last addressable byte: the map has ended.
        case endOfMap
    }

    private static func advance(from address: mach_vm_address_t, by size: mach_vm_size_t) -> Advance {
        guard size > 0 else { return .noLength }
        let (next, overflow) = address.addingReportingOverflow(size)
        return overflow ? .endOfMap : .to(next)
    }

    /// Adds two byte counts without trapping: regions adding up past `UInt64.max` is a broken
    /// reply, not a reason to bring down the task that walks the map.
    private static func saturatedSum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    /// `pages * pageSize`, clamped instead of trapping when the product does not fit.
    private static func scaledBytes(_ pages: UInt64, _ pageSize: UInt64) -> UInt64 {
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: pageSize)
        return overflow ? .max : bytes
    }
}

/// `malloc_zone_statistics` over every zone of this process.
///
/// `max_size_in_use` is left out on purpose: asking for all zones at once (`nil`) leaves that
/// high-water mark at zero, and a field that is always zero in a diagnostic file is worse than
/// no field.
public struct MallocFootprint: Sendable, Hashable, Codable {
    public var blocksInUse: UInt64
    public var bytesInUse: UInt64
    /// Memory the zones reserved from the system.
    public var bytesAllocated: UInt64

    public init(blocksInUse: UInt64, bytesInUse: UInt64, bytesAllocated: UInt64) {
        self.blocksInUse = blocksInUse
        self.bytesInUse = bytesInUse
        self.bytesAllocated = bytesAllocated
    }
}

public enum MallocFootprintReader {
    /// Passing nil asks for every zone at once, which is what the unexplained growth would show
    /// up in: a leak that lives in a zone the app never named still counts here.
    public static func read() -> MallocFootprint {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return MallocFootprint(
            blocksInUse: UInt64(stats.blocks_in_use),
            bytesInUse: UInt64(stats.size_in_use),
            bytesAllocated: UInt64(stats.size_allocated)
        )
    }
}
