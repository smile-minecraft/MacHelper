import Foundation
import Metrics
import SMCKit

// Rechargeable benchmark harness for the per-round cost of the Metrics samplers.
// Usage: mhprobe bench [--rounds N] [--only name1,name2]
// When scripts/perf/metrics-bench.sh injects the allocation probe with
// DYLD_INSERT_LIBRARIES, malloc/calloc/realloc counts are included too.

private struct AllocCounts {
    var allocations: UInt64 = 0
    var frees: UInt64 = 0
    var reallocs: UInt64 = 0
    var bytes: UInt64 = 0
}

private typealias ProbeRead = @convention(c) (UnsafeMutableRawPointer) -> Void

private let probeRead: ProbeRead? = {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "metrics_alloc_probe_read") else {
        return nil
    }
    return unsafeBitCast(symbol, to: ProbeRead.self)
}()

private func allocCounts() -> AllocCounts {
    guard let probeRead else { return AllocCounts() }
    var counts = AllocCounts()
    withUnsafeMutablePointer(to: &counts) { pointer in
        probeRead(UnsafeMutableRawPointer(pointer))
    }
    return counts
}

private func median(_ values: [UInt64]) -> UInt64 {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2]
        : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

private func mean(_ values: [UInt64]) -> UInt64 {
    guard !values.isEmpty else { return 0 }
    return values.reduce(0, +) / UInt64(values.count)
}

private struct Scenario {
    let name: String
    /// Slow samplers spawn external processes or walk the disk; keep their run count small.
    let maxRounds: Int
    let body: () -> Void
    /// A short, value-derived digest so a before/after run can be checked for equal semantics.
    let digest: () -> UInt64
}

private func hash<T>(_ value: T) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for byte in String(describing: value).utf8 {
        h ^= UInt64(byte)
        h = h &* 0x100000001b3
    }
    return h
}

