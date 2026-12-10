import AppKit
import CoreGraphics
import Foundation
import Tweaks

/// Turns ⌘X / ⌘V in Finder into a real move. Finder has no cut of its own, so ⌘X is forwarded as a
/// copy and the next plain ⌘V is forwarded as ⌥⌘V.
///
/// It runs on the event tap's thread for every key press, so it stays cheap: the chord test is a few
/// bit operations, and the only accessibility query (the focused element, to leave text fields
/// alone) carries a short messaging timeout and is reused for a moment. Nil from the accessibility
/// API means "Finder did not answer", and then the keys are left alone.
final class FinderCutPasteBehavior: @unchecked Sendable {
    private struct Config {
        var enabled = false
        var frontmostBundleID: String?
        var finderPID: pid_t?
    }

    private let lock = NSLock()
    // Guarded by `lock`.
    private var config = Config()
    private var session = FinderCutSession()
    private var focusCache: (pid: pid_t, at: Date, role: String?)?
    /// A held ⌘V must not paste the files a second time: the first paste already moved them, and
    /// the clipboard still holds the same files, so the repeat would copy them back as duplicates.
    private var repeatGuardUntil = Date.distantPast
    /// Display-only cut state (badge + hint). Never gates whether a paste moves files; that stays
    /// with session above. Guarded by lock.
    private var display = FinderCutDisplay()
    /// Whether the badge option is on; the hint shows regardless of it. Guarded by lock.
    private var badgeEnabled = true
    /// Pending clipboard capture for the keyboard cut path: after the forwarded copy, the expected
    /// change count. Guarded by lock.
    private var pendingCaptureCount: Int?
    /// The app-side display sink, set by the engine on the main actor. The tap thread must never
    /// touch AppKit UI directly, so this only snapshots display state.
    var onDisplayChange: (@Sendable (FinderCutDisplay) -> Void)?

    /// Short on purpose: this sits in front of every ⌘X and ⌘V on the Mac.
    private let focusTimeout: Float = 0.05
    private let focusCacheLifetime: TimeInterval = 0.25

