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

    private static let pageSize: UInt64 = UInt64(sysctlInt("hw.pagesize") ?? 16384)

    /// Walks this process's own map with `mach_vm_region_recurse` and adds up the pages of every
    /// region by its `user_tag`.
    ///
    /// This is the expensive half of a memory snapshot (a few thousand kernel calls and a walk
    /// through submaps), so callers run it off the main thread.
    public static func sample(visitLimit: Int = defaultVisitLimit) -> VMAddressSpaceSummary {
        let page = pageSize
        var totals: [UInt32: VMTagTotal] = [:]
        var address: mach_vm_address_t = 0
        var depth: natural_t = 0
        var visits = 0
        var incomplete = false

        while true {
            if visits >= visitLimit {
                incomplete = true
                break
            }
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
            if kr == KERN_INVALID_ADDRESS { break }
            guard kr == KERN_SUCCESS else {
                incomplete = true
                break
            }
            visits += 1

            if info.is_submap != 0 {
                // A submap hides its own entries behind this one: descend into it at the same
                // address. The container itself is not counted, otherwise its pages would be
                // added twice once the entries inside it are visited.
                if depth < maximumDepth {
                    depth += 1
                    continue
                }
                incomplete = true
                guard size > 0 else { break }
                address += size
                depth = 0
                continue
            }

            let tag = UInt32(info.user_tag)
            var total = totals[tag] ?? VMTagTotal(tag: tag, name: MemoryTag.name(for: tag), dirtyBytes: 0,
                                                  swappedBytes: 0, residentBytes: 0, regionCount: 0)
            total.dirtyBytes += UInt64(info.pages_dirtied) * page
            total.swappedBytes += UInt64(info.pages_swapped_out) * page
            total.residentBytes += UInt64(info.pages_resident) * page
            total.regionCount += 1
            totals[tag] = total

            // A region that reports no length would leave the address where it is; stop rather
            // than ask for the same one forever.
            guard size > 0 else { break }
            address += size
            depth = 0
        }

        let tags = totals.values.sorted { lhs, rhs in
            lhs.dirtyBytes == rhs.dirtyBytes ? lhs.tag < rhs.tag : lhs.dirtyBytes > rhs.dirtyBytes
        }
        return VMAddressSpaceSummary(tags: tags, regionCount: visits, incomplete: incomplete)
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
