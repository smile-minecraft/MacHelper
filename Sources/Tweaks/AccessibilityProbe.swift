import Foundation

/// The fresh-process Accessibility probe, as plain values.
///
/// On macOS 27 a running process keeps answering `AXIsProcessTrusted()` with the value it read
/// first, so a grant made in System Settings while MacHelper runs is only visible to a new process.
/// The engine therefore starts a short-lived second process while a tweak is waiting for the grant.
/// That probe is expensive (a process launch), so:
///
/// - only one runs at a time;
/// - it only runs while an enabled tweak actually needs Accessibility;
/// - its last answer is dropped as soon as the grant arrives or nothing needs it any more, so a
///   stale "restart required" can never outlive the reason it was reported for.
///
/// States:
/// - `idle`: no answer on record.
/// - `probing`: a probe is running; its answer belongs to `generation`.
/// - `answered`: the last probe answered `fresh`.
public struct AccessibilityProbe: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// A probe is running. `previous` is what the last finished probe said (false when none ran).
        case probing(generation: UInt64, previous: Bool)
        case answered(fresh: Bool)
    }

    public private(set) var phase: Phase = .idle
    private var generation: UInt64 = 0

    public init() {}

    /// What the last finished probe said. The answer stays published while a new probe runs: the
    /// engine re-runs this check every few seconds and the state must not flicker twice a minute
    /// (which would rebuild every tweak and hide why the tweak is not running).
    public var lastAnswer: Bool {
        switch phase {
        case .answered(let fresh): return fresh
        case .probing(_, let previous): return previous
        case .idle: return false
        }
    }

    public var isProbing: Bool {
        if case .probing = phase { return true }
        return false
    }

    /// Whether to start a probe now. False while one runs, once the grant is in place, or when no
    /// enabled tweak needs the grant.
    public func shouldProbe(granted: Bool, needed: Bool) -> Bool {
        guard !granted, needed else { return false }
        if case .probing = phase { return false }
        return true
    }    /// Marks a probe as running. Returns the generation to pass back to `finish`.
    public mutating func begin() -> UInt64? {
        guard case .probing = phase else {
            generation &+= 1
            phase = .probing(generation: generation, previous: lastAnswer)
            return generation
        }
        return nil
    }

    /// Records an answer. False when it belongs to a probe the engine already forgot (the grant
    /// arrived, or the tweak was turned off), which must be discarded rather than published.
    @discardableResult
    public mutating func finish(generation: UInt64, fresh: Bool) -> Bool {
        guard case .probing(let current, _) = phase, current == generation else { return false }
        phase = .answered(fresh: fresh)
        return true
    }

    /// Forgets the last answer: the grant arrived, or no enabled tweak needs it any more.
    public mutating func reset() {
        phase = .idle
        generation &+= 1
    }

    /// The answer of a finished probe, only while it still matters.
    public func restartRequired(granted: Bool, needed: Bool) -> Bool {
        !granted && needed && lastAnswer
    }
}
