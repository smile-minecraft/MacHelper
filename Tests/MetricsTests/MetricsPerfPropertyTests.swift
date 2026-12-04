import Foundation
import Testing
@testable import Metrics

/// Property checks for the pure sampling math. The reference functions in
/// `MetricsPerfProperty` are independent of the code under test.
///
/// `METRICS_PERF_PROPERTY_ITERATIONS` overrides the iteration count (default 40).
/// `METRICS_PERF_PROPERTY_SEED` overrides the fixed seed.
@Suite struct MetricsPerfPropertyTests {
    @Test func processGroupingMatchesReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: MetricsPerfProperty.path,
            shrink: MetricsPerfProperty.shrinkPath,
            diagnose: MetricsPerfProperty.groupingFailure,
            describe: { $0.debugDescription }
        )
    }

    @Test func cpuDeltaMatchesReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: MetricsPerfProperty.cpuCase,
            shrink: MetricsPerfProperty.shrinkCPU,
            diagnose: MetricsPerfProperty.cpuFailure,
            describe: { "prev=(\($0.prevNanos),\($0.prevAt)) cur=(\($0.curNanos),\($0.curAt))" }
        )
    }

    @Test func networkDeltaMatchesReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: MetricsPerfProperty.networkCase,
            shrink: MetricsPerfProperty.shrinkNetwork,
            diagnose: MetricsPerfProperty.networkFailure,
            describe: { "prev=\($0.hasPrevious ? "\($0.prevIn),\($0.prevOut)" : "nil") cur=\($0.curIn),\($0.curOut) dt=\($0.dt)" }
        )
    }

    @Test func diskIODeltaSortPidReuseAndWrapMatchReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: { MetricsPerfProperty.flowCase(&$0, identity: .startTime) },
            shrink: MetricsPerfProperty.shrinkFlows,
            diagnose: { MetricsPerfProperty.diskFailure($0) },
            describe: MetricsPerfProperty.describeFlows
        )
    }

    @Test func processNetworkDeltaMatchesReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: { MetricsPerfProperty.flowCase(&$0, identity: .name) },
            shrink: MetricsPerfProperty.shrinkFlows,
            diagnose: { MetricsPerfProperty.networkFlowFailure($0) },
            describe: MetricsPerfProperty.describeFlows
        )
    }

    @Test func gpuUsageMatchesReference() {
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: MetricsPerfProperty.gpuCase,
            shrink: MetricsPerfProperty.shrinkGPU,
            diagnose: MetricsPerfProperty.gpuFailure,
            describe: { "elapsed=\($0.elapsed) rows=\($0.rows)" }
        )
    }

    @Test func energyDivisorMatchesReference() {
        for unit in ["mJ", "uJ", "µJ", "nJ", "", "MJ", "uj", "μJ", " mJ", "kJ"] {
            let got = PowerSampler.energyDivisor(forUnit: unit)
            let want = MetricsPerfProperty.energyDivisor(unit)
            if got != want {
                let message = "seed=fixed iteration=0 counterexample=unit=\(unit.debugDescription) got=\(got) want=\(want)"
                FileHandle.standardError.write(Data("MetricsPerfProperty FAIL \(message)\n".utf8))
                #expect(got == want, "\(message)")
                return
            }
        }
        MetricsPerfProperty.check(
            iterations: MetricsPerfProperty.iterations,
            generate: MetricsPerfProperty.unit,
            shrink: MetricsPerfProperty.shrinkUnit,
            diagnose: { unit in
                let got = PowerSampler.energyDivisor(forUnit: unit)
                let want = MetricsPerfProperty.energyDivisor(unit)
                return got == want ? nil : "got=\(got) want=\(want)"
            },
            describe: { $0.debugDescription }
        )
    }
}

