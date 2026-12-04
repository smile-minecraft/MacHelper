import Foundation
import Testing
@testable import MacHelper

/// What the Finder hint panel does when its time is up, checked as a decision instead of by
/// watching a panel fade out.
///
/// The panel is a shared, non-activating `NSPanel` that a Finder action raises; nothing about it is
/// safe to instantiate in a test. The two questions that decide whether it ever leaves the screen
/// are pure, so they are asked here: which step the hide takes, and whether a finished fade-out
/// still has to order the panel out.
@Suite("Finder hint panel hide step")
@MainActor
struct FinderHUDHideTests {

    /// With Reduce Motion there is no fade to run, so the panel has to leave at once. Before the
    /// fix this branch did nothing at all and the hint stayed on screen for the rest of the session.
    @Test func reduceMotionOrdersThePanelOutImmediately() {
        #expect(FinderHUD.hideAction(reduced: true) == .orderOutNow)
        #expect(FinderHUD.hideAction(reduced: false) == .fadeOutThenOrderOutIfStillHidden)
    }

    /// A fade-out only makes the panel invisible; it stays in the window list until it is ordered
    /// out. The completion handler orders it out, unless a newer hint faded it back in meanwhile.
    @Test func aFinishedFadeOutOrdersThePanelOutOnlyWhileNothingShowedItAgain() {
        #expect(FinderHUD.ordersOutAfterFadeOut(alpha: 0, isVisible: false),
                "an invisible panel that nothing re-showed must be ordered out")
        #expect(FinderHUD.ordersOutAfterFadeOut(alpha: 0.004, isVisible: false),
                "the fade stops a hair above zero; that is still invisible")
        #expect(!FinderHUD.ordersOutAfterFadeOut(alpha: 0, isVisible: true),
                "a newer hint took the panel over during the fade: it must stay on screen")
        #expect(!FinderHUD.ordersOutAfterFadeOut(alpha: 1, isVisible: true))
        #expect(!FinderHUD.ordersOutAfterFadeOut(alpha: 0.6, isVisible: false),
                "a fade that is still running is not finished")
    }
}
