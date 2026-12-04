import CoreGraphics
import Testing
import Tweaks
@testable import MacHelper

/// The quit guard runs on the event tap's thread and swallows ⌘Q before the app sees it. The only way
/// it gives the press back is by reposting a copy of the key-down the tap took, so:
///
/// - when the tap cannot take that copy, there is nothing to repost and the press must not be held at
///   all — otherwise ⌘Q does nothing at all until the guard is turned off;
/// - a press the guard stops holding (turning the guard off, a reset, another app in front) must take
///   its copy with it, or the guard posts a ⌘Q nobody pressed.
@Suite struct TweaksHelperStateMachineQuitGuardBehaviorTests {
    private static let keyQ: CGKeyCode = 12

    /// A hold long enough that no test ever lets it elapse: a completed hold posts a real ⌘Q.
    private func settings(holdSeconds: Double = 5) -> TweakSettings {
        var settings = TweakSettings()
        _ = settings.setValue("holdSeconds", for: .inputQuitGuard, to: .double(holdSeconds))
        return settings
    }

    private func press(_ keyCode: CGKeyCode = keyQ, flags: CGEventFlags = .maskCommand) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
        event?.flags = flags
        return event!
    }

    private func configuration(_ behavior: QuitGuardBehavior, enabled: Bool = true) {
        behavior.configure(enabled: enabled, settings: settings(), frontmostBundleID: "com.apple.Safari")
    }

    /// The tap could not copy the event it swallowed: the press is released instead of held, so the app
    /// sees ⌘Q and the guard does not wait for a hold it could never repost.
    @Test func aPressThatCannotBeCopiedIsLetThrough() {
        let behavior = QuitGuardBehavior(copyEvent: { _ in nil })
        configuration(behavior)
        let outcome = behavior.handle(.keyDown, press())
        guard let outcome, case .suppress = outcome else {
            #expect(behavior.pendingHoldCount == 0)
            return
        }
        Issue.record("the guard swallowed a press it has no copy to repost")
    }

    /// A press the machine still holds after such a failure would also swallow its release and the
    /// next press, so the machine goes back to how it was: the release passes too and a second press
    /// is a fresh one.
    @Test func aPressThatCannotBeCopiedLeavesNoHoldBehind() {
        let behavior = QuitGuardBehavior(copyEvent: { _ in nil })
        configuration(behavior)
        _ = behavior.handle(.keyDown, press())
        let release = behavior.handle(.keyUp, press())
        guard let release, case .suppress = release else {
            #expect(behavior.pendingHoldCount == 0)
            return
        }
        Issue.record("the guard swallowed the release of a press it never held")
    }

    /// Turning the guard off drops the press it was holding, and the copy goes with it.
    @Test func turningTheGuardOffDropsTheCopy() {
        let behavior = QuitGuardBehavior()
        configuration(behavior)
        let outcome = behavior.handle(.keyDown, press())
        guard let outcome, case .suppress = outcome else {
            Issue.record("the guard did not hold a plain ⌘Q")
            return
        }
        #expect(behavior.pendingHoldCount == 1)
        configuration(behavior, enabled: false)
        #expect(behavior.pendingHoldCount == 0)
    }

    /// A reset is what the engine does when the event tap stops; nothing may stay queued for reposting.
    @Test func aResetDropsTheCopy() {
        let behavior = QuitGuardBehavior()
        configuration(behavior)
        let outcome = behavior.handle(.keyDown, press())
        guard let outcome, case .suppress = outcome else {
            Issue.record("the guard did not hold a plain ⌘Q")
            return
        }
        #expect(behavior.pendingHoldCount == 1)
        behavior.reset()
        #expect(behavior.pendingHoldCount == 0)
    }
}