    func configure(enabled: Bool, frontmost: NSRunningApplication?) {
        let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: FinderRules.bundleID).first?.processIdentifier
        let cleared = lock.withLock { () -> Bool in
            let wasShowing = display.isShowing || pendingCaptureCount != nil
            if !enabled { session.disarm(); display.clear(); pendingCaptureCount = nil }
            config = Config(enabled: enabled,
                            frontmostBundleID: frontmost?.bundleIdentifier,
                            finderPID: finderPID)
            if !enabled { focusCache = nil }
            return !enabled && wasShowing
        }
        // Turning the tweak off must take the hint and the badge with it.
        if cleared { emitDisplay() }
    }

    /// Switching apps ends a cut: from then on the clipboard is no longer what the person cut.
    func updateFrontmost(_ app: NSRunningApplication) {
        // MacHelper itself can come forward for a moment while it handles the extension's URL;
        // that is not the person leaving Finder, so it neither ends a cut nor changes the app.
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let cleared = lock.withLock { () -> Bool in
            var cleared = false
            if config.frontmostBundleID != app.bundleIdentifier {
                cleared = display.isShowing || pendingCaptureCount != nil
                session.disarm(); display.clear(); pendingCaptureCount = nil
            }
            config.frontmostBundleID = app.bundleIdentifier
            if app.bundleIdentifier == FinderRules.bundleID { config.finderPID = app.processIdentifier }
            return cleared
        }
        // The cut ended with the switch, so the hint and the badge go with it.
        if cleared { emitDisplay() }
    }

    func reset() { lock.withLock { session.disarm(); display.clear(); pendingCaptureCount = nil; focusCache = nil; repeatGuardUntil = .distantPast }; emitDisplay() }

    /// The extension's Cut menu item arms the same session the keyboard does.
    /// The menu wrote the clipboard itself, so it holds the cut exactly while the count is unchanged.
    func armCut(changeCount: Int, paths: [String] = []) {
        lock.withLock {
            session.arm(at: Date(), clipboard: changeCount...changeCount)
            display.setBadgeEnabled(badgeEnabled)
            display.showCut(paths: paths)
        }
        emitDisplay()
    }

    /// Option changes: turning the badge off clears it at once so a stale scissor cannot linger.
    func setBadgeEnabled(_ enabled: Bool) {
        lock.withLock { badgeEnabled = enabled; display.setBadgeEnabled(enabled) }
        emitDisplay()
    }

    /// If a keyboard cut is still armed and its clipboard copy has landed, publish its file list.
    /// Called from the tap thread on later key events and from a short delayed hop on the main
    /// actor; safe to call repeatedly, only the first ready call publishes.
    func capturePendingCutIfReady() -> Bool {
        let ready: [String]? = lock.withLock {
            guard let expected = pendingCaptureCount, session.isArmed(at: Date()),
                  NSPasteboard.general.changeCount == expected else { return nil }
            return clipboardFilePathsLocked(expected: expected)
        }
        guard let paths = ready, !paths.isEmpty else { return false }
        // Esc, a copy or a paste may have ended the cut between the two locks: show nothing then.
        let shown = lock.withLock { () -> Bool in
            guard pendingCaptureCount != nil, session.isArmed(at: Date()) else { return false }
            pendingCaptureCount = nil
            display.showCut(paths: paths)
            return true
        }
        guard shown else { return false }
        emitDisplay()
        return true
    }

    private func clipboardFilePathsLocked(expected: Int) -> [String] {
        let pb = NSPasteboard.general
        guard pb.changeCount == expected,
              let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        else { return [] }
        return urls.map { FinderCutBadgeState.normalized($0.path) }
    }

    private func emitDisplay() {
        let snapshot = lock.withLock { display }
        onDisplayChange?(snapshot)
    }

    /// Timeout check for a showing cut: if the session expired with no paste in between, clear the
    /// display. Called by the engine poll and whenever the tap sees a later key. Returns true when
    /// it cleared something.
    @discardableResult
    func expireDisplayIfTimedOut(now: Date = Date()) -> Bool {
        let cleared = lock.withLock { () -> Bool in
            guard display.isShowing || pendingCaptureCount != nil,
                  !session.isArmed(at: now) else { return false }
            display.clear(); pendingCaptureCount = nil
            return true
        }
        if cleared { emitDisplay() }
        return cleared
    }

    /// Nil: not a key this behaviour changes.
    func handle(_ type: CGEventType, _ event: CGEvent) -> EventTapService.Outcome? {
        guard type == .keyDown else { return nil }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        guard let chord = FinderRules.chord(keyCode: keyCode, flags: event.flags.rawValue) else { return nil }
        let config = lock.withLock { self.config }
        guard config.enabled else { return nil }
        // A later key press is a cheap chance to finish a keyboard capture and to notice expiry,
        // so no timer dependency is needed for the common paths.
        _ = capturePendingCutIfReady()
        _ = expireDisplayIfTimedOut()

        switch chord {
        case .escape:
            lock.withLock { session.disarm(); display.clear(); pendingCaptureCount = nil }
            emitDisplay()
            return nil
        case .copy:
            // Any copy, in any app, replaces what ⌘V would paste.
            lock.withLock { session.disarm(); display.clear(); pendingCaptureCount = nil }
            emitDisplay()
            return nil
        case .cut:
            guard isFinderFrontmost(config), let pid = config.finderPID else { return nil }
            // One accessibility trip answers both questions: is the caret in text, and is
            // anything selected. It also refreshes the focus cache the paste reads.
            let focus = AXWindowTools.focusedState(for: pid, timeout: focusTimeout)
            lock.withLock { focusCache = (pid, Date(), focus.role) }
            guard !FinderRules.isTextFocus(focus.role) else { return nil }
            // Nothing selected: Finder copies nothing, so there is nothing to cut.
            guard FinderRules.shouldArmCut(selectedCount: focus.selectedCount) else {
                lock.withLock { session.disarm(); display.clear(); pendingCaptureCount = nil }
                emitDisplay()
                return nil
            }
            // Finder's copy bumps the change count by exactly one (measured). No change means
            // nothing was selected, and any further change means something replaced the copy; in
            // both cases ⌘V stays a plain paste, the safe direction.
            let count = NSPasteboard.general.changeCount
            lock.withLock {
                session.arm(at: Date(), clipboard: (count + 1)...(count + 1))
                pendingCaptureCount = count + 1
                display.clear()
            }
            emitDisplay()
            // Finder has nothing to do with ⌘X itself; the files reach the clipboard as a copy.
            EventTapService.postKey(keyCode: FinderRules.keyC, flags: TweakRules.commandFlag)
            // Finder writes the copy a moment later; look for it soon instead of waiting for the
            // engine's one-second poll, so the badge and the hint follow the key press.
            for delay in [0.05, 0.15, 0.35, 0.7] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    _ = self?.capturePendingCutIfReady()
                }
            }
            return .suppress
        case .paste:
            guard isFinderFrontmost(config) else { return nil }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return lock.withLock { Date() < repeatGuardUntil } ? .suppress : nil
            }
            guard lock.withLock({ session.isArmed(at: Date()) }) else { return nil }
            // Pasting into a name field is text, not a file move; the cut is no longer what the
            // person meant.
            guard !isTextFocus(config) else {
                lock.withLock { session.disarm(); display.clear(); pendingCaptureCount = nil }
                emitDisplay()
                return nil
            }
            let taken = lock.withLock { () -> Bool in
                guard session.consume(now: Date(), changeCount: NSPasteboard.general.changeCount) else { return false }
                repeatGuardUntil = Date().addingTimeInterval(2)
                display.clear(); pendingCaptureCount = nil
                return true
            }
            guard taken else {
                lock.withLock { display.clear(); pendingCaptureCount = nil }
                emitDisplay()
                return nil
            }
            emitDisplay()
            EventTapService.postKey(keyCode: FinderRules.keyV,
                                    flags: TweakRules.commandFlag | TweakRules.alternateFlag)
            return .suppress
        }
    }

    private func isFinderFrontmost(_ config: Config) -> Bool {
        config.frontmostBundleID == FinderRules.bundleID
    }

    private func isTextFocus(_ config: Config) -> Bool {
        guard let pid = config.finderPID else { return true }
        if let cached = lock.withLock({ focusCache }), cached.pid == pid,
           Date().timeIntervalSince(cached.at) < focusCacheLifetime {
            return FinderRules.isTextFocus(cached.role)
        }
        // Called from the tap's thread: Finder gets a short timeout and never a main-thread hop.
        let role = AXWindowTools.focusedRole(for: pid, timeout: focusTimeout)
        lock.withLock { focusCache = (pid, Date(), role) }
        return FinderRules.isTextFocus(role)
    }
}
