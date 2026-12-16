import CSystemBridge
import Foundation
import IOKit

public enum SMCError: Error, Sendable, CustomStringConvertible {
    case serviceNotFound
    case openFailed(kern_return_t)
    case callFailed(kern_return_t)
    case smcResult(key: FourCC, code: UInt8)
    case keyNotFound(FourCC)
    case sizeMismatch(key: FourCC, expected: Int, got: Int)
    case unsupportedType(key: FourCC, type: FourCC)
    case notPrivileged
    case invalidDataSize(key: FourCC, size: Int)
    case invalidFanLimits(fan: Int, minRPM: Double, maxRPM: Double)

    public var description: String {
        switch self {
        case .serviceNotFound: "AppleSMC service not found"
        case .openFailed(let kr): "IOServiceOpen failed (0x\(String(kr, radix: 16)))"
        case .callFailed(let kr): "SMC call failed (0x\(String(UInt32(bitPattern: kr), radix: 16)))"
        case .smcResult(let key, let code): "SMC returned 0x\(String(code, radix: 16)) for \(key)"
        case .keyNotFound(let key): "SMC key \(key) does not exist"
        case .sizeMismatch(let key, let e, let g): "SMC key \(key) expects \(e) bytes, got \(g)"
        case .unsupportedType(let key, let type): "Cannot encode type \(type) for \(key)"
        case .notPrivileged: "Writing SMC keys requires root"
        case .invalidDataSize(let key, let size): "SMC key \(key) has invalid data size \(size)"
        case .invalidFanLimits(let fan, let minRPM, let maxRPM): "Fan \(fan) has invalid RPM limits min=\(minRPM), max=\(maxRPM)"
        }
    }
}

/// Validates the declared keyInfo size against the 32-byte SMCKeyData buffer and the
/// bytes callers provide. Returns the declared size when it is in range.
public func validatedDataSize(key: FourCC, declaredSize: Int, providedSize: Int? = nil) throws -> Int {
    guard (1...32).contains(declaredSize) else {
        throw SMCError.invalidDataSize(key: key, size: declaredSize)
    }
    if let providedSize {
        guard providedSize == declaredSize else {
            throw SMCError.sizeMismatch(key: key, expected: declaredSize, got: providedSize)
        }
    }
    return declaredSize
}

/// Safely converts a finite SMC double to Int. Returns nil for non-finite or out-of-range
/// values, and when the value lies outside the supplied range.
public func intValue(_ value: Double, in range: ClosedRange<Int>? = nil) -> Int? {
    guard value.isFinite else { return nil }
    guard let result = Int(exactly: value.rounded(.towardZero)) else { return nil }
    if let range, !range.contains(result) { return nil }
    return result
}

/// Clamps a raw SMC FNum double to the supported fan count range 0...16.
/// Returns nil when the value is non-finite or outside Int range.
public func clampedFanCount(_ value: Double) -> Int? {
    guard let count = intValue(value) else { return nil }
    return min(max(count, 0), 16)
}
/// Connection to the AppleSMC kernel user client.
///
/// Reads work as any user. Writes require root (they are performed by the Helper daemon).
/// Calls are serialised with a lock, so one instance can be shared across tasks.
public final class SMC: @unchecked Sendable {
    private static let resultKeyNotFound: UInt8 = 0x84

