import Foundation
import Testing
@testable import MacHelper

/// Launch modes that are not a session. Each one finishes on its own or drives a single page, so
/// the app must not start Sparkle or install the Finder menu channel for it: an update check would
/// outlive the run, and a click the channel holds would never be consumed.
@Suite struct NonSessionLaunchModeTests {
    /// Every one-shot and diagnostic flag the app knows, with the argument each one takes.
    private static let nonSessionArguments: [[String]] = [
        ["--measure-pages", "pages.json"],
        ["--launch-timing", "launch.json"],
        ["--tweaks-only"],
        ["--dump-window-menu"],
        ["--dump-mission-control"],
        ["--selftest"],
        ["--accessibility-probe"],
        ["--snapshot", "shots"],
        ["--snapshot-demo", "shots"],
        ["--snapshot-window", "shots"],
        ["--snapshot-settings"],
        ["--snapshot-popover"],
        ["--snapshot-section", "overview"],
        ["--snapshot-mascot", "shots"],
        ["--snapshot-disk", "/", "shots"],
        ["--snapshot-material", "frosted"],
        ["--export-icon-template", "dir"],
        ["--export-mascot-gif", "slime.gif"],
        ["--export-mascot-icon", "dir"],
    ]

    @Test func everyOneShotLaunchModeStaysOutOfTheSession() {
        for arguments in Self.nonSessionArguments {
            #expect(AppDelegate.isNonSessionLaunch(["MacHelper"] + arguments), "\(arguments)")
        }
    }

    @Test func anOrdinaryLaunchIsASession() {
        #expect(!AppDelegate.isNonSessionLaunch(["MacHelper"]))
        // A demo reading, the monitor probe and a forced appearance all keep the normal session.
        #expect(!AppDelegate.isNonSessionLaunch(["MacHelper", "--demo-battery"]))
        #expect(!AppDelegate.isNonSessionLaunch(["MacHelper", "--monitor-probe"]))
        #expect(!AppDelegate.isNonSessionLaunch(["MacHelper", "--dark"]))
    }
}
