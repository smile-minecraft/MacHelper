import AppKit
import SwiftUI

/// A short, non-activating hint shown when a Finder tweak cannot act. The panel never takes focus:
/// the person is in the middle of a Finder action, so the message only explains what to allow.
@MainActor
enum FinderHUD {
    /// What the hide step does when the hint's time is up.
    enum HideAction: Equatable {
        /// Reduce Motion has no fade to run: the panel leaves the screen at once.
        case orderOutNow
        /// Fade out, then order the panel out once it is invisible.
        case fadeOutThenOrderOutIfStillHidden
    }

    static func hideAction(reduced: Bool) -> HideAction {
        reduced ? .orderOutNow : .fadeOutThenOrderOutIfStillHidden
    }

    /// Whether a finished fade-out also has to order the panel out. A fade only makes the panel
    /// invisible; it stays in the window list and keeps taking space until it is ordered out. A
    /// hint that arrived during the fade took it over, so it stays up.
    static func ordersOutAfterFadeOut(alpha: CGFloat, isVisible: Bool) -> Bool {
        alpha <= 0.01 && !isVisible
    }

    private static var panel: NSPanel?
    private static var hosted: NSHostingView<FinderHUDView>?
    private static var hideTask: Task<Void, Never>?
    /// Whether the panel is currently faded in. A second hint replaces the text without fading the
    /// panel out and back in again, which read as a flicker.
    private static var isVisible = false

    static func show(_ message: String) {
        if panel == nil { createPanel() }
        guard let panel, let hosted else { return }
        hosted.rootView = FinderHUDView(message: message)
        panel.setFrame(NSRect(x: 0, y: 0, width: 420, height: 52), display: false)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 210, y: frame.maxY - 100))
        }
        if !isVisible {
            panel.alphaValue = Motion.reduced ? 1 : 0
            panel.orderFrontRegardless()
            if !Motion.reduced {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = Self.fadeInDuration
                panel.animator().alphaValue = 1
                NSAnimationContext.endGrouping()
            }
            isVisible = true
        } else {
            panel.orderFrontRegardless()
        }

        hideTask?.cancel()
        hideTask = Task { @MainActor in
            // A newer hint replaced this one: leave it on screen.
            guard (try? await Task.sleep(for: .milliseconds(4200))) != nil, !Task.isCancelled else { return }
            switch Self.hideAction(reduced: Motion.reduced) {
            case .orderOutNow:
                isVisible = false
                panel.alphaValue = 0
                panel.orderOut(nil)
            case .fadeOutThenOrderOutIfStillHidden:
                isVisible = false
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = Self.fadeOutDuration
                // The fade leaves the panel invisible but still in the window list; ordering it out
                // here is what actually takes it off the screen. `isVisible` is false already, so a
                // hint that arrives during the fade sets it back to true and keeps the panel up.
                NSAnimationContext.current.completionHandler = {
                    guard Self.ordersOutAfterFadeOut(alpha: panel.alphaValue, isVisible: Self.isVisible) else { return }
                    panel.orderOut(nil)
                }
                panel.animator().alphaValue = 0
                NSAnimationContext.endGrouping()
            }
        }
    }

    /// Shows a persistent cut hint that stays until hidePersistent() is called.
    /// Same non-activating panel as show(): never takes focus, Reduce Motion skips the fade.
    static func showPersistent(_ message: String) {
        hideTask?.cancel()
        hideTask = nil
        if panel == nil { createPanel() }
        guard let panel, let hosted else { return }
        hosted.rootView = FinderHUDView(message: message)
        panel.setFrame(NSRect(x: 0, y: 0, width: 420, height: 52), display: false)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 210, y: frame.maxY - 100))
        }
        if !isVisible {
            panel.alphaValue = Motion.reduced ? 1 : 0
            panel.orderFrontRegardless()
            if !Motion.reduced {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = Self.fadeInDuration
                panel.animator().alphaValue = 1
                NSAnimationContext.endGrouping()
            }
            isVisible = true
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Hides a persistent hint (or any visible hint) now. No-op when nothing is showing.
    static func hidePersistent() {
        hideTask?.cancel()
        hideTask = nil
        guard isVisible, let panel else { return }
        switch Self.hideAction(reduced: Motion.reduced) {
        case .orderOutNow:
            isVisible = false
            panel.alphaValue = 0
            panel.orderOut(nil)
        case .fadeOutThenOrderOutIfStillHidden:
            isVisible = false
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = Self.fadeOutDuration
            NSAnimationContext.current.completionHandler = {
                guard Self.ordersOutAfterFadeOut(alpha: panel.alphaValue, isVisible: Self.isVisible) else { return }
                panel.orderOut(nil)
            }
            panel.animator().alphaValue = 0
            NSAnimationContext.endGrouping()
        }
    }

    /// Whether a persistent cut hint is currently up. Used by tests and diagnostics.
    static var isPersistentVisible: Bool { isVisible }
    /// AppKit needs a number, and `Motion` only exposes SwiftUI curves, so the two durations are
    /// kept here, named, next to the reason: in 0.14 s, out 0.2 s — short enough that a hint which
    /// appears while the person is in Finder never makes them wait for it. Reduce Motion skips both
    /// and sets the panel instantly. Moving these into `Motion` needs an AppKit-facing duration and
    /// is listed as a follow-up.
    private static let fadeInDuration: TimeInterval = 0.14
    private static let fadeOutDuration: TimeInterval = 0.2

    private static func createPanel() {
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosted = NSHostingView(rootView: FinderHUDView(message: ""))
        hosted.frame = NSRect(x: 0, y: 0, width: 420, height: 52)
        panel.contentView = hosted
        Self.panel = panel
        Self.hosted = hosted
    }
}

private struct FinderHUDView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.badge.gearshape")
                .font(.mhCallout)
                .foregroundStyle(Palette.textMuted)
            Text(message)
                .font(.mhCallout.weight(.medium))
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            SurfaceShape(cornerRadius: 10).fill(Palette.card)
            SurfaceShape(cornerRadius: 10).stroke(Palette.stroke, lineWidth: 1)
        }
        .contentTransition(.opacity)
        .animation(Motion.fade, value: message)
    }
}
