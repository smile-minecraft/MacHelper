#if DEBUG
import Foundation

/// Deterministic seeds and sequence shrinking for the monitor state-machine property tests.
///
/// The package test targets cannot share types with each other, so the one copy of the generator
/// and the shrinker lives here instead of being repeated in every test file. Debug builds only:
/// no shipping code references it.
public enum MonitorStateMachinePropertySupport {
    /// Reproducible random source. The same seed always produces the same event sequence.
    public struct SplitMix64: RandomNumberGenerator {
        public var state: UInt64

        public init(seed: UInt64) {
            state = seed
        }

        public mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// Fixed unless `MONITOR_STATE_MACHINE_SEED` overrides it, so a failing run can be replayed.
    public static func rootSeed() -> UInt64 {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_SEED"],
           let value = UInt64(raw) {
            return value
        }
        return 0x4D4F4E5354415445
    }

    /// `MONITOR_STATE_MACHINE_ITERATIONS` makes a run longer or shorter; the default keeps the
    /// suite quick.
    public static func iterations(_ fallback: Int) -> Int {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_ITERATIONS"],
           let value = Int(raw), value > 0 {
            return value
        }
        return fallback
    }

    /// Removes one element at a time and keeps going until no single removal still reproduces the
    /// failure, so the returned sequence is a fixed point of the shrinker rather than the result of
    /// a single pass.
    public static func shrink<T>(_ start: T,
                                 elementCount: (T) -> Int,
                                 failingWithout: (T, Int) -> T?,
                                 fails: (T) throws -> Bool) rethrows -> T {
        var current = start
        var progressed = true
        while progressed {
            progressed = false
            var index = 0
            while index < elementCount(current) {
                guard let candidate = failingWithout(current, index),
                      try fails(candidate) else {
                    index += 1
                    continue
                }
                current = candidate
                progressed = true
            }
        }
        return current
    }
}
#endif
