import Foundation
import IOKit.ps

/// macOS 自己的配件電源清單，和 `pmset -g accps` 印出來的是同一份資料。
///
/// 第三方藍牙耳機（Audio-Technica、Redmi 等）不會在 `system_profiler` 的藍牙輸出裡帶電量，
/// 但 macOS 透過 HFP 拿到電量後會放進 accessory power sources，並附上充電狀態。
/// 所以這裡的數字最接近系統自己顯示的電量，也是耳機唯一穩定的來源。
/// 這份資料沒有序號或 MAC，只能靠名稱對回其他來源。
///
/// 只收耳機：鍵盤、滑鼠、觸控板已經有 IORegistry／HID／HID++ 來源，再讀一份只會冒著
/// 同名重複列的風險，對畫面上看得到的資訊沒有幫助。已離線（`Is Present` 為 0）的來源
/// 不建立列，避免配件拔掉後還留著上一次的電量。
public final class AccessoryPowerSourceReader: @unchecked Sendable {
    public static let shared = AccessoryPowerSourceReader()

    public init() {}

    /// 每次呼叫都重新查；這個查詢是 IOKit 的快照，沒有慢指令，不需要快取。
    public func readings() -> [AccessoryBatteryReading] {
        Self.queryAll()
    }

    // MARK: - 解析（純函式，測試直接驗證）

    /// 把 accessory power source 的屬性字典組成配件讀數。
    /// 同一台裝置的左右耳與充電盒是分開的來源，名稱相同時視為同一台：
    /// 整機電量取左右耳較低者（充電盒不列入），部件另外保留；只有充電盒的來源不建立列。
    static func readings(from sources: [[String: Any]]) -> [AccessoryBatteryReading] {
        var parts: [Part] = []
        for source in sources {
            guard let part = part(from: source), part.kind == .headphones else { continue }
            parts.append(part)
        }

        var order: [String] = []
        var groups: [String: [Part]] = [:]
        for part in parts {
            let key = part.name.lowercased()
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(part)
        }
        return order.compactMap { key in
            guard let group = groups[key] else { return nil }
            return reading(group)
        }
    }

    private struct Part {
        let name: String
        let kind: AccessoryBatteryReading.Kind
        /// nil 代表單一電池（`Part Identifier` 不是左右耳或充電盒）。
        let component: AccessoryBatteryReading.Component.ID?
        let charge: Double
        let isCharging: Bool
    }

    private static func reading(_ parts: [Part]) -> AccessoryBatteryReading? {
        guard let first = parts.first else { return nil }
        let buds = parts.filter { $0.component == .left || $0.component == .right }
        let single = parts.first { $0.component == nil }

        let charge: Double
        if !buds.isEmpty {
            charge = buds.map(\.charge).min() ?? 0
        } else if let single {
            charge = single.charge
        } else {
            // 只有充電盒：它描述的是盒子，不是耳機當下的電量。
            return nil
        }
        // 耳機充電與否只看耳機本體；盒子在充電不代表耳機在充電。
        let charging = buds.isEmpty
            ? (single?.isCharging ?? false)
            : buds.contains { $0.isCharging }
        let components = parts.compactMap { part -> AccessoryBatteryReading.Component? in
            part.component.map { AccessoryBatteryReading.Component(id: $0, charge: part.charge) }
        }
        return AccessoryBatteryReading(
            id: "ps:\(first.kind.rawValue):\(first.name.lowercased())",
            name: first.name,
            kind: first.kind,
            charge: charge,
            // 只有一個部件時不畫成分 pill；那只是同一顆電池的另一種寫法。
            components: components.count > 1 ? components : [],
            isCharging: charging
        )
    }

    private static func part(from source: [String: Any]) -> Part? {
        guard string(source["Type"]) == "Accessory Source",
              string(source["Transport Type"]) == "Bluetooth",
              isPresent(source["Is Present"]),
              let name = string(source["Name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty,
              let charge = charge(current: source["Current Capacity"], capacity: source["Max Capacity"])
        else { return nil }

        let part = (string(source["Part Identifier"]) ?? "").lowercased()
        let component: AccessoryBatteryReading.Component.ID? = if part.contains("left") {
            .left
        } else if part.contains("right") {
            .right
        } else if part.contains("case") {
            .chargingCase
        } else {
            nil
        }
        return Part(
            name: name,
            kind: kind(category: string(source["Accessory Category"]) ?? "", name: name),
            component: component,
            charge: charge,
            isCharging: isCharging(source["Is Charging"])
        )
    }

    /// `Current Capacity ÷ Max Capacity`，兩者都以裝置自己的刻度回報（可能是 0–100 或格數）。
    private static func charge(current: Any?, capacity: Any?) -> Double? {
        guard let current = number(current), current.isFinite, current >= 0 else { return nil }
        let maximum = number(capacity) ?? 100
        guard maximum.isFinite, maximum > 0 else { return nil }
        return min(max(current / maximum, 0), 1)
    }

    private static func kind(category: String, name: String) -> AccessoryBatteryReading.Kind {
        switch category.lowercased() {
        case "keyboard": .keyboard
        case "mouse": .mouse
        case "trackpad": .trackpad
        case "headphone", "headphones", "headset", "headsets",
             "earphone", "earphones", "earbud", "earbuds": .headphones
        default: kindFromName(name)
        }
    }

    private static func kindFromName(_ name: String) -> AccessoryBatteryReading.Kind {
        let text = name.lowercased()
        if text.contains("keyboard") { return .keyboard }
        if text.contains("trackpad") { return .trackpad }
        if text.contains("mouse") { return .mouse }
        if text.contains("headphone") || text.contains("headset") || text.contains("buds")
            || text.contains("airpods") || text.contains("earbud") {
            return .headphones
        }
        return .other
    }

    private static func isCharging(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return ["1", "true", "yes"].contains(text.lowercased()) }
        return false
    }

    /// `Is Present` 明確為 0／false 的來源描述的是已離線的裝置，不再建立列；
    /// 鍵不存在（較舊的系統）時視為在線，不因此漏掉配件。
    private static func isPresent(_ value: Any?) -> Bool {
        switch value {
        case nil: return true
        case let number as NSNumber: return number.boolValue
        case let text as String: return !["0", "false", "no"].contains(text.lowercased())
        default: return true
        }
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        return nil
    }

    // MARK: - IOKit

    private typealias CopyPowerSourcesByType = @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// `IOPSCopyPowerSourcesByType` 不在公開標頭，`kIOPSTypeAccessories` 是 4。
    /// 執行時才解析符號，未來 macOS 拿掉它只會少這個來源，不會讓 App 起不來。
    private static let copyPowerSourcesByType: CopyPowerSourcesByType? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") else {
            return nil
        }
        return unsafeBitCast(symbol, to: CopyPowerSourcesByType.self)
    }()

    private static func queryAll() -> [AccessoryBatteryReading] {
        guard let copy = copyPowerSourcesByType,
              let sources = copy(4)?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        return readings(from: sources)
    }
}
