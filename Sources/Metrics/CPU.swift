import CSystemBridge
import Darwin
import Foundation
import IOKit
import SMCKit

public struct CPUReading: Sendable, Hashable, Codable {
    /// 0...1 averaged over all cores.
    public var total: Double
    public var performance: Double?
    public var efficiency: Double?
    public var perCore: [Double]
    /// Kind of each entry in `perCore` (performance / efficiency), same order.
    public var coreKinds: [CoreKind] = []
    /// Shares of all CPU time in this interval (0...1).
    public var system: Double = 0
    public var user: Double = 0
}

public enum CoreKind: String, Sendable, Codable { case performance, efficiency, unknown }

/// CPU utilisation from `host_processor_info` deltas, split by cluster on Apple Silicon.
public final class CPUSampler: @unchecked Sendable {
    /// Cached for the process lifetime: `mach_host_self()` hands out a send right that the
    /// caller must deallocate, so fetching it on every 1 Hz sample leaked one right per round.
    static let hostPort = mach_host_self()

    public let coreKinds: [CoreKind]
    /// Flat `cores × CPU_STATE_MAX` tick buffer, swapped with the previous round's instead of
    /// rebuilding a nested array for every core.
    private var previousTicks: [UInt32] = []
    private var currentTicks: [UInt32] = []
    private var previousCount = 0
    private let lock = NSLock()

    public init() {
        coreKinds = Self.detectCoreKinds()
    }

    public func sample() -> CPUReading? {
        lock.withLock {
            guard let cpuCount = Self.readTicks(into: &currentTicks) else { return nil }
            let states = Int(CPU_STATE_MAX)
            // A different core count than last round has no comparable baseline.
            guard previousCount == cpuCount else {
                swap(&previousTicks, &currentTicks)
                previousCount = cpuCount
                return nil
            }
            let needed = cpuCount * states
            guard previousTicks.count >= needed else {
                swap(&previousTicks, &currentTicks)
                return nil
            }

            var perCore: [Double] = []
            perCore.reserveCapacity(cpuCount)
            var sumUser = 0.0, sumSys = 0.0, sumAll = 0.0
            var performanceSum = 0.0, performanceCount = 0
            var efficiencySum = 0.0, efficiencyCount = 0
            for cpu in 0..<cpuCount {
                let base = cpu * states
                let user = Double(currentTicks[base + Int(CPU_STATE_USER)] &- previousTicks[base + Int(CPU_STATE_USER)])
                let sys = Double(currentTicks[base + Int(CPU_STATE_SYSTEM)] &- previousTicks[base + Int(CPU_STATE_SYSTEM)])
                let nice = Double(currentTicks[base + Int(CPU_STATE_NICE)] &- previousTicks[base + Int(CPU_STATE_NICE)])
                let idle = Double(currentTicks[base + Int(CPU_STATE_IDLE)] &- previousTicks[base + Int(CPU_STATE_IDLE)])
                let busy = user + sys + nice
                let all = busy + idle
                let share = all > 0 ? busy / all : 0
                perCore.append(share)
                sumUser += user + nice; sumSys += sys; sumAll += all
                if cpu < coreKinds.count {
                    switch coreKinds[cpu] {
                    case .performance:
                        performanceSum += share; performanceCount += 1
                    case .efficiency:
                        efficiencySum += share; efficiencyCount += 1
                    case .unknown:
                        break
                    }
                }
            }
            swap(&previousTicks, &currentTicks)
            return CPUReading(
                total: perCore.isEmpty ? 0 : perCore.reduce(0, +) / Double(perCore.count),
                performance: performanceCount > 0 ? performanceSum / Double(performanceCount) : nil,
                efficiency: efficiencyCount > 0 ? efficiencySum / Double(efficiencyCount) : nil,
                perCore: perCore,
                coreKinds: Array(coreKinds.prefix(perCore.count)),
                system: sumAll > 0 ? sumSys / sumAll : 0,
                user: sumAll > 0 ? sumUser / sumAll : 0
            )
        }
    }

    /// Fills `buffer` with `cores × CPU_STATE_MAX` ticks and returns the core count.
    /// The buffer keeps its capacity between rounds; only the first round allocates it.
    private static func readTicks(into buffer: inout [UInt32]) -> Int? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info
        else { return nil }
        defer {
            vm_deallocate(mh_task_self(), vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        guard Int(count) * states > 0 else { return nil }
        let source = UnsafeRawPointer(info).assumingMemoryBound(to: integer_t.self)
        return copyTicks(from: source, infoCount: Int(infoCount), cores: Int(count), into: &buffer)
    }

    /// Copies `cores × CPU_STATE_MAX` ticks out of a `host_processor_info` reply, reusing the
    /// buffer. Returns the core count, or nil when the reply cannot hold what it claims.
    static func copyTicks(from source: UnsafePointer<integer_t>,
                          infoCount: Int,
                          cores: Int,
                          into buffer: inout [UInt32]) -> Int? {
        let needed = cores * Int(CPU_STATE_MAX)
        // `count` and the reply's length come back separately; a reply shorter than the core
        // count claims cannot be read without running off its end.
        guard cores > 0, infoCount >= needed else { return nil }
        if buffer.count < needed { buffer = [UInt32](repeating: 0, count: needed) }
        buffer.withUnsafeMutableBufferPointer { target in
            for index in 0..<needed {
                target[index] = UInt32(bitPattern: source[index])
            }
        }
        return cores
    }

    /// Maps logical CPU index → cluster kind using the device tree `cluster-type` property.
    static func detectCoreKinds() -> [CoreKind] {
        let total = sysctlInt("hw.logicalcpu") ?? 0
        guard ChipFamily.current.isAppleSilicon else { return Array(repeating: .unknown, count: total) }

        var kinds: [Int: CoreKind] = [:]
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        if cpus != 0 {
            defer { IOObjectRelease(cpus) }
            var iterator: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var ordinal = 0
                while case let entry = IOIteratorNext(iterator), entry != 0 {
                    defer { IOObjectRelease(entry); ordinal += 1 }
                    let id = registryData(entry, "logical-cpu-id").map { Int(littleEndianUInt32($0)) } ?? ordinal
                    let type = registryData(entry, "cluster-type").flatMap { String(bytes: $0.prefix { $0 != 0 }, encoding: .ascii) }
                    kinds[id] = switch type {
                    case "P": .performance
                    case "E": .efficiency
                    default: .unknown
                    }
                }
            }
        }
        if kinds.isEmpty {
            // Fallback: perflevel1 (efficiency) cores enumerate first on Apple Silicon.
            let e = sysctlInt("hw.perflevel1.logicalcpu") ?? 0
            return (0..<total).map { $0 < e ? .efficiency : .performance }
        }
        return (0..<total).map { kinds[$0] ?? .unknown }
    }
}

func registryData(_ entry: io_registry_entry_t, _ key: String) -> [UInt8]? {
    guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
          let data = prop as? Data
    else { return nil }
    return Array(data)
}

func littleEndianUInt32(_ b: [UInt8]) -> UInt32 {
    b.prefix(4).enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
}