func runMetricsBench(_ arguments: [String]) {
    var rounds = 20
    var only: Set<String>?
    var index = 0
    while index < arguments.count {
        switch arguments[index] {
        case "--rounds":
            guard index + 1 < arguments.count, let n = Int(arguments[index + 1]), n > 0 else {
                FileHandle.standardError.write("bench: --rounds needs a positive integer\n".data(using: .utf8)!)
                exit(64)
            }
            rounds = n
            index += 2
        case "--only":
            guard index + 1 < arguments.count else {
                FileHandle.standardError.write("bench: --only needs a comma-separated list\n".data(using: .utf8)!)
                exit(64)
            }
            only = Set(arguments[index + 1].split(separator: ",").map(String.init))
            index += 2
        default:
            FileHandle.standardError.write("bench: unknown argument \(arguments[index])\n".data(using: .utf8)!)
            exit(64)
        }
    }

    let smc = try? SMC()
    let cpu = CPUSampler()
    let processes = ProcessSampler()
    let diskIO = ProcessDiskIOSampler()
    let disk = DiskSampler()
    let network = NetworkSampler()
    let networkDetails = NetworkDetailsSampler()
    let gpuProcesses = GPUProcessSampler()
    let processNetwork = ProcessNetworkSampler()
    let power = PowerSampler(smc: smc)
    let temperatureSensors = HIDTemperatureSensors()
    let temperatureKeys = smc.map { SMCTemperatures.discoverKeys($0) } ?? []
    let accessories = AccessoryBatterySampler()
    let fans = smc.map { FanDriver(smc: $0) }
    let volumes = DiskVolumeSampler()

    var scenarios: [Scenario] = [
        Scenario(name: "cpu", maxRounds: Int.max, body: { _ = cpu.sample() },
                 digest: { hash(cpu.coreKinds.count) }),
        Scenario(name: "memory", maxRounds: Int.max, body: { _ = MemorySampler.sample() },
                 digest: { hash(MemorySampler.sample()?.pressure.rawValue ?? 0) }),
        Scenario(name: "gpu", maxRounds: Int.max, body: { _ = GPUSampler.sample() },
                 digest: { hash(GPUSampler.sample().count) }),
        Scenario(name: "processes", maxRounds: Int.max, body: { _ = processes.sample(top: 20) },
                 digest: { hash(processes.sample(top: 20).byCPU.count) }),
        Scenario(name: "processDiskIO", maxRounds: Int.max, body: { _ = diskIO.sample() },
                 digest: { hash(diskIO.sample()?.items.count ?? 0) }),
        Scenario(name: "processNetwork", maxRounds: 3, body: { _ = processNetwork.sample() },
                 digest: { hash(processNetwork.sample()?.items.count ?? 0) }),
        Scenario(name: "gpuProcesses", maxRounds: Int.max, body: { _ = gpuProcesses.sample(top: 10) },
                 digest: { hash(gpuProcesses.sample(top: 10).count) }),
        Scenario(name: "network", maxRounds: Int.max, body: { _ = network.sample() },
                 digest: { hash(network.sample() != nil) }),
        Scenario(name: "networkDetails", maxRounds: Int.max, body: { _ = networkDetails.snapshot() },
                 digest: { hash(networkDetails.snapshot().interfaces) }),
        Scenario(name: "networkDetailsRefresh", maxRounds: 3, body: { _ = networkDetails.refresh() },
                 digest: { hash(networkDetails.refresh().interfaces) }),
        Scenario(name: "disk", maxRounds: Int.max, body: { _ = disk.sample() },
                 digest: { hash(disk.sample() != nil) }),
        Scenario(name: "power", maxRounds: Int.max, body: { _ = power?.sample() },
                 digest: { hash(power?.sample()?.hasSystemRail ?? false) }),
        Scenario(name: "battery", maxRounds: Int.max, body: { _ = BatterySampler.sample() },
                 digest: { hash(BatterySampler.sample()?.charge ?? -1) }),
        Scenario(name: "temperatures", maxRounds: Int.max, body: {
            _ = TemperatureSources.readings(hid: temperatureSensors, smc: smc, smcKeys: temperatureKeys)
        }, digest: { hash(TemperatureSources.readings(hid: temperatureSensors, smc: smc,
                                                      smcKeys: temperatureKeys)?.count ?? 0) }),
        Scenario(name: "accessories", maxRounds: Int.max, body: { _ = accessories.sample() },
                 digest: { hash(accessories.sample().count) }),
        Scenario(name: "wifi", maxRounds: Int.max, body: { _ = WiFiSampler.sample() },
                 digest: { hash(WiFiSampler.sample()?.isAssociated ?? false) }),
        Scenario(name: "fan", maxRounds: Int.max, body: { _ = fans?.readFans() },
                 digest: { hash(fans?.readFans().count ?? 0) }),
        Scenario(name: "diskVolumes", maxRounds: 3, body: { _ = volumes.sample() },
                 digest: { hash(volumes.sample().count) }),
    ]
    if let only { scenarios = scenarios.filter { only.contains($0.name) } }
    guard !scenarios.isEmpty else {
        FileHandle.standardError.write("bench: no matching scenario\n".data(using: .utf8)!)
        exit(64)
    }

    print("BENCH_HEADER allocator=\(probeRead == nil ? "none" : "probe") rounds_requested=\(rounds)")
    for scenario in scenarios {
        let count = min(rounds, scenario.maxRounds)
        for _ in 0..<2 { scenario.body() } // warm-up: first samples have no delta baseline
        var wall: [UInt64] = []
        var cpuTime: [UInt64] = []
        var allocations: [UInt64] = []
        var bytes: [UInt64] = []
        wall.reserveCapacity(count)
        cpuTime.reserveCapacity(count)
        allocations.reserveCapacity(count)
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            let wallStart = DispatchTime.now().uptimeNanoseconds
            let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let allocStart = allocCounts()
            scenario.body()
            let allocEnd = allocCounts()
            let cpuEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let wallEnd = DispatchTime.now().uptimeNanoseconds
            wall.append(wallEnd - wallStart)
            cpuTime.append(cpuEnd - cpuStart)
            allocations.append(allocEnd.allocations &- allocStart.allocations)
            bytes.append(allocEnd.bytes &- allocStart.bytes)
        }
        let digest = scenario.digest()
        print("BENCH name=\(scenario.name) rounds=\(count) "
              + "wall_median_ns=\(median(wall)) wall_mean_ns=\(mean(wall)) "
              + "cpu_median_ns=\(median(cpuTime)) cpu_mean_ns=\(mean(cpuTime)) "
              + "alloc_median=\(median(allocations)) alloc_mean=\(mean(allocations)) "
              + "bytes_median=\(median(bytes)) bytes_mean=\(mean(bytes)) "
              + "digest=\(digest)")
    }
}
