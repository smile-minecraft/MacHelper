import CoreGraphics
import Foundation
import Tweaks

/// One session-level tap shared by every event-driven tweak.
///
/// A session tap sits in front of every keyboard and mouse event of the login session, so whoever
/// services it decides how quickly the whole Mac responds. The tap therefore runs on a thread of its
/// own with its own run loop, never on the main thread: a busy MacHelper window must not make typing
/// or clicking lag elsewhere. The filter it calls is synchronous, thread-safe and cheap; anything
/// that touches windows or apps is handed to the main queue by the behaviour itself.
///
/// Creating a port takes an unbounded amount of time, so every request carries a generation:
/// `EventTapLifecycle` decides whether the answer still belongs to the tap the engine wants. A port
/// that finishes creating after the tap was torn down is discarded instead of adopted, and macOS
/// disabling the port (a slow callback, secure input) only re-enables it.
final class EventTapService: @unchecked Sendable {
    enum Outcome: Sendable { case pass, suppress }
    typealias Filter = @Sendable (CGEventType, CGEvent) -> Outcome

    /// Tags events this service reposts after a long press so they do not trip the tap again.
    static let postedMarker: Int64 = 0x4D48454C50455258

    private let filter: Filter
    private let lock = NSLock()
    // Guarded by `lock`.
    private var lifecycle = EventTapLifecycle()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    init(filter: @escaping Filter) {
        self.filter = filter
    }

    var isInstalled: Bool { lock.withLock { lifecycle.isRunning && port != nil } }

    /// Installs the tap for `mask`, replacing one installed for a different mask. Returns false when
    /// macOS refused the tap (no Accessibility permission) or the answer arrived after a teardown.
    @discardableResult
    func install(mask: CGEventMask) -> Bool {
        let steps = lock.withLock { lifecycle.request(mask) }
        for step in steps { run(step) }
        return isInstalled
    }

    func remove() {
        let steps = lock.withLock { lifecycle.teardown() }
        for step in steps { run(step) }
    }

    deinit { remove() }

    // MARK: - Lifecycle steps

    private func run(_ step: EventTapLifecycle.Step) {
        switch step {
        case .create(let mask, let generation):
            create(mask: mask, generation: generation)
        case .enable(let generation):
            enable(generation: generation)
        case .stop(let generation):
            stop(generation: generation)
        }
    }

    private func create(mask: CGEventMask, generation: UInt64) {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else { return }
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<EventTapService>.fromOpaque(refcon).takeUnretainedValue().receive(type: type, event: event)
            }
            guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                                  eventsOfInterest: mask, callback: callback,
                                                  userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                self.lock.withLock { self.lifecycle.createFailed(generation: generation) }
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            let loop = CFRunLoopGetCurrent()
            // Adopt before the port is enabled. A teardown that happened while the port was being
            // created leaves this generation stale, and the port is thrown away: adopting it would
            // leave a session-wide tap in front of every event with nobody asking for it.
            let adopted = self.lock.withLock { () -> Bool in
                guard self.lifecycle.adopt(generation: generation) else { return false }
                self.port = created
                self.runLoop = loop
                return true
            }
            guard adopted else {
                CFMachPortInvalidate(created)
                ready.signal()
                return
            }
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            ready.signal()
            // The engine can tear the tap down between the adopt and this point; then the run loop
            // must not start at all, or it would never be stopped.
            let stillWanted = self.lock.withLock {
                self.lifecycle.isRunning && self.lifecycle.generation == generation
            }
            guard stillWanted else {
                CFRunLoopRemoveSource(loop, source, .commonModes)
                CFMachPortInvalidate(created)
                return
            }
            CFRunLoopRun()
            self.lock.withLock {
                self.lifecycle.portDidStop(generation: generation)
                if self.port === created { self.port = nil; self.runLoop = nil }
            }
        }
        thread.name = "MacHelper event tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
    }

    private func enable(generation: UInt64) {
        let current = lock.withLock { () -> CFMachPort? in
            guard lifecycle.isRunning, lifecycle.generation == generation else { return nil }
            return port
        }
        if let current { CGEvent.tapEnable(tap: current, enable: true) }
    }

    private func stop(generation: UInt64) {
        // Steps run in the order the lifecycle produced them, so whatever this service holds now is
        // the port that generation created; a create that had not adopted yet discards itself.
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { self.port = nil; runLoop = nil }
            return (self.port, runLoop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    /// Reposts a copy of a key event that the tap originally swallowed.
    static func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: postedMarker)
        event.post(tap: .cghidEventTap)
    }

    /// Synthesizes a key press (down then up) for a behaviour that replaces a shortcut. The events
    /// carry the service's marker, so the tap that asked for them passes them straight through.
    static func postKey(keyCode: UInt16, flags: UInt64, marker: Bool = true) {
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { continue }
            event.flags = CGEventFlags(rawValue: flags)
            if marker { event.setIntegerValueField(.eventSourceUserData, value: postedMarker) }
            event.post(tap: .cghidEventTap)
        }
    }

    private func receive(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS turns a tap off when a callback was too slow or on secure input; turn it back on
        // instead of silently losing the guard. These two notifications carry no real event.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let steps = lock.withLock { lifecycle.tapDisabled() }
            for step in steps { run(step) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.postedMarker {
            return Unmanaged.passUnretained(event)
        }
        switch filter(type, event) {
        case .pass: return Unmanaged.passUnretained(event)
        case .suppress: return nil
        }
    }
}