private enum MetricsPerfProperty {
    static let iterations: Int = {
        if let raw = ProcessInfo.processInfo.environment["METRICS_PERF_PROPERTY_ITERATIONS"],
           let count = Int(raw), count >= 0 {
            return count
        }
        return 40
    }()

    static let seed: UInt64 = {
        if let raw = ProcessInfo.processInfo.environment["METRICS_PERF_PROPERTY_SEED"],
           let value = UInt64(raw) {
            return value
        }
        return 0x4D657472_69637331
    }()

    struct RNG {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func int(_ bound: Int) -> Int {
            guard bound > 0 else { return 0 }
            return Int(next() % UInt64(bound))
        }

        mutating func chance(_ numerator: Int, _ denominator: Int) -> Bool {
            int(denominator) < numerator
        }
    }

    static func check<Case>(
        iterations: Int,
        generate: (inout RNG) -> Case,
        shrink: (Case) -> [Case],
        diagnose: (Case) -> String?,
        describe: (Case) -> String
    ) {
        var rng = RNG(seed: seed)
        for iteration in 0..<iterations {
            let sample = generate(&rng)
            guard let reason = diagnose(sample) else { continue }
            var current = sample
            var currentReason = reason
            for _ in 0..<48 {
                guard let smaller = shrink(current).first(where: { diagnose($0) != nil }),
                      let smallerReason = diagnose(smaller) else { break }
                current = smaller
                currentReason = smallerReason
            }
            let message = "seed=\(seed) iteration=\(iteration) counterexample=\(describe(current)) reason=\(currentReason)"
            FileHandle.standardError.write(Data("MetricsPerfProperty FAIL \(message)\n".utf8))
            #expect(Bool(false), "\(message)")
            return
        }
    }

    // MARK: - Grouping

    static func path(_ rng: inout RNG) -> String {
        switch rng.int(7) {
        case 0: return ""
        case 1: return "/"
        case 2: return String(repeating: "/", count: 1 + rng.int(5))
        default: break
        }
        let words = ["a", "b", "bin", "Tool", "My App", "cafe", ".app", ".."]
        let count = rng.int(5)
        var parts: [String] = []
        for _ in 0..<count {
            var segment = words[rng.int(words.count)]
            if rng.chance(1, 3) { segment += ".app" }
            parts.append(segment)
        }
        var text = parts.joined(separator: "/")
        if rng.chance(1, 2) { text = "/tmp/metrics-perf-absent/" + text }
        if rng.chance(1, 4) { text += "/" }
        return text
    }

    static func shrinkPath(_ path: String) -> [String] {
        var candidates = [String]()
        if !path.isEmpty { candidates.append("") }
        if path != "/" { candidates.append("/") }
        if path.count > 1 { candidates.append(String(path.dropLast())) }
        if let slash = path.lastIndex(of: "/"), slash > path.startIndex {
            candidates.append(String(path[..<slash]))
        }
        var seen = Set<String>()
        return candidates.filter { $0.count < path.count && seen.insert($0).inserted }
    }

