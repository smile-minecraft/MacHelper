import CSystemBridge
import Foundation
import SMCKit

public struct TemperatureReading: Sendable, Hashable, Codable, Identifiable {
    public enum Category: String, Sendable, Codable { case cpu, gpu, memory, battery, storage, other }
    public var id: String { name }
    public let name: String
    public let celsius: Double
    public let category: Category
}

/// Reads Apple Silicon temperature sensors through the private IOHIDEventSystem API.
/// No privileges required.
public final class HIDTemperatureSensors: @unchecked Sendable {
    private let client: IOHIDEventSystemClient
    private let lock = NSLock()
    /// A sensor's name and category never change while it is present. Reading the property in
    /// every round was most of the cost; the entry is keyed by the sensor's registry ID, which
    /// identifies it across calls. The event system hands back a service object it owns, so the
    /// object's address says nothing about which sensor it is: it can be recycled for another.
    private var cached: [UInt64: (name: String, category: TemperatureReading.Category)] = [:]

    public init?() {
        let matching: [String: Int] = [
            "PrimaryUsagePage": Int(MH_HID_USAGE_PAGE_APPLE_VENDOR),
            "PrimaryUsage": Int(MH_HID_USAGE_TEMPERATURE_SENSOR),
        ]
        // The default client works in a user session; a root daemon may need an explicit
        // "monitor" client. Use the first one that actually exposes sensors.
        let candidates: [() -> IOHIDEventSystemClient?] = [
            { IOHIDEventSystemClientCreate(kCFAllocatorDefault) },
            { IOHIDEventSystemClientCreateWithType(kCFAllocatorDefault, 1, nil) },
        ]
        for make in candidates {
            guard let c = make() else { continue }
            _ = IOHIDEventSystemClientSetMatching(c, matching as CFDictionary)
            if let services = IOHIDEventSystemClientCopyServices(c) as? [IOHIDServiceClient], !services.isEmpty {
                client = c
                return
            }
        }
        return nil
    }

    public func read() -> [TemperatureReading] {
        lock.withLock {
            guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return [] }
            var result: [TemperatureReading] = []
            var present: Set<UInt64> = []
            present.reserveCapacity(services.count)
            for service in services {
                guard let event = IOHIDServiceClientCopyEvent(service, Int64(MH_HID_EVENT_TYPE_TEMPERATURE), 0, 0)
                else { continue }
                let value = IOHIDEventGetFloatValue(event, Int32(MH_HID_EVENT_FIELD_TEMPERATURE))
                guard let celsius = SMCThermal.celsius(value) else { continue }
                // A sensor without a registry ID cannot be cached safely; it is read every round.
                let key = Self.registryID(service)
                if let key { present.insert(key) }
                let name: String, category: TemperatureReading.Category
                if let key, let known = cached[key] {
                    (name, category) = known
                } else {
                    guard let product = IOHIDServiceClientCopyProperty(service, "Product" as CFString) as? String
                    else { continue }
                    name = product
                    category = Self.categorize(product)
                    if let key { cached[key] = (name, category) }
                }
                result.append(TemperatureReading(name: name, celsius: celsius, category: category))
            }
            if cached.count > present.count {
                cached = cached.filter { present.contains($0.key) }
            }
            // Several sensors can share a name; keep the hottest.
            var merged: [String: TemperatureReading] = [:]
            merged.reserveCapacity(result.count)
            for reading in result {
                if let existing = merged[reading.name], existing.celsius >= reading.celsius { continue }
                merged[reading.name] = reading
            }
            return merged.values.sorted { $0.name < $1.name }
        }
    }

    /// The registry IDs of the sensors this client currently reports. The event system hands
    /// back a service object it owns, so the object's address says nothing about which sensor it
    /// is; the registry ID does.
    var serviceRegistryKeys: Set<UInt64> {
        lock.withLock {
            guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return [] }
            return Set(services.compactMap(Self.registryID))
        }
    }

    /// The keys the name cache holds. A test checks they are the sensors' registry IDs, so a
    /// recycled service address can never answer with another sensor's name.
    var cachedSensorKeys: Set<UInt64> {
        lock.withLock { Set(cached.keys) }
    }

    /// The sensor's registry ID, or nil when the event system does not report one.
    static func registryID(_ service: IOHIDServiceClient) -> UInt64? {
        (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value
    }

    static func categorize(_ name: String) -> TemperatureReading.Category {
        let n = name.lowercased()
        // Apple Silicon names: "PMU tdie1" (SoC die), "PMU tdev1", "gas gauge battery", "NAND CH0 temp"
        if n.contains("gpu") { return .gpu }
        if n.contains("battery") || n.contains("gas gauge") { return .battery }
        if n.contains("nand") || n.contains("ssd") { return .storage }
        if n.contains("tdie") || n.contains("cpu") || n.contains("soc") { return .cpu }
        return .other
    }
}

/// SMC-based temperatures. On Intel this is the only source; on Apple Silicon it supplements HID
/// with per-cluster CPU/GPU keys whose names vary per chip, so we discover them by prefix.
public enum SMCTemperatures {
    public static func read(_ smc: SMC, keys: [FourCC]) -> [TemperatureReading] {
        keys.compactMap { key in
            guard let celsius = SMCThermal.celsius(try? smc.readDouble(key)) else { return nil }
            return TemperatureReading(name: key.description, celsius: celsius, category: category(for: key))
        }
    }

    /// All `T…` keys that currently decode to a plausible temperature.
    public static func discoverKeys(_ smc: SMC) -> [FourCC] {
        guard let keys = try? smc.allKeys() else { return [] }
        return keys.filter { key in
            guard key.description.hasPrefix("T"),
                  let info = try? smc.keyInfo(key),
                  ["flt ", "sp78", "fpe2", "ioft"].contains(info.type.description),
                  let v = try? smc.readDouble(key)
            else { return false }
            return v > 5 && v < 130
        }
    }

    public static func category(for key: FourCC) -> TemperatureReading.Category {
        let s = key.description
        // TPD*/TRD* mirror the HID "PMU tdie*"/"PMU2 tdie*" die sensors on Apple Silicon (verified on M4).
        if s.hasPrefix("Tp") || s.hasPrefix("Te") || s.hasPrefix("TC") || s.hasPrefix("TPD") || s.hasPrefix("TRD") { return .cpu }
        if SMCThermal.isGPUKey(key) { return .gpu }
        if s.hasPrefix("TB") { return .battery }
        if s.hasPrefix("TH") || s.hasPrefix("TN") { return .storage }
        if s.hasPrefix("Tm") || s.hasPrefix("TM") { return .memory }
        return .other
    }
}
