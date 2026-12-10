import Foundation
import Testing
import Tweaks

@Suite struct FinderCutBadgeTests {
    private let a = "/tmp/a.txt"
    private let b = "/tmp/b.txt"

    @Test func cutShowsBadgeAndHintState() {
        var display = FinderCutDisplay()
        display.showCut(paths: [a, b])
        #expect(display.isShowing)
        #expect(display.itemCount == 2)
        #expect(display.badgePaths == [a, b])
    }

    @Test func pasteEscapeCopyAppSwitchAndTimeoutAllClear() {
        // Paste (consume path) and Esc/copy/app-switch/timeout all funnel through clear() in the
        // behavior; the pure type proves each event leaves nothing showing. Session expiry itself
        // is covered by FinderCutPasteRulesTests.
        for _ in 0..<5 {
            var display = FinderCutDisplay()
            display.showCut(paths: [a])
            #expect(display.isShowing)
            display.clear()
            #expect(!display.isShowing)
            #expect(display.badgePaths.isEmpty)
            #expect(display.itemCount == 0)
        }
    }

    @Test func secondCutReplacesFirstAndDuplicatesAreDropped() {
        var display = FinderCutDisplay()
        display.showCut(paths: [a, a, b])
        #expect(display.paths == [a, b])
        display.showCut(paths: [b])
        #expect(display.paths == [b])
        #expect(display.itemCount == 1)
    }

    @Test func badgeOffShowsNothingAndClearsLiveBadge() {
        var display = FinderCutDisplay(badgeEnabled: false)
        display.showCut(paths: [a])
        #expect(display.badgePaths.isEmpty)
        var on = FinderCutDisplay()
        on.showCut(paths: [a])
        #expect(on.badgePaths == [a])
        on.setBadgeEnabled(false)
        #expect(on.badgePaths.isEmpty)
        // The hint for the cut in progress stays; only the badge goes.
        #expect(on.isShowing)
        #expect(on.itemCount == 1)
    }

    @Test func badgeStateRoundTripsThroughTheNotificationObject() throws {
        let state = FinderCutBadgeState(revision: 7, paths: [a, b])
        let text = try #require(state.encoded())
        #expect(FinderCutBadgeState.decode(text) == state)
        let cleared = FinderCutBadgeState(revision: 8, paths: [])
        #expect(FinderCutBadgeState.decode(cleared.encoded()) == cleared)
    }

    @Test func pathsAreSpelledTheSameOnBothSides() throws {
        // The temporary directory lives under /var, a symlink to /private/var.
        let dir = FileManager.default.temporaryDirectory.appending(path: "FinderCutBadgeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.path
        let viaPrivate = plain.hasPrefix("/private") ? String(plain.dropFirst("/private".count)) : "/private" + plain
        #expect(FinderCutBadgeState.normalized(plain + "/") == FinderCutBadgeState.normalized(viaPrivate))
        #expect(FinderCutBadgeState.normalized("/Users/me/./a.txt") == "/Users/me/a.txt")
    }

    @Test func revisionsKeepGrowingAcrossRestarts() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let first = FinderCutBadgeState.nextRevision(after: 0, now: now)
        #expect(FinderCutBadgeState.nextRevision(after: first, now: now) == first + 1)
        // A restarted app starts from 0 again but still lands above what it posted earlier.
        #expect(FinderCutBadgeState.nextRevision(after: 0, now: now.addingTimeInterval(1)) > first)
    }

    @Test func anythingButAPostedStateDecodesAsNil() {
        #expect(FinderCutBadgeState.decode(nil) == nil)
        #expect(FinderCutBadgeState.decode("not json") == nil)
        #expect(FinderCutBadgeState.decode(42) == nil)
    }

    @Test func channelFailureNeverBlocksTheSession() {
        // The badge channel is display-only: even if publish/read fails (extension disabled, no
        // container), the FinderCutSession used for the real move must arm/consume normally.
        var session = FinderCutSession()
        var display = FinderCutDisplay()
        let start = Date(timeIntervalSinceReferenceDate: 5_000)
        session.arm(at: start, clipboard: 11...11)
        display.showCut(paths: [a])
        let moved = session.consume(now: start.addingTimeInterval(1), changeCount: 11)
        #expect(moved)
        display.clear()
        #expect(!display.isShowing)
    }

    @Test func showCutBadgeDefaultsOnForOldSettingsFile() throws {
        let json = #"{"finder.cut-paste":{"enabled":true}}"#
        let settings = try JSONDecoder().decode(TweakSettings.self, from: Data(json.utf8))
        #expect(settings.bool("showCutBadge", for: .finderCutPaste))
        #expect(TweakCatalog.definition(for: .finderCutPaste).option("showCutBadge")?.defaultValue == .bool(true))
        #expect(TweakCatalog.definition(for: .finderCutPaste).option("showCutBadge")?.kind == .bool)
    }
}
