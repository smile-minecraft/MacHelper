import AppKit
import CoreGraphics
import SwiftUI
import Tweaks

/// A non-focus-stealing, non-interactive label shown when a guarded shortcut was blocked.
@MainActor
enum QuitGuardHUD {
    private static var panel: NSPanel?
    private static var hosted: NSHostingView<QuitGuardHUDView>?
    private static var hideTask: Task<Void, Never>?

    static func show(_ message: String) {
        if panel == nil { createPanel() }
        guard let panel, let hosted else { return }
        hosted.rootView = QuitGuardHUDView(message: message)
        panel.setFrame(NSRect(x: 0, y: 0, width: 320, height: 48), display: false)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 160, y: frame.maxY - 96))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.14
        panel.animator().alphaValue = 1
        NSAnimationContext.endGrouping()

        hideTask?.cancel()
        hideTask = Task { @MainActor in
            // A newer hint replaced this one: leave it on screen.
            guard (try? await Task.sleep(for: .milliseconds(1600))) != nil, !Task.isCancelled else { return }
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0.2
            panel.animator().alphaValue = 0
            NSAnimationContext.endGrouping()
        }
    }

    private static func createPanel() {
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosted = NSHostingView(rootView: QuitGuardHUDView(message: ""))
        hosted.frame = NSRect(x: 0, y: 0, width: 320, height: 48)
        panel.contentView = hosted
        Self.panel = panel
        Self.hosted = hosted
    }
}

private struct QuitGuardHUDView: View {
    let message: String

    var body: some View {
        ZStack {
            SurfaceShape(cornerRadius: 10).fill(Palette.card)
            SurfaceShape(cornerRadius: 10).stroke(Palette.stroke, lineWidth: 1)
            Text(message)
                .font(.mhCallout.weight(.medium))
                .foregroundStyle(Palette.text)
        }
        .contentTransition(.opacity)
        .animation(Motion.fade, value: message)
    }
}

/// Decides whether a ⌘Q / ⌘W key event is released or swallowed. It runs on the event tap's
/// thread: configuration and timing state sit behind a lock, the hold timer runs on a private queue
/// and only the HUD is drawn on the main queue. The decision itself is `QuitGuardMachine`, a value
/// type, so the rules can be tested without an event tap.
final class QuitGuardBehavior: @unchecked Sendable {
    private let lock = NSLock()
    private var machine = QuitGuardMachine()
    private let ownBundleID = Bundle.main.bundleIdentifier ?? "com.machelper.MacHelper"
    private let timerQueue = DispatchQueue(label: "MacHelper.quit-guard", qos: .userInteractive)
    /// The copy of the key-down a new hold has to repost. Injected so a test can make the copy fail:
    /// the tap's event is only valid during the callback, so there is no other moment to take it.
    private let copyEvent: (CGEvent) -> CGEvent?

    init(copyEvent: @escaping (CGEvent) -> CGEvent? = { $0.copy() }) {
        self.copyEvent = copyEvent
    }

    func configure(enabled: Bool, settings: TweakSettings, frontmostBundleID: String?) {
        let config = QuitGuardMachine.Config(enabled: enabled, settings: settings,
                                             frontmostBundleID: frontmostBundleID,
                                             ownBundleID: ownBundleID)
        lock.withLock {
            machine.configure(config)
            // A press the new configuration drops will never be reposted, so its copy goes with it.
            if machine.holding == nil { postedEvents.removeAll() }
        }
    }

    /// A pending press belongs to the app that was in front when ⌘Q went down; switching apps
    /// drops it, so the hold can never complete on a different app.
    /// Compared by process, so two apps without a bundle id still count as a switch.
    func updateFrontmost(_ bundleID: String?, pid: pid_t) {
        let output = lock.withLock {
            machine.handle(.frontmostChanged(bundleID: bundleID, pid: pid), at: Date())
        }
        report(output)
    }

    func reset() {
        lock.withLock {
            _ = machine.handle(.reset, at: Date())
            // Reset drops every pending press, and none of them will be reposted.
            if machine.holding == nil { postedEvents.removeAll() }
        }
    }

    /// Nil: not a guarded event, let the next behaviour look at it.
    func handle(_ type: CGEventType, _ event: CGEvent) -> EventTapService.Outcome? {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let input: QuitGuardMachine.Input
        switch type {
        case .flagsChanged:
            input = .flagsChanged(flags: event.flags.rawValue)
        case .keyDown:
            input = .keyDown(keyCode: keyCode, flags: event.flags.rawValue,
                             autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp:
            input = .keyUp(keyCode: keyCode)
        default:
            return nil
        }
        let (output, startedHold) = lock.withLock { () -> (QuitGuardMachine.Output, UInt64?) in
            let wasHolding = machine.holding != nil
            let beforePress = machine
            let output = machine.handle(input, at: Date())
            guard let holding = machine.holding else {
                // A press the machine dropped (let go too early, another app came in front, the
                // guard was turned off) will never be reposted, so its copy goes with it.
                postedEvents.removeAll()
                return (output, nil)
            }
            // A hold that just started needs its timer and a copy of the down it must repost; a
            // second down while the first is still held keeps the first copy. The tap's event is
            // only valid during the callback, so the copy happens here, and the token makes a late
            // timer harmless. Without a copy there is nothing to repost when the hold completes, so
            // the press is not held at all: the machine goes back to how it was and the app gets the
            // shortcut, instead of the tap swallowing a quit that could never happen.
            guard !wasHolding, case .keyDown = input else { return (output, nil) }
            guard let copy = copyEvent(event) else {
                machine = beforePress
                postedEvents.removeAll()
                return (.pass, nil)
            }
            postedEvents[holding.token] = copy
            return (output, holding.token)
        }
        if let token = startedHold {
            let delay = lock.withLock { machine.holdDelay }
            timerQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.holdElapsed(token: token)
            }
        }
        report(output)
        switch output {
        case .pass: return nil
        case .suppress, .repost: return .suppress
        }
    }

    private func holdElapsed(token: UInt64) {
        let (output, event) = lock.withLock { () -> (QuitGuardMachine.Output, CGEvent?) in
            let output = machine.handle(.holdElapsed(token: token), at: Date())
            guard case .repost = output else {
                // A timer for a hold the machine already forgot leaves nothing to repost.
                if machine.holding == nil { postedEvents.removeAll() }
                return (output, nil)
            }
            return (output, postedEvents.removeValue(forKey: token))
        }
        report(output)
        if case .repost = output, let event { EventTapService.post(event) }
    }

    /// The press each pending hold will repost, keyed by the token that identifies the hold. At most
    /// one exists: a hold that ends without a repost takes its copy with it.
    /// Guarded by `lock`.
    private var postedEvents: [UInt64: CGEvent] = [:]

    /// How many swallowed presses are waiting to be reposted. Exposed so the invariant "a pending
    /// press always has its copy" can be tested without posting a real ⌘Q.
    var pendingHoldCount: Int { lock.withLock { postedEvents.count } }

    private func report(_ output: QuitGuardMachine.Output) {
        switch output {
        case .pass, .repost:
            break
        case .suppress(let hint):
            guard let hint else { return }
            let message = switch hint {
            case .holdToQuit: String(localized: "Hold ⌘Q to quit")
            case .holdToClose: String(localized: "Hold ⌘W to close")
            case .pressTwiceToQuit: String(localized: "Press ⌘Q twice to quit")
            case .pressTwiceToClose: String(localized: "Press ⌘W twice to close")
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { QuitGuardHUD.show(message) } }
        }
    }
}