    private let connection: io_connect_t
    private let lock = NSLock()
    private var keyInfoCache: [FourCC: MHSMCKeyInfo] = [:]

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mh_task_self(), 0, &conn)
        guard kr == KERN_SUCCESS else { throw SMCError.openFailed(kr) }
        connection = conn
    }

    deinit { IOServiceClose(connection) }

    // MARK: Public API

    public func keyExists(_ key: FourCC) -> Bool {
        (try? keyInfo(key)) != nil
    }

    public func read(_ key: FourCC) throws -> SMCValue {
        try lock.withLock {
            let info = try unlockedKeyInfo(key)
            let size = try validatedDataSize(key: key, declaredSize: Int(info.dataSize))
            var input = MHSMCKeyData()
            input.key = key.rawValue
            input.keyInfo.dataSize = UInt32(size)
            input.data8 = UInt8(MH_SMC_CMD_READ_BYTES)
            var output = try call(&input, key: key)
            let bytes = withUnsafeBytes(of: &output.bytes) { Array($0.prefix(size)) }
            return SMCValue(key: key, type: FourCC(rawValue: info.dataType), bytes: bytes)
        }
    }

    public func readDouble(_ key: FourCC) throws -> Double {
        let value = try read(key)
        guard let d = value.doubleValue else { throw SMCError.unsupportedType(key: key, type: value.type) }
        return d
    }

    public func write(_ key: FourCC, bytes: [UInt8]) throws {
        try lock.withLock {
            let info = try unlockedKeyInfo(key)
            let size = try validatedDataSize(key: key, declaredSize: Int(info.dataSize), providedSize: bytes.count)
            var input = MHSMCKeyData()
            input.key = key.rawValue
            input.keyInfo.dataSize = UInt32(size)
            input.data8 = UInt8(MH_SMC_CMD_WRITE_BYTES)
            withUnsafeMutableBytes(of: &input.bytes) { buf in
                for (i, b) in bytes.enumerated() { buf[i] = b }
            }
            _ = try call(&input, key: key)
        }
    }

    /// Writes a numeric value, encoding it with the key's declared type.
    public func write(_ key: FourCC, value: Double) throws {
        let (type, size) = try keyInfo(key)
        guard let bytes = SMCCodec.encode(value, type: type, size: size) else {
            throw SMCError.unsupportedType(key: key, type: type)
        }
        try write(key, bytes: bytes)
    }

    public func keyInfo(_ key: FourCC) throws -> (type: FourCC, size: Int) {
        let info = try lock.withLock { try unlockedKeyInfo(key) }
        return (FourCC(rawValue: info.dataType), Int(info.dataSize))
    }

    /// Number of keys exposed by the SMC (`#KEY`).
    public func keyCount() throws -> Int {
        guard let count = intValue(try readDouble("#KEY")) else {
            throw SMCError.unsupportedType(key: "#KEY", type: "flt ")
        }
        return count
    }

    public func key(at index: Int) throws -> FourCC {
        try lock.withLock {
            var input = MHSMCKeyData()
            input.data8 = UInt8(MH_SMC_CMD_READ_INDEX)
            input.data32 = UInt32(index)
            let output = try call(&input, key: "#idx")
            return FourCC(rawValue: output.key)
        }
    }

    /// Every key the SMC exposes.
    ///
    /// An index the SMC rejects is skipped instead of failing the whole walk: one transient
    /// rejection used to discard every key read before it, which left callers with an empty
    /// table they could not tell apart from a machine with no keys.
    public func allKeys() throws -> [FourCC] {
        let count = try keyCount()
        return Self.keyTable(count: count) { try key(at: $0) }
    }

    /// The keys at `0..<count`, skipping the indices `keyAt` rejects. Extracted so the skip rule
    /// can be tested without an SMC.
    static func keyTable(count: Int, keyAt: (Int) throws -> FourCC) -> [FourCC] {
        (0..<max(0, count)).compactMap { try? keyAt($0) }
    }

    // MARK: Private

    private func unlockedKeyInfo(_ key: FourCC) throws -> MHSMCKeyInfo {
        if let cached = keyInfoCache[key] { return cached }
        var input = MHSMCKeyData()
        input.key = key.rawValue
        input.data8 = UInt8(MH_SMC_CMD_READ_KEYINFO)
        let output = try call(&input, key: key)
        keyInfoCache[key] = output.keyInfo
        return output.keyInfo
    }

    private func call(_ input: inout MHSMCKeyData, key: FourCC) throws -> MHSMCKeyData {
        var output = MHSMCKeyData()
        var outputSize = MemoryLayout<MHSMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection, UInt32(MH_SMC_KERNEL_INDEX),
            &input, MemoryLayout<MHSMCKeyData>.stride,
            &output, &outputSize
        )
        if kr == kIOReturnNotPrivileged { throw SMCError.notPrivileged }
        guard kr == KERN_SUCCESS else { throw SMCError.callFailed(kr) }
        if output.result == Self.resultKeyNotFound { throw SMCError.keyNotFound(key) }
        guard output.result == 0 else { throw SMCError.smcResult(key: key, code: output.result) }
        return output
    }
}
