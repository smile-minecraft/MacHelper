import CSystemBridge
import Darwin
import Foundation
import IOKit
import SMCKit

public struct MemoryReading: Sendable, Hashable, Codable {
    public enum Pressure: Int, Sendable, Codable { case normal = 1, warning = 2, critical = 4 }
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var pressure: Pressure
}

public enum MemorySampler {
    /// Constants of this machine: reading them every round costs two sysctls for values that
    /// cannot change while the process runs.
    private static let pageSize: UInt64 = UInt64(sysctlInt("hw.pagesize") ?? 16384)
    private static let totalBytes: UInt64 = UInt64(sysctlInt("hw.memsize") ?? 0)
    /// Cached for the process lifetime: `mach_host_self()` hands out a send right that the
    /// caller must deallocate, so fetching it on every sample leaked one right per round.
    static let hostPort = mach_host_self()

    public static func sample() -> MemoryReading? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = pageSize
        let total = totalBytes
        // Same formula Activity Monitor uses: app = internal - purgeable; used = app + wired + compressed.
        let app = (UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        let level = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        return MemoryReading(
            totalBytes: total,
            usedBytes: app + wired + compressed,
            appBytes: app,
            wiredBytes: wired,
            compressedBytes: compressed,
            swapUsedBytes: swap.xsu_used,
            pressure: MemoryReading.Pressure(rawValue: level) ?? .normal
        )
    }
}

public struct GPUReading: Sendable, Hashable, Codable {
    public var name: String
    /// 0...1
    public var utilization: Double
}

/// GPU utilisation from IOAccelerator `PerformanceStatistics` (no private API, no root).
public enum GPUSampler {
    private static let modelLock = NSLock()
    /// The accelerator's model name cannot change while the service lives, so it is read once.
    nonisolated(unsafe) private static var modelCache: [UInt64: String] = [:]

    public static func sample() -> [GPUReading] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [GPUReading] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            // NSDictionary is a toll-free view of the CFDictionary; the Swift dictionary
            // bridging used to copy every statistics key in every round.
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSDictionary
            else { continue }
            let util = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue ?? 0
            result.append(GPUReading(name: model(of: entry), utilization: util / 100))
        }
        return result
    }

    /// The accelerator's `model` property, read once per registry entry.
    private static func model(of entry: io_registry_entry_t) -> String {
        var identifier: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &identifier) == KERN_SUCCESS else {
            return (IORegistryEntryCreateCFProperty(entry, "model" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String) ?? "GPU"
        }
        modelLock.lock()
        let cached = modelCache[identifier]
        modelLock.unlock()
        if let cached { return cached }
        let name = (IORegistryEntryCreateCFProperty(entry, "model" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String) ?? "GPU"
        modelLock.lock()
        modelCache[identifier] = name
        modelLock.unlock()
        return name
    }
}
