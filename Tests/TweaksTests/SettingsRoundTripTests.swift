import CoreGraphics
import Foundation
import Testing
@testable import Tweaks

/// tweaks.json is written by one process and read by another; what goes in must come back out.
@Suite struct SettingsRoundTripTests {
    private func roundTrip(_ settings: TweakSettings) throws -> TweakSettings {
        try JSONDecoder().decode(TweakSettings.self, from: JSONEncoder().encode(settings))
    }

    @Test func wholeNumberSecondsSurviveTheFile() throws {
        for seconds in [1.0, 2.0, 3.0, 0.8] {
            var settings = TweakSettings()
            let stored = settings.setValue("holdSeconds", for: .inputQuitGuard, to: .double(seconds))
            #expect(stored)
            #expect(try roundTrip(settings).double("holdSeconds", for: .inputQuitGuard) == seconds)
        }
        // The CLI may also hand over an int for a double option.
        var settings = TweakSettings()
        let storedInt = settings.setValue("holdSeconds", for: .inputQuitGuard, to: .int(2))
        #expect(storedInt)
        #expect(settings.double("holdSeconds", for: .inputQuitGuard) == 2)
    }

    @Test func oneUnreadableValueDropsOnlyThatValue() throws {
        let json = #"""
        {"input.quit-guard": {"enabled": true, "futureObject": {"a": 1}, "futureNull": null,
                              "mixed": [1, "a"], "holdSeconds": 1.5, "guardCloseWindow": "yes"}}
        """#
        let settings = try JSONDecoder().decode(TweakSettings.self, from: Data(json.utf8))
        #expect(settings.isEnabled(.inputQuitGuard))
        #expect(settings.double("holdSeconds", for: .inputQuitGuard) == 1.5)
        #expect(!settings.bool("guardCloseWindow", for: .inputQuitGuard))   // wrong type → default
    }

    @Test func aTweakNotInThisBuildIsNeverOnFromTheFile() throws {
        let json = #"{"finder.column-autosize": {"enabled": true}, "music.block-autolaunch": {"enabled": true}}"#
        let settings = try JSONDecoder().decode(TweakSettings.self, from: Data(json.utf8))
        #expect(!settings.isEnabled(.finderColumnAutosize))
        #expect(settings.isEnabled(.musicBlockAutolaunch))
    }

    /// A tweaks.json written before the folder options existed has no folder keys: decoding must
    /// keep working and the new options read back as their catalog defaults, not as empty strings.
    @Test func anOldTweaksFileWithoutFolderKeysLoadsWithDefaults() throws {
        let json = #"{ "finder.new-file": { "enabled": true, "shortcut": "ctrl+option+n", "baseName": "Notes" } }"#
        let settings = try JSONDecoder().decode(TweakSettings.self, from: Data(json.utf8))
        #expect(settings.isEnabled(.finderNewFile))
        #expect(settings.string("shortcut", for: .finderNewFile) == "ctrl+option+n")
        #expect(settings.string("folderShortcut", for: .finderNewFile) == "ctrl+option+shift+n")
        #expect(settings.string("folderBaseName", for: .finderNewFile) == "untitled folder")
        // The recorded default parses, and differs from both the file chord and Finder's ⇧⌘N.
        let folder = try #require(TweakShortcut.parse(settings.string("folderShortcut", for: .finderNewFile)))
        #expect(folder == TweakShortcut(keyCode: FinderRules.keyN,
                                        flags: TweakRules.controlFlag | TweakRules.alternateFlag | TweakRules.shiftFlag))
        #expect(folder != TweakShortcut.parse("ctrl+option+n"))
        #expect(folder != TweakShortcut(keyCode: FinderRules.keyN,
                                        flags: TweakRules.commandFlag | TweakRules.shiftFlag))
    }

    @Test func modifierBitsMatchCoreGraphics() {
        #expect(TweakRules.controlFlag == CGEventFlags.maskControl.rawValue)
        #expect(TweakRules.alternateFlag == CGEventFlags.maskAlternate.rawValue)
        #expect(TweakRules.shiftFlag == CGEventFlags.maskShift.rawValue)
        #expect(TweakRules.commandFlag == CGEventFlags.maskCommand.rawValue)
    }
}
