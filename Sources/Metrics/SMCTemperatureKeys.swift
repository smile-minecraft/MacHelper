import Foundation
import os
import SMCKit

/// The SMC temperature keys the app and the background recorder read.
///
/// Walking the SMC key table is slow, so the keys are discovered once, on first use, and the
/// answer is kept for the lifetime of the process.
public final class SMCTemperatureKeys: @unchecked Sendable {
    /// Produces the temperature keys the SMC currently exposes. Injected so tests do not need a
    /// real SMC.
    public typealias Discovery = @Sendable () throws -> [FourCC]

    /// How long the provider waits between discovery attempts, and how many it makes.
    public struct Backoff: Equatable, Sendable {
        /// The pause after the first incomplete attempt. Later pauses multiply it.
        public var initialInterval: TimeInterval
        /// The factor the pause grows by after each incomplete attempt.
        public var multiplier: Double
        /// Attempts in total, the first one included, before an incomplete result is accepted.
        public var maxAttempts: Int

        public init(initialInterval: TimeInterval = 30, multiplier: Double = 2, maxAttempts: Int = 5) {
            self.initialInterval = initialInterval
            self.multiplier = multiplier
            self.maxAttempts = max(1, maxAttempts)
        }

        /// The pause before the attempt that follows `attempt` (1-based).
        public func delay(afterAttempt attempt: Int) -> TimeInterval {
            initialInterval * pow(multiplier, Double(max(0, attempt - 1)))
        }
    }

    /// One step of the discovery, kept as a value so the log line is built in one place.
    public enum LogEvent: Equatable, Sendable {
        case discoveryFailed(attempt: Int, maxAttempts: Int, error: String, keyCount: Int)
        case retryScheduled(attempt: Int, maxAttempts: Int, keyCount: Int, gpuKeyCount: Int, delay: TimeInterval)
        case settled(attempt: Int, keyCount: Int, gpuKeyCount: Int)
        case exhausted(attempt: Int, keyCount: Int, gpuKeyCount: Int)

        /// One line, so a later occurrence can be found with `log show`.
        public var message: String {
            switch self {
            case let .discoveryFailed(attempt, maxAttempts, error, keyCount):
                "SMC temperature key discovery failed (attempt \(attempt)/\(maxAttempts)): \(error); keys=\(keyCount)"
            case let .retryScheduled(attempt, maxAttempts, keyCount, gpuKeyCount, delay):
                "SMC temperature key discovery incomplete (attempt \(attempt)/\(maxAttempts)): keys=\(keyCount), gpuKeys=\(gpuKeyCount); retrying in \(Int(delay))s"
            case let .settled(attempt, keyCount, gpuKeyCount):
                "SMC temperature key discovery settled (attempt \(attempt)): keys=\(keyCount), gpuKeys=\(gpuKeyCount)"
            case let .exhausted(attempt, keyCount, gpuKeyCount):
                "SMC temperature key discovery gave up after \(attempt) attempts: keys=\(keyCount), gpuKeys=\(gpuKeyCount)"
            }
        }

        /// Whether the line belongs at error level in the system log.
        public var isFailure: Bool {
            switch self {
            case .discoveryFailed, .exhausted: true
            case .retryScheduled, .settled: false
            }
        }
    }

    private static let logger = Logger(subsystem: "com.machelper.MacHelper", category: "temperature")

    private let lock = NSLock()
    private let backoff: Backoff
    private let now: @Sendable () -> Date
    private let needsGPUKeys: @Sendable () -> Bool
    private let discover: Discovery
    private let log: @Sendable (LogEvent) -> Void
    private var cached: [FourCC]?

    public convenience init(backoff: Backoff = Backoff(),
                            now: @escaping @Sendable () -> Date = { Date() },
                            needsGPUKeys: @escaping @Sendable () -> Bool = { false },
                            discover: @escaping Discovery) {
        self.init(backoff: backoff, now: now, needsGPUKeys: needsGPUKeys, discover: discover,
                  log: Self.writeToOSLog)
    }

    init(backoff: Backoff = Backoff(), now: @escaping @Sendable () -> Date = { Date() },
         needsGPUKeys: @escaping @Sendable () -> Bool = { false },
         discover: @escaping Discovery, log: @escaping @Sendable (LogEvent) -> Void) {
        self.backoff = backoff
        self.now = now
        self.needsGPUKeys = needsGPUKeys
        self.discover = discover
        self.log = log
    }

    /// A provider with nothing to discover. Used when the machine has no SMC at all.
    public convenience init(settledKeys: [FourCC]) {
        self.init(backoff: Backoff(), now: { Date() }, needsGPUKeys: { false },
                  discover: { settledKeys }, log: Self.writeToOSLog)
        cached = settledKeys
    }

    /// The temperature keys to read for this sample.
    public var keys: [FourCC] {
        lock.withLock {
            if let cached { return cached }
            let keys = (try? discover()) ?? []
            cached = keys
            return keys
        }
    }

    private static func writeToOSLog(_ event: LogEvent) {
        if event.isFailure {
            logger.error("\(event.message, privacy: .public)")
        } else if case .retryScheduled = event {
            logger.notice("\(event.message, privacy: .public)")
        } else {
            logger.info("\(event.message, privacy: .public)")
        }
    }
}