    static func outermostApp(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    static func lastComponent(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    static func appDisplayName(_ appPath: String) -> String {
        let name = FileManager.default.displayName(atPath: appPath)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func groupingFailure(_ path: String) -> String? {
        let outermost = outermostApp(path)
        if ProcessGrouping.outermostApp(path) != outermost {
            return "outermost got=\(ProcessGrouping.outermostApp(path) ?? "nil") want=\(outermost ?? "nil")"
        }
        let last = lastComponent(path)
        if ProcessGrouping.lastPathComponent(path) != last {
            return "last got=\(ProcessGrouping.lastPathComponent(path).debugDescription) want=\(last.debugDescription)"
        }
        let grouped = ProcessGrouping.grouping(for: path)
        if grouped.appPath != outermost {
            return "group path got=\(grouped.appPath ?? "nil") want=\(outermost ?? "nil")"
        }
        let name = outermost.map(appDisplayName)
        if grouped.appName != name {
            return "group name got=\(grouped.appName ?? "nil") want=\(name ?? "nil")"
        }
        return nil
    }

    // MARK: - CPU

    struct CPUCase {
        var prevNanos: UInt64
        var prevAt: UInt64
        var curNanos: UInt64
        var curAt: UInt64
    }

    static func cpuCase(_ rng: inout RNG) -> CPUCase {
        let base = UInt64(rng.int(5_000))
        let time = UInt64(1 + rng.int(5_000))
        switch rng.int(5) {
        case 0:
            return CPUCase(prevNanos: base, prevAt: time, curNanos: base + UInt64(rng.int(2_000)), curAt: time + UInt64(1 + rng.int(100)))
        case 1:
            return CPUCase(prevNanos: base + 10, prevAt: time, curNanos: base, curAt: time + 5)
        case 2:
            return CPUCase(prevNanos: base, prevAt: time, curNanos: base + 10, curAt: time)
        case 3:
            return CPUCase(prevNanos: 0, prevAt: 0, curNanos: 0, curAt: 0)
        default:
            return CPUCase(prevNanos: base, prevAt: time, curNanos: base, curAt: time + 1)
        }
    }

    static func shrinkCPU(_ sample: CPUCase) -> [CPUCase] {
        var candidates = [
            CPUCase(prevNanos: 0, prevAt: 0, curNanos: 0, curAt: 0),
            CPUCase(prevNanos: sample.prevNanos, prevAt: 1, curNanos: sample.prevNanos, curAt: 2),
            CPUCase(prevNanos: sample.curNanos, prevAt: 1, curNanos: sample.prevNanos, curAt: 2),
        ]
        if sample.curNanos > sample.prevNanos {
            candidates.append(CPUCase(prevNanos: sample.prevNanos, prevAt: sample.prevAt,
                                      curNanos: sample.prevNanos, curAt: sample.curAt))
        }
        return candidates
    }

    static func cpuUsage(_ sample: CPUCase) -> Double {
        guard sample.curAt > sample.prevAt, sample.curNanos >= sample.prevNanos else { return 0 }
        return Double(sample.curNanos - sample.prevNanos) / Double(sample.curAt - sample.prevAt)
    }

    static func cpuFailure(_ sample: CPUCase) -> String? {
        let got = ProcessSampler.cpuUsage(previous: (sample.prevNanos, sample.prevAt),
                                          current: (sample.curNanos, sample.curAt))
        let want = cpuUsage(sample)
        return got == want ? nil : "got=\(got) want=\(want)"
    }

    // MARK: - Interface network

    struct NetworkCase {
        var hasPrevious: Bool
        var prevIn: UInt64
        var prevOut: UInt64
        var curIn: UInt64
        var curOut: UInt64
        var dt: Double
    }

    static func networkCase(_ rng: inout RNG) -> NetworkCase {
        let dts = [1.0, 2.0, 4.0, 0.0, -1.0]
        return NetworkCase(
            hasPrevious: rng.chance(4, 5),
            prevIn: UInt64(rng.int(8_000)),
            prevOut: UInt64(rng.int(8_000)),
            curIn: UInt64(rng.int(8_000)),
            curOut: UInt64(rng.int(8_000)),
            dt: dts[rng.int(dts.count)]
        )
    }

    static func shrinkNetwork(_ sample: NetworkCase) -> [NetworkCase] {
        [
            NetworkCase(hasPrevious: false, prevIn: 0, prevOut: 0, curIn: sample.curIn, curOut: sample.curOut, dt: 1),
            NetworkCase(hasPrevious: true, prevIn: sample.curIn, prevOut: sample.curOut,
                        curIn: sample.prevIn, curOut: sample.prevOut, dt: 1),
            NetworkCase(hasPrevious: true, prevIn: 0, prevOut: 0, curIn: 1, curOut: 1, dt: 0),
            NetworkCase(hasPrevious: true, prevIn: 0, prevOut: 0, curIn: 4, curOut: 2, dt: 2),
        ]
    }

    static func networkReading(_ sample: NetworkCase) -> (inn: Double, out: Double)? {
        guard sample.hasPrevious, sample.dt > 0 else { return nil }
        let incoming = sample.curIn >= sample.prevIn ? Double(sample.curIn - sample.prevIn) / sample.dt : 0
        let outgoing = sample.curOut >= sample.prevOut ? Double(sample.curOut - sample.prevOut) / sample.dt : 0
        return (incoming, outgoing)
    }

    static func networkFailure(_ sample: NetworkCase) -> String? {
        let origin = Date(timeIntervalSince1970: 50_000)
        let previous: (inBytes: UInt64, outBytes: UInt64, time: Date)? = sample.hasPrevious
            ? (sample.prevIn, sample.prevOut, origin) : nil
        let got = NetworkSampler.reading(previous: previous,
                                         current: (sample.curIn, sample.curOut),
                                         now: origin.addingTimeInterval(sample.dt))
        let want = networkReading(sample)
        switch (got, want) {
        case (nil, nil):
            return nil
        case let (got?, want?):
            return got.inBytesPerSecond == want.inn && got.outBytesPerSecond == want.out
                ? nil : "got=\(got.inBytesPerSecond),\(got.outBytesPerSecond) want=\(want.inn),\(want.out)"
        default:
            return "got=\(got.map { "\($0.inBytesPerSecond),\($0.outBytesPerSecond)" } ?? "nil") want=\(want.map { "\($0.inn),\($0.out)" } ?? "nil")"
        }
    }

    // MARK: - Per-process disk and network flows

    enum FlowIdentity {
        case startTime
        case name
    }

    struct Flow {
        var pid: Int32
        var name: String
        var start: UInt64
        var first: UInt64
        var second: UInt64
        var path: String?
    }

    struct FlowCase {
        var identity: FlowIdentity
        var previous: [Flow]?
        var current: [Flow]
        var dt: Double
        var hidden: Int
    }

    static func flowCase(_ rng: inout RNG, identity: FlowIdentity) -> FlowCase {
        let dts = [1.0, 2.0, 4.0, 0.0, -1.0]
        let count = rng.int(6)
        var current: [Flow] = []
        var previous: [Flow] = []
        for index in 0..<count {
            let pid = Int32(index + 1)
            let name = ["alpha", "beta", "gamma"][rng.int(3)]
            let start = UInt64(1 + rng.int(4))
            let path = flowPath(&rng, pid: pid)
            let mode = rng.int(4)
            let prevFirst = UInt64(rng.int(4_000))
            let prevSecond = UInt64(rng.int(4_000))
            var currentFlow = Flow(pid: pid, name: name, start: start, first: prevFirst, second: prevSecond, path: path)
            var previousFlow = currentFlow
            switch mode {
            case 0:
                currentFlow.first = prevFirst + UInt64(rng.int(500))
                currentFlow.second = prevSecond + UInt64(rng.int(500))
            case 1:
                currentFlow.first = prevFirst > 0 ? prevFirst - 1 : 0
                currentFlow.second = prevSecond + UInt64(rng.int(20))
            case 2:
                currentFlow.start = start + 1
                currentFlow.name = name == "alpha" ? "beta" : "alpha"
                currentFlow.first = prevFirst + 3_000
                currentFlow.second = prevSecond + 3_000
            default:
                currentFlow.first = 0
                currentFlow.second = 0
            }
            current.append(currentFlow)
            if rng.chance(5, 6) { previous.append(previousFlow) }
        }
        if rng.chance(1, 3) {
            previous.append(Flow(pid: 90, name: "gone", start: 1, first: 10, second: 10, path: nil))
        }
        let includePrevious = rng.chance(4, 5)
        return FlowCase(identity: identity,
                        previous: includePrevious ? previous : nil,
                        current: current,
                        dt: dts[rng.int(dts.count)],
                        hidden: rng.int(5))
    }

    static func flowPath(_ rng: inout RNG, pid: Int32) -> String? {
        switch rng.int(4) {
        case 0: return nil
        case 1: return "/tmp/metrics-perf-absent/Tool\(pid).app/Contents/MacOS/Tool\(pid)"
        case 2: return "/tmp/metrics-perf-absent/bin/tool\(pid)"
        default: return "/tmp/metrics-perf-absent/Outer.app/Wrapper/Inner\(pid).app/MacOS/Inner"
        }
    }

    static func shrinkFlows(_ sample: FlowCase) -> [FlowCase] {
        var candidates: [FlowCase] = []
        if !sample.current.isEmpty {
            var dropped = sample
            dropped.current.removeLast()
            candidates.append(dropped)
        }
        if let previous = sample.previous, !previous.isEmpty {
            var dropped = sample
            dropped.previous?.removeLast()
            candidates.append(dropped)
        }
        if sample.previous != nil {
            var none = sample
            none.previous = nil
            candidates.append(none)
        }
        if sample.dt != 1 || sample.hidden != 0 {
            var simpler = sample
            simpler.dt = 1
            simpler.hidden = 0
            candidates.append(simpler)
        }
        return candidates
    }

    static func describeFlows(_ sample: FlowCase) -> String {
        let current = sample.current.map { "\($0.pid):\($0.name)#\($0.start) \($0.first)/\($0.second) \($0.path ?? "-")" }
        let previous = sample.previous?.map { "\($0.pid):\($0.name)#\($0.start) \($0.first)/\($0.second)" } ?? ["nil"]
        return "id=\(sample.identity) dt=\(sample.dt) hidden=\(sample.hidden) current=[\(current.joined(separator: "; "))] previous=[\(previous.joined(separator: "; "))]"
    }

    struct ExpectedGroup {
        var names: [String] = []
        var paths: [String?] = []
        var appPath: String?
        var count = 0
        var firstRate = 0.0
        var secondRate = 0.0
        var totalFirst: UInt64 = 0
        var totalSecond: UInt64 = 0
        var maxRate = -1.0
    }

    static func referenceGroups(_ sample: FlowCase) -> (hasRates: Bool, groups: [String: ExpectedGroup]) {
        let hasRates = sample.previous != nil && sample.dt > 0
        var previousByPID: [Int32: Flow] = [:]
        for flow in sample.previous ?? [] { previousByPID[flow.pid] = flow }
        var groups: [String: ExpectedGroup] = [:]
        for flow in sample.current where flow.first > 0 || flow.second > 0 {
            var firstRate = 0.0
            var secondRate = 0.0
            if hasRates, let old = previousByPID[flow.pid], sameInstance(old, flow, sample.identity) {
                if flow.first >= old.first { firstRate = Double(flow.first - old.first) / sample.dt }
                if flow.second >= old.second { secondRate = Double(flow.second - old.second) / sample.dt }
            }
            let (key, display, appPath) = groupIdentity(path: flow.path, fallback: flow.name, pid: flow.pid)
            var group = groups[key] ?? ExpectedGroup()
            group.appPath = appPath
            group.count += 1
            group.firstRate += firstRate
            group.secondRate += secondRate
            group.totalFirst &+= flow.first
            group.totalSecond &+= flow.second
            group.names.append(display)
            let rate = firstRate + secondRate
            if rate > group.maxRate {
                group.maxRate = rate
                group.paths = [flow.path]
            } else if rate == group.maxRate {
                group.paths.append(flow.path)
            }
            groups[key] = group
        }
        return (hasRates, groups)
    }

    static func sameInstance(_ old: Flow, _ current: Flow, _ identity: FlowIdentity) -> Bool {
        switch identity {
        case .startTime: old.start == current.start
        case .name: old.name == current.name
        }
    }

    static func groupIdentity(path: String?, fallback: String, pid: Int32) -> (key: String, display: String, appPath: String?) {
        if let path, let app = outermostApp(path) {
            return (app, appDisplayName(app), app)
        }
        if let path {
            return ("\(fallback).\(pid)", lastComponent(path), nil)
        }
        return ("\(fallback).\(pid)", fallback, nil)
    }

    static func sortedIDs(_ groups: [String: ExpectedGroup], hasRates: Bool) -> [String] {
        groups.keys.sorted { lhs, rhs in
            let left = groups[lhs]!
            let right = groups[rhs]!
            let leftRate = hasRates ? left.firstRate + left.secondRate : 0
            let rightRate = hasRates ? right.firstRate + right.secondRate : 0
            if leftRate != rightRate { return leftRate > rightRate }
            let leftTotal = left.totalFirst &+ left.totalSecond
            let rightTotal = right.totalFirst &+ right.totalSecond
            if leftTotal != rightTotal { return leftTotal > rightTotal }
            return lhs < rhs
        }
    }

    static func diskFailure(_ sample: FlowCase) -> String? {
        let current = diskReadings(sample.current)
        let origin = Date(timeIntervalSince1970: 50_000)
        let previous = sample.previous.map { (diskReadings($0), origin) }
        let paths = Dictionary(sample.current.compactMap { flow in
            flow.path.map { (flow.pid, $0) }
        }, uniquingKeysWith: { _, latest in latest })
        let snapshot = ProcessDiskIOSampler.snapshot(
            current: current,
            previous: previous,
            now: origin.addingTimeInterval(sample.dt),
            hiddenCount: sample.hidden,
            resolvePath: { paths[$0] }
        )
        return compareDisk(snapshot, sample)
    }

    static func diskReadings(_ flows: [Flow]) -> [Int32: ProcessDiskReading] {
        var readings: [Int32: ProcessDiskReading] = [:]
        for flow in flows {
            readings[flow.pid] = ProcessDiskReading(name: flow.name, startAbstime: flow.start,
                                                    readBytes: flow.first, writeBytes: flow.second)
        }
        return readings
    }

    static func compareDisk(_ snapshot: ProcessDiskIOSnapshot, _ sample: FlowCase) -> String? {
        let expected = referenceGroups(sample)
        if snapshot.hasRates != expected.hasRates { return "hasRates got=\(snapshot.hasRates) want=\(expected.hasRates)" }
        if snapshot.hiddenCount != sample.hidden { return "hidden got=\(snapshot.hiddenCount) want=\(sample.hidden)" }
        if snapshot.items.count != expected.groups.count {
            return "count got=\(snapshot.items.map(\.id)) want=\(Array(expected.groups.keys))"
        }
        let order = sortedIDs(expected.groups, hasRates: expected.hasRates)
        if snapshot.items.map(\.id) != order {
            return "order got=\(snapshot.items.map(\.id)) want=\(order)"
        }
        for item in snapshot.items {
            guard let group = expected.groups[item.id] else { return "unexpected id \(item.id)" }
            if item.processCount != group.count { return "\(item.id) count got=\(item.processCount) want=\(group.count)" }
            if item.totalReadBytes != group.totalFirst || item.totalWriteBytes != group.totalSecond {
                return "\(item.id) totals got=\(item.totalReadBytes),\(item.totalWriteBytes) want=\(group.totalFirst),\(group.totalSecond)"
            }
            if expected.hasRates {
                if item.readBytesPerSecond != group.firstRate || item.writeBytesPerSecond != group.secondRate {
                    return "\(item.id) rates got=\(String(describing: item.readBytesPerSecond)),\(String(describing: item.writeBytesPerSecond)) want=\(group.firstRate),\(group.secondRate)"
                }
            } else if item.readBytesPerSecond != nil || item.writeBytesPerSecond != nil {
                return "\(item.id) rates should be nil"
            }
            if !group.names.contains(item.name) { return "\(item.id) name \(item.name) not in \(group.names)" }
            if !group.paths.contains(where: { $0 == item.path }) { return "\(item.id) path \(item.path ?? "nil") not in max-rate set" }
            if item.appPath != group.appPath {
                return "\(item.id) appPath got=\(item.appPath ?? "nil") want=\(group.appPath ?? "nil")"
            }
        }
        return sortFailure(snapshot.items.map { ($0.id, $0.totalBytesPerSecond ?? 0, $0.totalBytes) })
    }

    static func networkFlowFailure(_ sample: FlowCase) -> String? {
        let origin = Date(timeIntervalSince1970: 50_000)
        let previous = sample.previous.map { (nettopRows($0), origin) }
        let paths = Dictionary(sample.current.compactMap { flow in
            flow.path.map { (flow.pid, $0) }
        }, uniquingKeysWith: { _, latest in latest })
        let snapshot = ProcessNetworkSampler.snapshot(
            current: nettopRows(sample.current),
            previous: previous,
            now: origin.addingTimeInterval(sample.dt),
            resolvePath: { paths[$0] }
        )
        let expected = referenceGroups(sample)
        if snapshot.hasRates != expected.hasRates { return "hasRates got=\(snapshot.hasRates) want=\(expected.hasRates)" }
        if snapshot.items.count != expected.groups.count {
            return "count got=\(snapshot.items.map(\.id)) want=\(Array(expected.groups.keys))"
        }
        let order = sortedIDs(expected.groups, hasRates: expected.hasRates)
        if snapshot.items.map(\.id) != order { return "order got=\(snapshot.items.map(\.id)) want=\(order)" }
        for item in snapshot.items {
            guard let group = expected.groups[item.id] else { return "unexpected id \(item.id)" }
            if item.processCount != group.count { return "\(item.id) count" }
            if item.totalInBytes != group.totalFirst || item.totalOutBytes != group.totalSecond { return "\(item.id) totals" }
            if expected.hasRates {
                if item.inBytesPerSecond != group.firstRate || item.outBytesPerSecond != group.secondRate {
                    return "\(item.id) rates got=\(String(describing: item.inBytesPerSecond)),\(String(describing: item.outBytesPerSecond)) want=\(group.firstRate),\(group.secondRate)"
                }
            } else if item.inBytesPerSecond != nil || item.outBytesPerSecond != nil {
                return "\(item.id) rates should be nil"
            }
            if !group.names.contains(item.name) { return "\(item.id) name" }
            if !group.paths.contains(where: { $0 == item.path }) { return "\(item.id) path" }
            if item.appPath != group.appPath { return "\(item.id) appPath" }
        }
        return sortFailure(snapshot.items.map { ($0.id, $0.totalBytesPerSecond ?? 0, $0.totalBytes) })
    }

    static func nettopRows(_ flows: [Flow]) -> [Int32: NettopRow] {
        var rows: [Int32: NettopRow] = [:]
        for flow in flows {
            rows[flow.pid] = NettopRow(name: flow.name, pid: flow.pid, inBytes: flow.first, outBytes: flow.second)
        }
        return rows
    }

    static func sortFailure(_ rows: [(id: String, rate: Double, total: UInt64)]) -> String? {
        for index in rows.indices.dropFirst() {
            let previous = rows[index - 1]
            let current = rows[index]
            if previous.rate != current.rate {
                if previous.rate < current.rate { return "sort rate \(previous.id) before \(current.id)" }
            } else if previous.total != current.total {
                if previous.total < current.total { return "sort total \(previous.id) before \(current.id)" }
            } else if previous.id > current.id {
                return "sort id \(previous.id) before \(current.id)"
            }
        }
        return nil
    }

    // MARK: - GPU

    struct GPURow: Equatable, CustomStringConvertible {
        var pid: Int32
        var before: UInt64?
        var after: UInt64
        var description: String { "\(pid):\(before.map(String.init) ?? "-")>\(after)" }
    }

    struct GPUCase {
        var elapsed: UInt64
        var rows: [GPURow]
    }

    static func gpuCase(_ rng: inout RNG) -> GPUCase {
        let count = rng.int(6)
        var rows: [GPURow] = []
        for index in 0..<count {
            let before = UInt64(rng.int(2_000))
            let mode = rng.int(4)
            let after: UInt64
            let includeBefore: Bool
            switch mode {
            case 0:
                includeBefore = true
                after = before + UInt64(rng.int(3_000))
            case 1:
                includeBefore = true
                after = before > 0 ? before - 1 : 0
            case 2:
                includeBefore = false
                after = UInt64(rng.int(3_000))
            default:
                includeBefore = true
                after = before
            }
            rows.append(GPURow(pid: Int32(index + 1), before: includeBefore ? before : nil, after: after))
        }
        let elapsed: UInt64 = rng.chance(1, 6) ? 0 : UInt64(1 + rng.int(1_000))
        return GPUCase(elapsed: elapsed, rows: rows)
    }

    static func shrinkGPU(_ sample: GPUCase) -> [GPUCase] {
        var candidates: [GPUCase] = []
        if !sample.rows.isEmpty {
            var dropped = sample
            dropped.rows.removeLast()
            candidates.append(dropped)
        }
        if sample.elapsed != 1_000 {
            var elapsed = sample
            elapsed.elapsed = 1_000
            candidates.append(elapsed)
        }
        if sample.elapsed != 0 {
            var zero = sample
            zero.elapsed = 0
            candidates.append(zero)
        }
        return candidates
    }

    static func gpuShares(_ sample: GPUCase) -> [(pid: Int32, share: Double)] {
        guard sample.elapsed > 0 else { return [] }
        let shares = sample.rows.compactMap { row -> (Int32, Double)? in
            guard let before = row.before, row.after > before else { return nil }
            return (row.pid, min(Double(row.after - before) / Double(sample.elapsed), 1))
        }
        return shares
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map { (pid: $0.0, share: $0.1) }
    }

    static func gpuFailure(_ sample: GPUCase) -> String? {
        var previous: [Int32: UInt64] = [:]
        var current: [Int32: UInt64] = [:]
        for row in sample.rows {
            if let before = row.before { previous[row.pid] = before }
            current[row.pid] = row.after
        }
        let got = GPUProcessSampler.usage(previous: previous, current: current, elapsedNanos: sample.elapsed)
        let want = gpuShares(sample)
        guard got.count == want.count else { return "count got=\(got) want=\(want)" }
        for (lhs, rhs) in zip(got, want) {
            if lhs.pid != rhs.pid || lhs.share != rhs.share {
                return "got=\(got) want=\(want)"
            }
        }
        return nil
    }

    // MARK: - Energy units

    static func unit(_ rng: inout RNG) -> String {
        let known = ["mJ", "uJ", "µJ", "nJ", "", "MJ", "uj", "μJ", " J", "nJ ", "kJ", "mW"]
        if rng.chance(2, 3) { return known[rng.int(known.count)] }
        let alphabet = Array("abcMJUuµnjkW ")
        let count = rng.int(4)
        return String((0..<count).map { _ in alphabet[rng.int(alphabet.count)] })
    }

    static func shrinkUnit(_ unit: String) -> [String] {
        var candidates = ["", "mJ", "uJ", "µJ", "nJ", "x"]
        if unit.count > 1 { candidates.append(String(unit.dropLast())) }
        return candidates.filter { $0 != unit }
    }

    static func energyDivisor(_ unit: String) -> Double {
        switch unit {
        case "mJ": 1e3
        case "uJ", "µJ": 1e6
        case "nJ": 1e9
        default: 1e3
        }
    }
}
