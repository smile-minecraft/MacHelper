import Foundation

public enum FanMode: String, Sendable, Codable {
    case automatic
    case manual
}

public struct FanReading: Sendable, Hashable, Codable, Identifiable {
    public let id: Int
    public let actualRPM: Double
    public let targetRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let mode: FanMode

    public init(id: Int, actualRPM: Double, targetRPM: Double, minRPM: Double, maxRPM: Double, mode: FanMode) {
        self.id = id
        self.actualRPM = actualRPM
        self.targetRPM = targetRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.mode = mode
    }
}

/// How manual fan control has to be performed on this machine. Discovered by probing keys,
/// so unknown future chips work as long as they keep one of the known key layouts.
public struct FanControlStrategy: Sendable, Hashable, CustomStringConvertible {
    public enum ModeKeyStyle: Sendable, Hashable {
        /// `F0Md` (Intel, M1–M4)
        case perFanUpper
        /// `F0md` (M5)
        case perFanLower
        /// `FS! ` bitmask (older Intel)
        case forceBitmask
        case none
    }

    public let fanCount: Int
    public let modeKeyStyle: ModeKeyStyle
    /// M3/M4 firmware rejects manual mode unless the `Ftst` diagnostic flag is held at 1.
    public let requiresFtstUnlock: Bool

    public var canControl: Bool { fanCount > 0 && modeKeyStyle != .none }

    public func modeKey(fan: Int) -> FourCC? {
        switch modeKeyStyle {
        case .perFanUpper: FourCC("F\(fan)Md")
        case .perFanLower: FourCC("F\(fan)md")
        case .forceBitmask: FourCC("FS! ")
        case .none: nil
        }
    }

    public var description: String {
        "fans=\(fanCount) modeKey=\(modeKeyStyle) ftstUnlock=\(requiresFtstUnlock)"
    }

    public static func probe(_ smc: SMC, chip: ChipFamily = .current) -> FanControlStrategy {
        let count = (try? smc.readDouble("FNum")).flatMap { clampedFanCount($0) } ?? 0
        let style: ModeKeyStyle
        if count == 0 {
            style = .none
        } else if smc.keyExists("F0Md") {
            style = .perFanUpper
        } else if smc.keyExists("F0md") {
            style = .perFanLower
        } else if smc.keyExists("FS! ") {
            style = .forceBitmask
        } else {
            style = .none
        }
        // Ftst only matters on M3/M4-class firmware. M5 has no Ftst; M1/M2 do not need it.
        var needsFtst = false
        if case .apple(let gen, _) = chip, gen >= 3, smc.keyExists("Ftst") {
            needsFtst = true
        }
        return FanControlStrategy(fanCount: count, modeKeyStyle: style, requiresFtstUnlock: needsFtst)
    }
}

/// Reads fans, and (as root) writes fan targets. Used by the app for reading and by the Helper for control.
public final class FanDriver: @unchecked Sendable {
    public let smc: SMC
    public let strategy: FanControlStrategy
    private let lock = NSLock()
    private var manualFans: Set<Int> = []
    private let limitsLock = NSLock()
    private var limitsCache: [Int: (minRPM: Double, maxRPM: Double)] = [:]

    public init(smc: SMC, strategy: FanControlStrategy? = nil) {
        self.smc = smc
        self.strategy = strategy ?? .probe(smc)
    }

    public func readFans() -> [FanReading] {
        (0..<strategy.fanCount).compactMap { try? readFan($0) }
    }

    public func readFan(_ i: Int) throws -> FanReading {
        let mode: FanMode
        switch strategy.modeKeyStyle {
        case .perFanUpper, .perFanLower:
            mode = (try? smc.readDouble(strategy.modeKey(fan: i)!)).map { $0 == 0 ? .automatic : .manual } ?? .automatic
        case .forceBitmask:
            let mask = intValue((try? smc.readDouble("FS! ")) ?? 0) ?? 0
            mode = i >= 0 && i < Int.bitWidth && mask & (1 << i) != 0 ? .manual : .automatic
        case .none:
            mode = .automatic
        }
        let limits = try fanLimits(fan: i)
        return FanReading(
            id: i,
            actualRPM: try smc.readDouble(FourCC("F\(i)Ac")),
            targetRPM: (try? smc.readDouble(FourCC("F\(i)Tg"))) ?? 0,
            minRPM: limits.minRPM,
            maxRPM: limits.maxRPM,
            mode: mode
        )
    }

    /// Returns the cached hardware limits for a fan, reading them only on first successful
    /// access. Throws when the SMC does not return finite, ordered limits so callers can
    /// fail closed instead of treating a read failure as a 0 RPM limit.
    public func fanLimits(fan i: Int) throws -> (minRPM: Double, maxRPM: Double) {
        if let cached = limitsLock.withLock({ limitsCache[i] }) { return cached }
        let minRPM = try smc.readDouble(FourCC("F\(i)Mn"))
        let maxRPM = try smc.readDouble(FourCC("F\(i)Mx"))
        guard Self.isValidFanLimits(minRPM: minRPM, maxRPM: maxRPM) else {
            throw SMCError.invalidFanLimits(fan: i, minRPM: minRPM, maxRPM: maxRPM)
        }
        let limits = (minRPM: minRPM, maxRPM: maxRPM)
        limitsLock.withLock { limitsCache[i] = limits }
        return limits
    }

