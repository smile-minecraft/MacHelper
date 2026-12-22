import Darwin
import Foundation
import IOKit

/// 已連線配件的一筆電量讀數。只有至少找到一個電量來源時才會產生。
public struct AccessoryBatteryReading: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let kind: Kind
    /// 0...1
    public let charge: Double
    /// 依 left、right、chargingCase 的固定順序排列。
    public let components: [Component]
    public let isCharging: Bool

    public enum Kind: String, Sendable, Codable, CaseIterable {
        case keyboard, mouse, trackpad, headphones, other
    }

    public struct Component: Sendable, Hashable, Identifiable {
        public enum ID: String, Sendable, Codable, CaseIterable {
            case left, right, chargingCase
        }

        public let id: ID
        /// 0...1
        public let charge: Double

        public init(id: ID, charge: Double) {
            self.id = id
            self.charge = Self.clamp(charge)
        }

        private static func clamp(_ value: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(value, 0), 1)
        }
    }

    public init(
        id: String,
        name: String,
        kind: Kind,
        charge: Double,
        components: [Component] = [],
        isCharging: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.charge = Self.clamp(charge)
        // 不同來源回報的元件順序不一定一致，統一排序讓輸出與順序無關。
        let order = Component.ID.allCases
        self.components = components.sorted { a, b in
            let ai = order.firstIndex(of: a.id) ?? order.count
            let bi = order.firstIndex(of: b.id) ?? order.count
            return ai < bi
        }
        self.isCharging = isCharging
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

/// 每呼叫一次都重新讀 IORegistry 與 macOS 配件電源來源；system_profiler 最多每 60 秒跑一次；
/// HID Battery Strength 與 HID++ 結果由各自的來源快取（約 45 秒）並在背景重查，回傳永遠是快取值。
/// 共用狀態都用 NSLock 保護，呼叫端可以放心從背景執行緒呼叫。
public final class AccessoryBatterySampler: @unchecked Sendable {
    static let profilerCacheInterval: TimeInterval = 60
    /// How long one IORegistry HID scan stays fresh. The four-class sweep used to run on every
    /// sample; the properties cannot change faster than this interval matters.
    static let hidPropertiesCacheInterval: TimeInterval = 15
    /// Hard deadline for one `system_profiler` run. A hung child must never block the sampler
    /// (or hold its lock) forever.
    static let profilerTimeout: TimeInterval = 15

    private let lock = NSLock()
    private let profilerOutput: @Sendable () -> Data?
    private let now: @Sendable () -> Date
    private let hidProperties: @Sendable () -> [[String: Any]]
    private let hidBattery: @Sendable () -> [AccessoryBatteryReading]
    private let hidpp: @Sendable () -> [AccessoryBatteryReading]
    private let powerSources: @Sendable () -> [AccessoryBatteryReading]
    private var cachedProfilerJSON: Data?
    private var cachedAt: Date?
    /// True while a background queue is already refreshing the profiler output, so concurrent
    /// samples return the stale cache instead of piling up duplicate runs.
    private var profilerRefreshInFlight = false
    /// Last HID properties scan and when it ran (the injected clock's time).
    private var cachedHIDProperties: [[String: Any]] = []
    private var cachedHIDAt: Date?
    /// Dedicated queue for the slow, potentially hanging `system_profiler` call. Running it
    /// here keeps `sample()` (and its lock) free of the child process entirely.
    private let profilerQueue = DispatchQueue(label: "accessory-battery.profiler", qos: .utility)

    public convenience init() {
        self.init(
            profilerOutput: Self.runSystemProfiler,
            now: Date.init,
            hidProperties: Self.readHIDProperties,
            hidBattery: { HIDBatteryReader.shared.readings() },
            hidpp: { LogitechHIDPPSampler.shared.readings() },
            powerSources: { AccessoryPowerSourceReader.shared.readings() }
        )
    }

    /// 注入點：測試用它提供假的 profiler 輸出、時鐘、IORegistry properties 與 USB/HID++ 電量，不碰真的系統指令。
    init(
        profilerOutput: @escaping @Sendable () -> Data?,
        now: @escaping @Sendable () -> Date = Date.init,
        hidProperties: @escaping @Sendable () -> [[String: Any]] = { AccessoryBatterySampler.readHIDProperties() },
        hidBattery: @escaping @Sendable () -> [AccessoryBatteryReading] = { [] },
        hidpp: @escaping @Sendable () -> [AccessoryBatteryReading] = { [] },
        powerSources: @escaping @Sendable () -> [AccessoryBatteryReading] = { [] }
    ) {
        self.profilerOutput = profilerOutput
        self.now = now
        self.hidProperties = hidProperties
        self.hidBattery = hidBattery
        self.hidpp = hidpp
        self.powerSources = powerSources
    }

    public func sample() -> [AccessoryBatteryReading] {
        // HID properties are cached for a few seconds (the IORegistry sweep is the expensive
        // part); the profiler runs on a background queue and only its cached result is read
        // here, so a slow or hung system_profiler can never block sample() or hold the lock.
        let hid = cachedHIDPropertiesIfFresh()
        let profilerJSON = cachedProfilerJSONIfFreshOrScheduleRefresh()
        return Self.readings(hidProperties: hid, profilerJSON: profilerJSON,
                             hidBattery: hidBattery(), hidpp: hidpp(), powerSources: powerSources())
    }

    /// Returns the cached HID properties while fresh; otherwise rescans outside the lock and
    /// publishes the result. The scan itself is synchronous IORegistry work on the caller's
    /// thread — only the cache bookkeeping needs the lock.
    private func cachedHIDPropertiesIfFresh() -> [[String: Any]] {
        let date = now()
        let fresh = lock.withLock { () -> [[String: Any]]? in
            guard let cachedHIDAt, date.timeIntervalSince(cachedHIDAt) < Self.hidPropertiesCacheInterval else { return nil }
            return cachedHIDProperties
        }
        if let fresh { return fresh }
        let scanned = hidProperties()
        lock.withLock {
            cachedHIDProperties = scanned
            cachedHIDAt = date
        }
        return scanned
    }

    /// Returns the cached profiler JSON (possibly stale, or nil before the first run finishes)
    /// and schedules a background refresh when the cache is stale and none is in flight.
    /// The lock only guards the cache fields and the in-flight flag — never the child process.
    private func cachedProfilerJSONIfFreshOrScheduleRefresh() -> Data? {
        let date = now()
        return lock.withLock { () -> Data? in
            if let cachedAt, date.timeIntervalSince(cachedAt) < Self.profilerCacheInterval {
                return cachedProfilerJSON
            }
            guard !profilerRefreshInFlight else { return cachedProfilerJSON }
            profilerRefreshInFlight = true
            profilerQueue.async { [self] in
                let output = profilerOutput()
                lock.withLock {
                    cachedProfilerJSON = output
                    cachedAt = date
                    profilerRefreshInFlight = false
                }
            }
            return cachedProfilerJSON
        }
    }

    /// Test hook: waits (bounded) for any in-flight background profiler refresh to publish its
    /// result, so a test can assert the refreshed cache without polling wall-clock sleeps.
    func waitForProfilerRefresh(timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !lock.withLock({ profilerRefreshInFlight }) { return true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return !lock.withLock { profilerRefreshInFlight }
    }

    private static func runSystemProfiler() -> Data? {
        runSystemProfiler(executable: URL(fileURLWithPath: "/usr/sbin/system_profiler"),
                          arguments: ["SPBluetoothDataType", "-json"],
                          timeout: profilerTimeout)
    }

    /// Runs a short-lived helper with a hard deadline. Draining stdout and waiting for the exit
    /// each run on a thread of their own, never on the global dispatch pool: a full pipe cannot
    /// wedge the child, and a crowded pool (parallel tests, a busy app) is not what decides
    /// whether the child's end is noticed. On timeout the child is terminated (SIGKILL if it
    /// ignores SIGTERM) and the read end is closed so a grandchild inheriting the pipe cannot
    /// keep the reader blocked forever.
    ///
    /// Time bound, readable from the code below: the caller waits at most `timeout`, then 2 s for
    /// the exit after SIGTERM and 2 s after SIGKILL, and the reader has left by `timeout` + 0.5 s
    /// (its deadline) + one 100 ms poll slice — a worst case of `timeout` + 4.1 s, and a child
    /// that exits in time costs its own lifetime plus that bounded drain.
    static func runSystemProfiler(executable: URL, arguments: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let run = ProfilerRun(pid: process.processIdentifier)
        // 先讀完 stdout，再等待結束。直接 wait 再讀，pipe 滿了會讓子行程卡住。
        // The reader polls in short slices and stops at the end of the output, at its own
        // deadline, or once the child is gone, so it always leaves and closes the read end.
        let dataBox = MutableDataBox()
        let readDone = DispatchSemaphore(value: 0)
        let reader = Thread {
            dataBox.set(run.drain(stdout.fileHandleForReading, deadline: .now() + timeout + 0.5) ?? Data())
            readDone.signal()
        }
        reader.name = "accessory-profiler stdout"
        reader.start()

        // Process.waitUntilExit() has no timeout variant; the reaper's own thread reports the
        // exit, so the deadline below is observed whatever the global dispatch pool is doing.
        let reaper = Thread {
            process.waitUntilExit()
            run.markExited()
        }
        reaper.name = "accessory-profiler exit"
        reaper.start()

        guard run.waitForExit(timeout: timeout) else {
            // Deadline hit: terminate, escalate to SIGKILL if the child ignores it, then wait
            // for the reader so a grandchild holding the pipe cannot outlive the call.
            process.terminate()
            if !run.waitForExit(timeout: 2) {
                kill(run.pid, SIGKILL)
                _ = run.waitForExit(timeout: 2)
            }
            _ = readDone.wait(timeout: .now() + 2)
            return nil
        }
        _ = readDone.wait(timeout: .now() + 2)
        let data = dataBox.value
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }

    private static func readHIDProperties() -> [[String: Any]] {
        let classes = [
            "AppleDeviceManagementHIDEventService",
            "AppleHSBluetoothDevice",
            "BNBMouseDevice",
            "BNBTrackpadDevice",
        ]
        var result: [[String: Any]] = []
        for className in classes {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS
            else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                var raw: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      var properties = raw?.takeRetainedValue() as? [String: Any]
                else { continue }
                // 把 class 名稱放進 dictionary，讓 parseHID 能判斷 kind。
                properties["IOClass"] = className
                result.append(properties)
            }
        }
        return result
    }
}

// MARK: - 解析

extension AccessoryBatterySampler {
    /// 合併五條來源：同 id 以 IORegistry 的名稱、電量與充電狀態為基準，HID++、HID Battery
    /// Strength 依序補上；profiler 只補 components。macOS 的配件電源來源（`pmset -g accps`
    /// 同一份資料）沒有 MAC，靠名稱對回同一台裝置：對上時採用它的電量與充電狀態（那是系統
    /// 自己顯示的數字，即使其他來源說正在充電也以它為準），名稱與 kind 保留，既有部件補上
    /// 系統沒有回報的部分——只有系統給單一電量時，卡片上的整機數字是系統的，部件仍是其他
    /// 來源最近一次讀到的值；對不上就新增一列。
    /// 最後依電量由低到高、名稱排序。
    static func readings(
        hidProperties: [[String: Any]],
        profilerJSON: Data?,
        hidBattery: [AccessoryBatteryReading] = [],
        hidpp: [AccessoryBatteryReading] = [],
        powerSources: [AccessoryBatteryReading] = []
    ) -> [AccessoryBatteryReading] {
        let hid = parseHID(hidProperties)
        let profiler = profilerJSON.flatMap(parseProfiler) ?? []

        var merged: [String: AccessoryBatteryReading] = [:]
        var order: [String] = []

        // HID 先進場基準；同 id 的 profiler 只補元件，不覆蓋 IORegistry 的名稱、電量與充電狀態。
        for reading in hid where merged[reading.id] == nil {
            merged[reading.id] = reading
            order.append(reading.id)
        }
        // HID++ 接在後面：資訊量比標準 HID 豐富（有名稱與充電狀態），但不影響 IORegistry 的優先權。
        for reading in hidpp where merged[reading.id] == nil {
            merged[reading.id] = reading
            order.append(reading.id)
        }
        for reading in hidBattery where merged[reading.id] == nil {
            merged[reading.id] = reading
            order.append(reading.id)
        }
        for reading in profiler {
            if let existing = merged[reading.id] {
                merged[reading.id] = AccessoryBatteryReading(
                    id: existing.id,
                    name: existing.name,
                    kind: existing.kind,
                    charge: existing.charge,
                    components: mergeComponents(existing.components, reading.components),
                    isCharging: existing.isCharging
                )
            } else {
                merged[reading.id] = reading
                order.append(reading.id)
            }
        }
        // macOS 的電源來源最後進場：它能讀到 system_profiler 沒有的藍牙耳機，而且電量與
        // 充電狀態就是系統自己顯示的值，所以對上同一台裝置時以它為準。
        for reading in powerSources {
            let name = normalizedName(reading.name)
            guard let index = order.firstIndex(where: { normalizedName(merged[$0]?.name ?? "") == name }) else {
                merged[reading.id] = reading
                order.append(reading.id)
                continue
            }
            let existing = merged[order[index]]
            merged[order[index]] = AccessoryBatteryReading(
                id: existing?.id ?? reading.id,
                name: existing?.name ?? reading.name,
                kind: existing?.kind ?? reading.kind,
                charge: reading.charge,
                components: mergeComponents(reading.components, existing?.components ?? []),
                isCharging: reading.isCharging
            )
        }

        return order.compactMap { merged[$0] }.sorted {
            if $0.charge != $1.charge { return $0.charge < $1.charge }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id < $1.id
        }
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 同一 id 時，先出現的元件優先；兩邊都有的元件保留先出現的電量。
    private static func mergeComponents(
        _ lhs: [AccessoryBatteryReading.Component],
        _ rhs: [AccessoryBatteryReading.Component]
    ) -> [AccessoryBatteryReading.Component] {
        var byID: [AccessoryBatteryReading.Component.ID: AccessoryBatteryReading.Component] = [:]
        for component in lhs + rhs where byID[component.id] == nil {
            byID[component.id] = component
        }
        let order = AccessoryBatteryReading.Component.ID.allCases
        return order.compactMap { byID[$0] }
    }

    static func parseHID(_ properties: [[String: Any]]) -> [AccessoryBatteryReading] {
        var result: [AccessoryBatteryReading] = []
        var seen = Set<String>()
        for entry in properties {
            let className = string(entry["IOClass"]) ?? ""
            guard let charge = percent(entry["BatteryPercent"]) else { continue }
            let name = string(entry["Product"]) ?? string(entry["DeviceName"]) ?? string(entry["Name"]) ?? "Accessory"
            let kind = hidKind(className: className, name: name)
            let address = string(entry["DeviceAddress"])?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let id = address.flatMap { $0.isEmpty ? nil : $0 } ?? "\(kind.rawValue):\(name.lowercased())"
            guard seen.insert(id).inserted else { continue }
            let charging = isHIDCharging(status: entry["BatteryStatus"], flags: entry["BatteryStatusFlags"])
            result.append(AccessoryBatteryReading(
                id: id, name: name, kind: kind, charge: charge, isCharging: charging
            ))
        }
        return result
    }

    /// BatteryStatus 為 "Charging"，或 BatteryStatusFlags 的 charging bit (1 << 1 = 2) 設定時才算充電。
    /// 其他旗標的意義沒有官方文件，不猜。
    private static func isHIDCharging(status: Any?, flags: Any?) -> Bool {
        if let status = string(status), status.lowercased() == "charging" { return true }
        if let number = flags as? NSNumber, number.intValue & (1 << 1) != 0 { return true }
        return false
    }

    private static func hidKind(className: String, name: String) -> AccessoryBatteryReading.Kind {
        let text = "\(className) \(name)".lowercased()
        if text.contains("keyboard") { return .keyboard }
        if text.contains("trackpad") { return .trackpad }
        if text.contains("mouse") { return .mouse }
        if text.contains("headphones") || text.contains("headset") || text.contains("airpods") { return .headphones }
        return .other
    }

    static func parseProfiler(_ data: Data) -> [AccessoryBatteryReading] {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let top = root as? [String: Any],
              let bluetooth = top["SPBluetoothDataType"] as? [[String: Any]],
              let first = bluetooth.first
        else { return [] }

        let devices = first["device_connected"]
        var entries: [[String: Any]] = []
        if let array = devices as? [[String: Any]] {
            for item in array {
                // 每個元素通常是「裝置名稱 -> 屬性字典」。
                if let named = item as? [String: [String: Any]] {
                    for (name, var attributes) in named {
                        if attributes["device_name"] == nil { attributes["device_name"] = name }
                        entries.append(attributes)
                    }
                } else {
                    // 元素若不是「名稱 -> 屬性」的形狀，就當作一般的屬性字典。
                    entries.append(item)
                }
            }
        } else if let dictionary = devices as? [String: Any] {
            if let nested = dictionary as? [String: [String: Any]] {
                for (name, attributes) in nested {
                    var attributes = attributes
                    if attributes["device_name"] == nil { attributes["device_name"] = name }
                    entries.append(attributes)
                }
            } else {
                entries.append(dictionary)
            }
        }
        guard !entries.isEmpty else { return [] }

        var result: [AccessoryBatteryReading] = []
        var seen = Set<String>()
        for entry in entries {
            var components: [AccessoryBatteryReading.Component] = []
            if let left = percent(entry["device_batteryLevelLeft"]) {
                components.append(AccessoryBatteryReading.Component(id: .left, charge: left))
            }
            if let right = percent(entry["device_batteryLevelRight"]) {
                components.append(AccessoryBatteryReading.Component(id: .right, charge: right))
            }
            if let caseLevel = percent(entry["device_batteryLevelCase"]) {
                components.append(AccessoryBatteryReading.Component(id: .chargingCase, charge: caseLevel))
            }

            let main = percent(entry["device_batteryLevelMain"]) ?? percent(entry["device_batteryLevel"])
            // 只有左右耳代表耳機本體；充電盒的電量不能當整機電量，否則盒子滿電、
            // 耳機快沒電時會顯示一個偏高的錯誤百分比。
            let buds = components.filter { $0.id == .left || $0.id == .right }
            let charge = main ?? buds.map(\.charge).min()
                ?? components.first(where: { $0.id == .chargingCase })?.charge
            guard let charge else { continue }

            let name = string(entry["device_name"]) ?? "Accessory"
            let kind = profilerKind(minorType: string(entry["device_minorType"]), name: name)
            let address = string(entry["device_address"])?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let id = address.flatMap { $0.isEmpty ? nil : $0 } ?? "\(kind.rawValue):\(name.lowercased())"
            guard seen.insert(id).inserted else { continue }
            result.append(AccessoryBatteryReading(
                id: id, name: name, kind: kind, charge: charge, components: components
            ))
        }
        return result
    }

    private static func profilerKind(minorType: String?, name: String) -> AccessoryBatteryReading.Kind {
        switch minorType?.lowercased() ?? "" {
        case "keyboard": return .keyboard
        case "mouse": return .mouse
        case "trackpad": return .trackpad
        case "headphones", "headset": return .headphones
        default: break
        }
        let text = name.lowercased()
        if text.contains("airpods") || text.contains("headphones") || text.contains("headset") || text.contains("buds") {
            return .headphones
        }
        return .other
    }

    /// 外部資料可能是 "82%"、"82"、82 或 82.0。只接受 0...100 的有限值。
    private static func percent(_ value: Any?) -> Double? {
        var raw: Double?
        if let number = value as? NSNumber {
            raw = number.doubleValue
        } else if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = trimmed.hasSuffix("%")
                ? String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                : trimmed
            raw = Double(cleaned)
        }
        guard let raw, raw.isFinite, raw >= 0, raw <= 100 else { return nil }
        return raw / 100
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        return nil
    }
}

private final class MutableDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    var value: Data { lock.withLock { storage } }
    func set(_ data: Data) { lock.withLock { storage = data } }
}

