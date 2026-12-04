import CoreGraphics
import Foundation

/// The lifecycle of the one session event tap, as plain values.
///
/// `EventTapService` owns a Mach port that has to be created on the thread that will run it, while
/// the engine asks for a new mask from the main thread. Those two sides meet here: the engine states
/// what it wants, the tap thread reports what it managed to create, and every answer carries the
/// generation it belongs to. That generation is what keeps a slow or refused install from being
/// adopted after the engine already tore the tap down again — the tap would otherwise keep running
/// (and swallowing events) with nobody asking for it.
///
/// States:
/// - `idle`: no port requested.
/// - `starting`: a create was requested for `mask`; the tap thread has not answered yet.
/// - `running`: the thread created and adopted the port.
///
/// Legal transitions:
/// - `request(mask)`: idle/starting/running → starting with a new generation (the old port is
///   stopped first), unless the same mask is already starting or running, which is a no-op.
/// - `adopt(generation)`: starting → running, only for the current generation.
/// - `createFailed(generation)`: starting → idle, only for the current generation.
/// - `teardown()`: any → idle, cancelling the generation so a late adopt is refused.
/// - `tapDisabled()`: running → running; macOS turned the port off (timeout or secure input), so it
///   must be enabled again — never created again.
public struct EventTapLifecycle: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Create the port for `mask` on the tap thread and report back with `generation`.
        case create(mask: CGEventMask, generation: UInt64)
        /// Enable an existing port (macOS disabled it).
        case enable(generation: UInt64)
        /// Stop the run loop and invalidate the port of `generation`.
        case stop(generation: UInt64)
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case starting(mask: CGEventMask, generation: UInt64)
        case running(mask: CGEventMask, generation: UInt64)

        public var mask: CGEventMask? {
            switch self {
            case .idle: nil
            case .starting(let mask, _), .running(let mask, _): mask
            }
        }

        public var generation: UInt64? {
            switch self {
            case .idle: nil
            case .starting(_, let generation), .running(_, let generation): generation
            }
        }
    }

    public private(set) var phase: Phase = .idle
    /// Bumped on every create and every teardown; a report from an older generation is stale.
    public private(set) var generation: UInt64 = 0

    public init() {}

    /// The mask the lifecycle believes is in place, if any.
    public var mask: CGEventMask? { phase.mask }

    public var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// The engine wants a tap for `mask`. Returns the work to carry out, in order.
    public mutating func request(_ mask: CGEventMask) -> [Step] {
        if let current = phase.mask, current == mask { return [] }
        var steps = teardown()
        generation &+= 1
        phase = .starting(mask: mask, generation: generation)
        steps.append(.create(mask: mask, generation: generation))
        return steps
    }

    /// The tap thread created a port. True when it belongs to the current request and the lifecycle
    /// has adopted it; false when the request was cancelled (or replaced) while the port was being
    /// created, and the caller must discard the port without enabling it.
    public mutating func adopt(generation: UInt64) -> Bool {
        guard case .starting(let mask, let current) = phase, current == generation else { return false }
        phase = .running(mask: mask, generation: generation)
        return true
    }

    /// The tap thread could not create the port. A stale answer changes nothing.
    public mutating func createFailed(generation: UInt64) {
        guard case .starting(_, let current) = phase, current == generation else { return }
        phase = .idle
    }

    /// The engine no longer wants a tap. Cancels whatever is starting or running.
    public mutating func teardown() -> [Step] {
        guard let generation = phase.generation else { return [] }
        phase = .idle
        self.generation &+= 1
        return [.stop(generation: generation)]
    }

    /// macOS turned the port off: a callback was too slow, or secure input began. The port still
    /// exists, so it is enabled again instead of replaced.
    public mutating func tapDisabled() -> [Step] {
        guard case .running(_, let generation) = phase else { return [] }
        return [.enable(generation: generation)]
    }

    /// The port's run loop returned. Only the current generation may clear the running phase.
    public mutating func portDidStop(generation: UInt64) {
        guard case .running(_, let current) = phase, current == generation else { return }
        phase = .idle
    }
}
