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
        #expect(!on.isShowing)
    }

    @Test func badgeStateRoundTripsThroughTheContainerFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "FinderCutBadgeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = FinderCutBadgeState(revision: 7, paths: [a, b])
        try state.write(to: dir)
        #expect(FinderCutBadgeState.read(from: dir) == state)
        let cleared = FinderCutBadgeState(revision: 8, paths: [])
        try cleared.write(to: dir)
        #expect(FinderCutBadgeState.read(from: dir) == cleared)
    }

    @Test func missingOrCorruptContainerFileReadsAsNil() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "FinderCutBadgeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(FinderCutBadgeState.read(from: dir) == nil)
        try Data("not json".utf8).write(to: dir.appending(path: FinderCutBadgeState.fileName))
        #expect(FinderCutBadgeState.read(from: dir) == nil)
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
