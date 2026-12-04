import Foundation
import Testing

/// A seeded generator for the state-machine property tests in this suite.
///
/// Every test draws its events from a seed so a failure can be replayed exactly: the seed and the
/// shrunk counterexample are printed in the failure message. `MACHELPER_PROPERTY_ITERATIONS`
/// raises or lowers the number of sequences without touching the code.
enum TweaksStateMachineFuzz {
    /// SplitMix64: tiny, deterministic and good enough to shuffle small event alphabets.
    struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func int(below bound: Int) -> Int {
            guard bound > 0 else { return 0 }
            return Int(next() % UInt64(bound))
        }

        mutating func chance(_ percent: Int) -> Bool { int(below: 100) < percent }
    }

    /// How many sequences one test runs. The default keeps a full filter run short; CI and a
    /// failing investigation can raise it.
    static var iterations: Int {
        guard let text = ProcessInfo.processInfo.environment["MACHELPER_PROPERTY_ITERATIONS"],
              let value = Int(text), value > 0 else { return 200 }
        return min(value, 20_000)
    }

    /// The seeds a test draws from: a fixed base so a plain run is reproducible, offset by the
    /// iteration number.
    static let baseSeed: UInt64 = 0x5EED_1234_ABCD_0001

    static func seeds(count: Int = iterations) -> [UInt64] {
        // A printed replay seed runs exactly that seed, so a failure reproduces one-to-one.
        if let text = ProcessInfo.processInfo.environment["MACHELPER_PROPERTY_SEED"],
           let seed = UInt64(text) {
            return [seed]
        }
        return (0..<count).map { baseSeed &+ UInt64($0) &* 0x9E37_79B9_7F4A_7C15 }
    }

    /// Records a counterexample as a test failure, with the seed and the shortest event list found.
    static func report<Event>(seed: UInt64, events: [Event], failure: String) {
        Issue.record("""
            property failed (seed \(seed))
            invariant: \(failure)
            shrunk sequence (\(events.count) events): \(events)
            replay: MACHELPER_PROPERTY_SEED=\(seed)
            """)
    }

    /// Greedy shrinking: drops one event at a time, keeping the sequence only while it still fails.
    /// `holds` returns nil when the sequence satisfies the invariant and the failure text otherwise.
    static func shrink<Event>(_ events: [Event], holds: ([Event]) -> String?) -> [Event] {
        var current = events
        var changed = true
        while changed {
            changed = false
            var index = current.startIndex
            while index < current.endIndex {
                var candidate = current
                candidate.remove(at: index)
                if holds(candidate) != nil {
                    current = candidate
                    changed = true
                } else {
                    index += 1
                }
            }
            // Shortening identifiers, not just removing steps, finds the smallest event that breaks.
            for index in current.indices {
                for replacement in shortenings(of: current[index]) {
                    var candidate = current
                    candidate[index] = replacement
                    if holds(candidate) != nil {
                        current = candidate
                        changed = true
                        break
                    }
                }
            }
        }
        return current
    }

    /// Event values a shrink may replace an event with. Types that can shrink opt in by
    /// conforming to `TweaksShrinkable`.
    static func shortenings<Event>(of event: Event) -> [Event] {
        (event as? any TweaksShrinkableEvent).map { $0.shortenings() as! [Event] } ?? []
    }

    /// Runs `body` for every seed, shrinking and reporting the first sequence that breaks an
    /// invariant.
    static func check<Event>(_ makeEvents: (inout SeededGenerator) -> [Event],
                             _ invariant: ([Event]) -> String?) {
        for seed in seeds() {
            var generator = SeededGenerator(seed: seed)
            let events = makeEvents(&generator)
            guard let failure = invariant(events) else { continue }
            report(seed: seed, events: shrink(events, holds: invariant), failure: failure)
            return
        }
    }
}

/// An event that can be made "smaller" for shrinking, for example an index or a duration.
protocol TweaksShrinkableEvent {
    func shortenings() -> [Any]
}
