import Foundation
import os
import SMCKit

/// The SMC temperature keys the app and the background recorder read.
///
/// Walking the SMC key table is slow, so the keys are discovered once and then reused. Only a
/// complete answer is settled on: a walk that throws, an empty answer, or — on a machine where
/// HID reports temperatures but has no GPU sensor — an answer without a single GPU key is retried
/// with a growing pause instead. On Apple Silicon the SMC `Tg*` keys are the only source of GPU
/// temperature, so settling on an empty answer left the GPU readings unavailable for the rest of
/// the process.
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
        /// A walk threw. `keyCount` is what the provider answers with now; `delay` is the pause
        /// before the next attempt, and nil when the attempt limit was reached.
        case discoveryFailed(attempt: Int, maxAttempts: Int, error: String, keyCount: Int, delay: TimeInterval?)
        /// A walk succeeded but the answer is not complete yet. `delay` is the pause before the
        /// next attempt.
        case retryScheduled(attempt: Int, maxAttempts: Int, keyCount: Int, gpuKeyCount: Int, delay: TimeInterval)
        /// The answer is complete and will not change again.
        case settled(attempt: Int, keyCount: Int, gpuKeyCount: Int)
        /// The attempt limit was reached without a complete answer; the keys on hand are accepted.
        case exhausted(attempt: Int, keyCount: Int, gpuKeyCount: Int)

        /// One line, so a later occurrence can be found with `log show`.
        public var message: String {
            switch self {
            case let .discoveryFailed(attempt, maxAttempts, error, keyCount, delay):
                let next = delay.map { "retrying in \(Int($0))s" } ?? "no further attempt"
                return "SMC temperature key discovery failed (attempt \(attempt)/\(maxAttempts)): \(error); keys=\(keyCount); \(next)"
            case let .retryScheduled(attempt, maxAttempts, keyCount, gpuKeyCount, delay):
                return "SMC temperature key discovery incomplete (attempt \(attempt)/\(maxAttempts)): keys=\(keyCount), gpuKeys=\(gpuKeyCount); retrying in \(Int(delay))s"
            case let .settled(attempt, keyCount, gpuKeyCount):
                return "SMC temperature key discovery settled (attempt \(attempt)): keys=\(keyCount), gpuKeys=\(gpuKeyCount)"
            case let .exhausted(attempt, keyCount, gpuKeyCount):
                return "SMC temperature key discovery gave up after \(attempt) attempts: keys=\(keyCount), gpuKeys=\(gpuKeyCount)"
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
    /// The final answer. Once set it never changes, and the SMC is left alone.
    private var settled: [FourCC]?
    /// The best answer so far: the last walk that succeeded, or nothing when none has.
    private var current: [FourCC] = []
    private var attempts = 0
    /// When the next walk is due. Nil before the first walk and after the answer is settled.
    private var nextAttempt: Date?

    /// A provider driven by an injected discovery and clock, for callers that wire it themselves.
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

    /// A provider wired to the SMC and the HID sensors of this machine.
    ///
    /// GPU keys are only required where HID covers the machine but reports no GPU sensor, which
    /// is the Apple Silicon case the SMC `Tg*` keys fill in. Without an SMC there is nothing to
    /// discover and nothing to retry.
    public static func live(smc: SMC?, hid: HIDTemperatureSensors?) -> SMCTemperatureKeys {
        guard let smc else { return SMCTemperatureKeys(settledKeys: []) }
        return SMCTemperatureKeys(needsGPUKeys: {
            guard let hid else { return false }
            return !hid.read().contains { $0.category == .gpu }
        }, discover: { try SMCTemperatures.discoverKeysThrowing(smc) })
    }

    /// A provider with nothing to discover. Used when the machine has no SMC at all.
    public convenience init(settledKeys: [FourCC]) {
        self.init(backoff: Backoff(), now: { Date() }, needsGPUKeys: { false },
                  discover: { settledKeys }, log: Self.writeToOSLog)
        settled = settledKeys
        current = settledKeys
    }

    /// The temperature keys to read for this sample.
    ///
    /// Between attempts this answers the last result without touching the SMC, so a slow key
    /// table walk never runs on every sample tick.
    public var keys: [FourCC] {
        lock.withLock {
            if let settled { return settled }
            if let nextAttempt, now() < nextAttempt { return current }
            return discoverLocked()
        }
    }

    /// Walks the key table once and decides whether the answer can be settled on. Runs with the
    /// lock held, so concurrent callers share one walk instead of each running their own.
    private func discoverLocked() -> [FourCC] {
        attempts += 1
        let attempt = attempts
        var failure: String?
        do {
            current = try discover()
        } catch {
            // Keep the last answer a walk produced: a failed attempt says nothing about it.
            failure = String(describing: error)
        }

        let keys = current
        let gpuKeyCount = keys.filter { SMCTemperatures.category(for: $0) == .gpu }.count
        let complete = failure == nil && !keys.isEmpty && (!needsGPUKeys() || gpuKeyCount > 0)

        if complete {
            settle(keys)
            log(.settled(attempt: attempt, keyCount: keys.count, gpuKeyCount: gpuKeyCount))
        } else if attempt >= backoff.maxAttempts {
            // Out of attempts: accept what the machine gave us rather than walking the table
            // forever, and leave a line saying so.
            settle(keys)
            if let failure {
                log(.discoveryFailed(attempt: attempt, maxAttempts: backoff.maxAttempts,
                                     error: failure, keyCount: keys.count, delay: nil))
            } else {
                log(.exhausted(attempt: attempt, keyCount: keys.count, gpuKeyCount: gpuKeyCount))
            }
        } else {
            let delay = backoff.delay(afterAttempt: attempt)
            nextAttempt = now().addingTimeInterval(delay)
            if let failure {
                log(.discoveryFailed(attempt: attempt, maxAttempts: backoff.maxAttempts,
                                     error: failure, keyCount: keys.count, delay: delay))
            } else {
                log(.retryScheduled(attempt: attempt, maxAttempts: backoff.maxAttempts,
                                    keyCount: keys.count, gpuKeyCount: gpuKeyCount, delay: delay))
            }
        }
        return keys
    }

    private func settle(_ keys: [FourCC]) {
        settled = keys
        nextAttempt = nil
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