/// What one `system_profiler` run shares between its reader and its reaper: whether the child
/// has ended, and a semaphore that reports it. The wait stays on the calling thread, so no
/// dispatch worker is needed to observe the child's end.
private final class ProfilerRun: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var exited = false
    private let exitedSignal = DispatchSemaphore(value: 0)

    init(pid: pid_t) { self.pid = pid }

    var hasExited: Bool { lock.withLock { exited } }

    /// Called on the reaper thread once `waitUntilExit` has returned.
    func markExited() {
        lock.withLock { exited = true }
        exitedSignal.signal()
    }

    /// Waits at most `timeout` for the exit. A signal that arrives before the wait is kept by
    /// the semaphore, so an early exit is never missed.
    func waitForExit(timeout: TimeInterval) -> Bool {
        if exitedSignal.wait(timeout: .now() + timeout) == .success { return true }
        return hasExited
    }

    /// Reads the child's stdout in 100 ms poll slices: stops at the end of the output, when the
    /// child is gone and nothing more arrives, or at `deadline` (nil: what was read is not the
    /// whole answer). The read end is closed on the way out, so no descriptor outlives the run.
    func drain(_ handle: FileHandle, deadline: DispatchTime) -> Data? {
        let fd = handle.fileDescriptor
        defer { try? handle.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                // Nothing arrived for 100 ms. Everything a finished child printed has already
                // been read; only a helper of its own could still hold the write end open.
                if hasExited { break }
                if DispatchTime.now() >= deadline { return nil }
                continue
            }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                if DispatchTime.now() >= deadline { return nil }
                continue
            }
            if count == 0 { break }                                // every writer is gone
            if errno == EINTR || errno == EAGAIN { continue }
            break
        }
        return data
    }
}