    /// Whether a pair of hardware limits is usable for manual control.
    public static func isValidFanLimits(minRPM: Double, maxRPM: Double) -> Bool {
        minRPM.isFinite && maxRPM.isFinite && minRPM > 0 && maxRPM >= minRPM
    }

    /// Validates that a reading can be used for manual control, throwing otherwise.
    /// Internal so the check can be unit-tested without SMC hardware.
    static func validatedTarget(fan: Int, rpm: Double, reading: FanReading) throws -> Double {
        guard isValidFanLimits(minRPM: reading.minRPM, maxRPM: reading.maxRPM) else {
            throw SMCError.invalidFanLimits(fan: fan, minRPM: reading.minRPM, maxRPM: reading.maxRPM)
        }
        guard rpm.isFinite else {
            throw SMCError.invalidFanLimits(fan: fan, minRPM: reading.minRPM, maxRPM: reading.maxRPM)
        }
        return clamp(rpm, reading.minRPM, reading.maxRPM)
    }

    /// Whether the firmware currently holds the Ftst flag (it is cleared on wake from sleep).
    public var ftstEngaged: Bool {
        ((try? smc.readDouble("Ftst")) ?? 0) != 0
    }

    /// Puts `fan` into manual mode at `rpm`, clamped to the fan's own min/max. Requires root.
    /// Throws without writing anything when the fan limits are unreadable or invalid, or
    /// when the requested rpm is not finite. The lock is only held for short SMC write
    /// sections; mode retry sleeps happen outside the lock.
    public func setManual(fan: Int, rpm: Double) throws {
        let reading = try readFan(fan)
        let target = try Self.validatedTarget(fan: fan, rpm: rpm, reading: reading)
        try lock.withLock {
            if strategy.requiresFtstUnlock, !ftstEngaged {
                try smc.write("Ftst", value: 1)
            }
        }
        if reading.mode != .manual {
            try writeModeWithRetryLocked(fan: fan, manual: true)
        }
        try lock.withLock {
            try smc.write(FourCC("F\(fan)Tg"), value: target)
            manualFans.insert(fan)
        }
    }

    /// Returns `fan` to firmware control. Requires root.
    public func setAutomatic(fan: Int) throws {
        try lock.withLock {
            try writeMode(fan: fan, manual: false)
            manualFans.remove(fan)
            if strategy.requiresFtstUnlock, manualFans.isEmpty {
                try? smc.write("Ftst", value: 0)
            }
        }
    }

    /// Best-effort: return every fan to automatic. Never throws; used by safety paths.
    public func restoreAllAutomatic() {
        lock.withLock {
            for i in 0..<strategy.fanCount { try? writeMode(fan: i, manual: false) }
            manualFans.removeAll()
            if strategy.requiresFtstUnlock { try? smc.write("Ftst", value: 0) }
        }
    }

    /// Call after wake: firmware clears Ftst, so manual fans silently fall back to auto.
    /// Re-engages Ftst and the mode key for fans we believe we own.
    public func reassertAfterWake() throws {
        let owned = lock.withLock { manualFans }
        guard !owned.isEmpty else { return }
        try lock.withLock {
            if strategy.requiresFtstUnlock, !ftstEngaged { try smc.write("Ftst", value: 1) }
        }
        for fan in owned { try writeModeWithRetryLocked(fan: fan, manual: true) }
    }

    // MARK: Private

    private func writeMode(fan: Int, manual: Bool) throws {
        switch strategy.modeKeyStyle {
        case .perFanUpper, .perFanLower:
            try smc.write(strategy.modeKey(fan: fan)!, value: manual ? 1 : 0)
        case .forceBitmask:
            guard fan >= 0, fan < Int.bitWidth, let current = intValue(try smc.readDouble("FS! ")) else {
                throw SMCError.invalidFanLimits(fan: fan, minRPM: 0, maxRPM: 0)
            }
            var mask = current
            if manual { mask |= 1 << fan } else { mask &= ~(1 << fan) }
            try smc.write("FS! ", value: Double(mask))
        case .none:
            throw SMCError.keyNotFound("F0Md")
        }
    }

    /// Writes a mode key under the shared lock. Use for single, non-retrying writes.
    private func writeModeLocked(fan: Int, manual: Bool) throws {
        try lock.withLock { try writeMode(fan: fan, manual: manual) }
    }

    /// With Ftst engaged, the firmware may take a moment before it accepts the mode write.
    /// Each attempt holds the lock only for the write and its verification read; the sleep
    /// between attempts happens outside the lock so other fan operations are not blocked.
    private func writeModeWithRetryLocked(fan: Int, manual: Bool, attempts: Int = 6) throws {
        var lastError: Error?
        for attempt in 0..<attempts {
            do {
                try writeModeLocked(fan: fan, manual: manual)
                if try readFan(fan).mode == (manual ? .manual : .automatic) { return }
            } catch {
                lastError = error
            }
            if attempt + 1 < attempts {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        throw lastError ?? SMCError.smcResult(key: strategy.modeKey(fan: fan) ?? "F0Md", code: 0xff)
    }

    /// Backwards-compatible retry entry point. The retry loop itself never holds the lock
    /// during sleeps; individual writes acquire it briefly via writeModeLocked.
    private func writeModeWithRetry(fan: Int, manual: Bool, attempts: Int = 6) throws {
        try writeModeWithRetryLocked(fan: fan, manual: manual, attempts: attempts)
    }
}

@inline(__always)
func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T {
    lo > hi ? v : min(max(v, lo), hi)
}
