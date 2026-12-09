import Foundation
import Testing
import Tweaks

/// The recorder writes tweaks.json text, so its output has to be exactly what the existing
/// parsers read back — the same parsers the CLI's `tweaks set` walks through.
@Suite struct ShortcutFormatTests {
    // CGEventFlags bits, as TweakRules names them.
    private let control: UInt64 = TweakRules.controlFlag
    private let optionFlag: UInt64 = TweakRules.alternateFlag
    private let shift: UInt64 = TweakRules.shiftFlag
    private let command: UInt64 = TweakRules.commandFlag

    private func keyCode(_ key: String) throws -> UInt16 {
        try #require(TweakShortcut.keyCodes[key])
    }

    @Test func tweakShortcutFormatRoundTripsThroughParse() throws {
        let n = try keyCode("n")
        let text = try #require(TweakShortcut.format(keyCode: n, flags: control | optionFlag))
        #expect(text == "ctrl+opt+n")
        #expect(TweakShortcut.parse(text) == TweakShortcut(keyCode: n, flags: control | optionFlag))
        #expect(TweakShortcut.parse("ctrl+option+n") == TweakShortcut.parse(text),
                "the old spelling and the recorded spelling describe the same shortcut")
    }

    @Test func tweakShortcutFormatKeepsEveryModifier() throws {
        let text = try #require(TweakShortcut.format(keyCode: try keyCode("k"), flags: control | optionFlag | shift | command))
        #expect(text == "ctrl+opt+shift+cmd+k")
        #expect(TweakShortcut.parse(text)?.flags == control | optionFlag | shift | command)
    }

    @Test func hotKeyFormatRoundTripsThroughParse() throws {
        let modifiers = HotKeyShortcut.controlMask | HotKeyShortcut.optionMask
        let w = try keyCode("w")
        let text = try #require(HotKeyShortcut.format(keyCode: w, carbonModifiers: modifiers))
        #expect(text == "ctrl+opt+w")
        let parsed = try #require(HotKeyShortcut.parse(text))
        #expect(parsed.keyCode == w)
        #expect(parsed.carbonModifiers == modifiers)
        #expect(parsed.description == text)
    }

    /// The recorder uses one text for both tweaks: whatever it formats, each side's own parser
    /// must accept it, or the shortcut would be saved but never fire.
    @Test func oneRecordedTextServesBothParsers() throws {
        let n = try keyCode("n")
        let tweakText = try #require(TweakShortcut.format(keyCode: n, flags: control | optionFlag | command))
        #expect(HotKeyShortcut.parse(tweakText) != nil)
        #expect(TweakShortcut.parse(tweakText) != nil)

        let hotKeyText = try #require(HotKeyShortcut.format(keyCode: n,
                                                            carbonModifiers: HotKeyShortcut.controlMask
                                                                | HotKeyShortcut.optionMask | HotKeyShortcut.commandMask))
        #expect(TweakShortcut.parse(hotKeyText) != nil)
        #expect(hotKeyText == tweakText, "both formatters spell the same combination the same way")
    }

    /// Every key both tables know survives format → parse on both sides.
    @Test func everySharedKeyRoundTrips() throws {
        let shared = TweakShortcut.keyCodes.keys.filter { HotKeyShortcut.keyCodes[$0] != nil }.sorted()
        #expect(!shared.isEmpty)
        for key in shared {
            let code = try #require(TweakShortcut.keyCodes[key])
            let tweakText = try #require(TweakShortcut.format(keyCode: code, flags: control | optionFlag))
            #expect(TweakShortcut.parse(tweakText)?.keyCode == code, "TweakShortcut lost \(key)")
            let hotKeyText = try #require(HotKeyShortcut.format(keyCode: code,
                                                                carbonModifiers: HotKeyShortcut.controlMask | HotKeyShortcut.optionMask))
            #expect(HotKeyShortcut.parse(hotKeyText)?.keyCode == code, "HotKeyShortcut lost \(key)")
        }
    }

    @Test func bareAndShiftOnlyKeysAreRefused() throws {
        let n = try keyCode("n")
        #expect(TweakShortcut.format(keyCode: n, flags: 0) == nil, "a bare key would steal N from every app")
        #expect(TweakShortcut.format(keyCode: n, flags: shift) == nil, "⇧ alone only types a capital N")
        #expect(HotKeyShortcut.format(keyCode: n, carbonModifiers: 0) == nil)
        #expect(HotKeyShortcut.format(keyCode: n, carbonModifiers: HotKeyShortcut.shiftMask) == nil)
        // The existing parse rule the recorder inherits.
        #expect(TweakShortcut.parse("n") == nil)
        #expect(TweakShortcut.parse("shift+n") == nil)
        #expect(HotKeyShortcut.parse("n") == nil)
        #expect(HotKeyShortcut.parse("shift+n") == nil)
    }

    @Test func unknownKeysAreRefused() {
        #expect(TweakShortcut.format(keyCode: 999, flags: control) == nil)
        #expect(HotKeyShortcut.format(keyCode: 999, carbonModifiers: HotKeyShortcut.controlMask) == nil)
    }

    /// Caps Lock and the numeric-keypad bits ride along on real key events; they are not part
    /// of a shortcut and must not leak into the stored text.
    @Test func unrelatedFlagBitsDoNotLeak() throws {
        let text = try #require(TweakShortcut.format(keyCode: try keyCode("n"), flags: control | (1 << 16) | (1 << 21)))
        #expect(text == "ctrl+n")
    }

    /// The stored defaults round-trip: the renderer's own default and the empty (no shortcut)
    /// default of the menu-bar hotkey.
    @Test func storedDefaultsStillParse() throws {
        let n = try keyCode("n")
        #expect(TweakShortcut.parse("ctrl+option+n") == TweakShortcut(keyCode: n, flags: control | optionFlag))
        #expect(HotKeyShortcut.parse("") == nil, "an empty hotkey means no shortcut, and stays that way")
    }

    /// What the CLI accepts is the option's own validation: the recorded text must pass it and
    /// land in tweaks.json as the same string.
    @Test func recordedTextPassesTheOptionsOwnValidation() throws {
        var settings = TweakSettings()
        let finder = TweakCatalog.definition(for: .finderNewFile).option("shortcut")
        let recorded = try #require(TweakShortcut.format(keyCode: try keyCode("n"), flags: control | optionFlag))
        #expect(finder?.parse(recorded) == .string(recorded))
        let finderSaved = settings.setValue("shortcut", for: .finderNewFile, to: .string(recorded))
        #expect(finderSaved)
        #expect(settings.string("shortcut", for: .finderNewFile) == recorded)

        let menu = TweakCatalog.definition(for: .windowSwitcherMenu).option("hotkey")
        let hotKeyText = try #require(HotKeyShortcut.format(keyCode: try keyCode("w"),
                                                            carbonModifiers: HotKeyShortcut.controlMask | HotKeyShortcut.optionMask))
        #expect(menu?.parse(hotKeyText) == .string(hotKeyText))
        let hotKeySaved = settings.setValue("hotkey", for: .windowSwitcherMenu, to: .string(hotKeyText))
        #expect(hotKeySaved)
        #expect(settings.string("hotkey", for: .windowSwitcherMenu) == hotKeyText)
    }
}
