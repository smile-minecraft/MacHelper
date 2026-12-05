import Foundation

/// The XPC connection the app keeps to the privileged Helper, as plain values.
///
/// An `NSXPCConnection` fails in two ways that look alike: it is *invalidated* (the daemon exited, was
/// replaced, or launchd refused to spawn it) and it *times out* (launchd accepted the job but nothing
/// ever answered). Both have to end in a fresh connection on the next call, and neither may throw away a
/// connection that was opened after the failure happened.
///
/// That last part is the whole reason this type exists. `invalidationHandler` runs asynchronously on
/// whatever thread the connection failed on, so a handler installed for connection *A* can fire after
/// the client already opened *B*. Clearing the stored connection unconditionally would then drop *B*
/// while a call is using it, and the next call would open *C*: two live connections to one daemon, two
/// answers to one question. Every connection therefore carries the generation it was opened with, and
/// only the failure of the *current* generation clears it.
///
/// States:
/// - `absent`: no connection; the next call opens one.
/// - `open(generation)`: a connection is cached and usable.
///
/// Legal transitions:
/// - `open()`: absent → `open` with a new generation; `open` → unchanged (a cached connection is
///   reused, never replaced per call).
/// - `invalidate(generation)`: `open` with that generation → `absent`; any other generation → unchanged.
/// - `drop()`: any → `absent`, bumping the generation so the dropped connection's late failure is
///   ignored. Used before a repair and before an update replaces the bundle.
/// - `fail(failure, generation)` for the current generation → `absent`, with the generation moved on,
///   and reports whether the failure may be retried once. A report for any other generation is stale:
///   it clears nothing and is never retried.
public struct HelperConnectionLifecycle: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case absent
        case open(generation: UInt64)
    }

    public enum Failure: Equatable, Sendable {
        /// launchd answered with an error: the connection is gone. One retry is safe.
        case connection
        /// Nothing answered before the deadline. The request may or may not have run, so it is not
        /// resent.
        case timedOut
    }

    public private(set) var phase: Phase = .absent
    /// Bumped on every open and every drop; a failure report from an older generation is stale.
    public private(set) var generation: UInt64 = 0

    public init() {}

    public var isOpen: Bool {
        if case .open = phase { return true }
        return false
    }

    /// The generation of the cached connection, nil when none is open.
    public var openGeneration: UInt64? {
        if case .open(let generation) = phase { return generation }
        return nil
    }

    /// The connection to use for a call: the cached one, or a newly opened one.
    public mutating func open() -> UInt64 {
        if case .open(let generation) = phase { return generation }
        generation &+= 1
        phase = .open(generation: generation)
        return generation
    }

    /// The daemon answered that the connection is gone. Only the current generation clears the cache.
    @discardableResult
    public mutating func invalidate(generation: UInt64) -> Bool {
        guard case .open(let current) = phase, current == generation else { return false }
        phase = .absent
        return true
    }

    /// The client gives the connection up on purpose (a repair, an update, a timeout). The generation
    /// moves on, so the invalidation that follows is recognised as stale.
    public mutating func drop() {
        phase = .absent
        generation &+= 1
    }

    /// Whether a failed call may be retried once on a fresh connection.
    /// A connection failure is retried (the old daemon exits on first contact after an update and
    /// launchd starts the new one); a timeout is not, because the request may already have run.
    /// A report for a generation that is no longer the cached connection is stale — the connection was
    /// dropped, replaced, or already answered — and it is neither cleared nor retried: resending a
    /// request whose outcome is unknown could delete twice or show the authorization dialog twice.
    public mutating func fail(_ failure: Failure, generation: UInt64) -> Bool {
        guard invalidate(generation: generation) else { return false }
        // The connection is gone; move the generation on so a second report for it is stale too.
        self.generation &+= 1
        switch failure {
        case .connection: return true
        case .timedOut: return false
        }
    }
}
