import Foundation
import Testing
@testable import Tweaks

/// `tweaks.json` is written by the app and the CLI and read back by the other side, so every stored
/// value has to come back as the same value. A value that changes shape in the file is a setting that
/// silently differs between what the person chose and what the tweak does.
@Suite struct TweaksHelperStateMachineSettingsRoundTripTests {
    /// Every option of every tweak, with values on both sides of each declared range.
    private func candidateValues() -> [(TweakID, String, TweakValue)] {
        var values: [(TweakID, String, TweakValue)] = []
        for definition in TweakCatalog.all {
            for option in definition.options {
                switch option.kind {
                case .bool:
                    values.append((definition.id, option.id, .bool(true)))
                    values.append((definition.id, option.id, .bool(false)))
                case .int:
                    values.append((definition.id, option.id, .int(0)))
                    values.append((definition.id, option.id, .int(1)))
                    values.append((definition.id, option.id, .int(-1)))
                    values.append((definition.id, option.id, .int(Int(option.minimum ?? 0))))
                    values.append((definition.id, option.id, .int(Int(option.maximum ?? 100))))
                case .double:
                    values.append((definition.id, option.id, .double(0)))
                    values.append((definition.id, option.id, .double(0.5)))
                    values.append((definition.id, option.id, .double(1)))
                    values.append((definition.id, option.id, .double(option.minimum ?? 0)))
                    values.append((definition.id, option.id, .double(option.maximum ?? 10)))
                    values.append((definition.id, option.id, .int(2)))
                case .string, .enumeration:
                    values.append((definition.id, option.id, .string("plain")))
                    values.append((definition.id, option.id, .string("")))
                    values.append((definition.id, option.id, .string("2024")))
                    values.append((definition.id, option.id, .string("1.5")))
                    values.append((definition.id, option.id, .string("true")))
                    values.append((definition.id, option.id, .string("a/b:c")))
                    for allowed in option.allowedValues ?? [] {
                        values.append((definition.id, option.id, .string(allowed)))
                    }
                case .appList:
                    values.append((definition.id, option.id, .stringList([])))
                    values.append((definition.id, option.id, .stringList(["com.apple.Safari"])))
                    values.append((definition.id, option.id, .stringList(["a", "b", "c"])))
                }
            }
        }
        values.append((.finderNewFile, "baseName", .string("Untitled")))  // the default, which is not stored
        values.append((.inputQuitGuard, "holdSeconds", .double(0.6)))
        values.append((.inputQuitGuard, "holdSeconds", .double(2.0)))
        return values
    }

    /// A value the rules accepted is the value the file gives back: no shape change, no dropped
    /// option, no default silently replacing the stored value. The one documented exception is a
    /// whole number handed to a double option, which JSON cannot tell apart from an int: the option
    /// normalises it to a double on the way in, and that is what comes back out.
    @Test func everyAcceptedValueComesBackUnchanged() throws {
        for (id, option, value) in candidateValues() {
            var settings = TweakSettings()
            guard settings.setValue(option, for: id, to: value) else { continue }
            let definition = try #require(TweakCatalog.definition(for: id).option(option))
            let expected = definition.normalized(value)
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(TweakSettings.self, from: data)
            let read = decoded.value(option, for: id)
            #expect(read == expected, "\(id.rawValue).\(option) stored \(value) came back \(read) via \(String(decoding: data, as: UTF8.self))")
            // And it must survive a second trip, which is what the CLI does: read, change, write.
            let again = try JSONDecoder().decode(TweakSettings.self, from: JSONEncoder().encode(decoded))
            #expect(again.value(option, for: id) == expected, "\(id.rawValue).\(option) drifted on the second trip")
        }
    }

    /// The same for the enabled flag, including the tweaks this build lists as coming soon.
    @Test func everyEnabledFlagComesBackUnchanged() throws {
        for id in TweakID.allCases {
            var settings = TweakSettings()
            let stored = settings.setEnabled(id, true)
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(TweakSettings.self, from: data)
            if stored {
                #expect(decoded.isEnabled(id), "\(id.rawValue) was stored but came back off")
            } else {
                #expect(!decoded.isEnabled(id), "\(id.rawValue) is not available but came back on")
            }
        }
    }

    /// An arbitrary sequence of writes to one tweak round-trips as its final state, whatever order
    /// the writes arrived in: the file has no history, only the last value of each option.
    @Test func anySequenceOfWritesRoundTripsAsItsFinalState() {
        TweaksStateMachineFuzz.check({ generator in
            (0..<10).map { _ in
                let values = self.candidateValues()
                return (0..<(1 + generator.int(below: 6))).map { _ in values[generator.int(below: values.count)] }
            }
        }, { writesPerSequence in
            for writes in writesPerSequence {
                var settings = TweakSettings()
                var expected: [String: [String: TweakValue]] = [:]
                var expectedEnabled: [TweakID: Bool] = [:]
                for (id, option, value) in writes {
                    if settings.setValue(option, for: id, to: value) {
                        let definition = TweakCatalog.definition(for: id).option(option)
                        // A whole number handed to a double option normalises to a double on the way
                        // in (JSON cannot tell 2 from 2.0), which the round-trip test above documents.
                        let stored = definition?.normalized(value) ?? value
                        if stored == definition?.defaultValue { expected[id.rawValue]?[option] = nil }
                        else { expected[id.rawValue, default: [:]][option] = stored }
                    }
                }
                guard let data = try? JSONEncoder().encode(settings),
                      let decoded = try? JSONDecoder().decode(TweakSettings.self, from: data) else { continue }
                for id in TweakID.allCases {
                    for option in TweakCatalog.definition(for: id).options {
                        let expectedValue = expected[id.rawValue]?[option.id] ?? option.defaultValue
                        let read = decoded.value(option.id, for: id)
                        if read != expectedValue {
                            return "\(id.rawValue).\(option.id) expected \(expectedValue) read \(read) after \(writes)"
                        }
                    }
                    if decoded.isEnabled(id) != (expectedEnabled[id] ?? false) {
                        return "\(id.rawValue) enabled flag disagreed after \(writes)"
                    }
                }
            }
            return nil
        })
    }

    /// Nothing a person cannot be running is ever on: a tweak this build does not implement stays off
    /// whatever the file says, and a corrupt file only loses the entries it cannot read.
    @Test func onlyAvailableTweaksAreEverOnAndBadEntriesOnlyDropThemselves() throws {
        var settings = TweakSettings()
        for id in TweakID.allCases where !TweakCatalog.isAvailable(id) {
            let stored = settings.setEnabled(id, true)
            #expect(!stored, "\(id.rawValue) is not implemented but accepted an enable")
        }
        let json = #"""
        {"finder.new-file": {"enabled": true, "baseName": 5, "template": "docx", "shortcut": ["a"]},
         "finder.column-autosize": {"enabled": true, "nonsense": {"a": 1}},
         "not.a.tweak": {"enabled": true},
         "input.quit-guard": null,
         "dock.click-action": {"enabled": true, "action": "minimize", "cycleWindows": "yes"}}
        """#
        let decoded = try JSONDecoder().decode(TweakSettings.self, from: Data(json.utf8))
        #expect(decoded.isEnabled(.finderNewFile))
        #expect(decoded.string("baseName", for: .finderNewFile) == FinderNewFileRules.defaultBaseName)
        #expect(decoded.string("template", for: .finderNewFile) == "text")
        #expect(!decoded.isEnabled(.finderColumnAutosize))
        #expect(!decoded.isEnabled(.inputQuitGuard))
        #expect(decoded.isEnabled(.dockClickAction))
        #expect(decoded.string("action", for: .dockClickAction) == "minimize")
        #expect(decoded.bool("cycleWindows", for: .dockClickAction) == false)
    }

    /// Writing defaults removes the entry instead of storing it, so a value equal to the default can
    /// never be frozen into the file and outlive a change of that default.
    @Test func storingTheDefaultLeavesNoTrace() throws {
        for definition in TweakCatalog.all {
            for option in definition.options {
                var settings = TweakSettings()
                let stored = settings.setValue(option.id, for: definition.id, to: option.defaultValue)
                #expect(stored)
                let json = try JSONEncoder().encode(settings)
                let text = String(decoding: json, as: UTF8.self)
                #expect(!text.contains(option.id), "\(definition.id.rawValue).\(option.id) kept its default in \(text)")
            }
        }
    }
}

/// Shortcuts are stored as text a person can edit, so parsing and printing have to agree: the text the
/// app prints must parse back to the same shortcut, or saving and reopening a setting changes it.
@Suite struct TweaksHelperStateMachineShortcutTests {
    /// The text form of a shortcut is its own canonical spelling: printing and parsing again gives the
    /// same shortcut and the same string.
    @Test func thePrintedFormParsesBackToItself() {
        var generator = TweaksStateMachineFuzz.SeededGenerator(seed: 7)
        let modifiers = ["ctrl", "opt", "shift", "cmd", "control", "option", "alt", "command"]
        let keys = Array(TweakShortcut.keyCodes.keys.sorted())
        var checked = 0
        for _ in 0..<500 {
            let count = 1 + generator.int(below: 4)
            var parts: [String] = []
            for _ in 0..<count { parts.append(modifiers[generator.int(below: modifiers.count)]) }
            parts.append(keys[generator.int(below: keys.count)])
            let text = parts.joined(separator: "+")
            guard let shortcut = TweakShortcut.parse(text) else { continue }
            checked += 1
            let printed = shortcut.description
            guard let again = TweakShortcut.parse(printed) else {
                Issue.record("printed \(text) as \(printed), which does not parse back")
                return
            }
            #expect(again == shortcut, "\(text) → \(printed) → \(again)")
            #expect(again.description == printed, "printing is not idempotent for \(text)")
        }
        #expect(checked > 50)
    }

    /// The two shortcut types describe the same key combinations for every key they share: one
    /// anchors a CGEvent, the other a Carbon hot key, so a key must mean the same code in both.
    /// (Each table also has keys of its own — punctuation only Carbon registers — and a key either
    /// table does not know is refused by that table, not a disagreement.)
    @Test func theTwoShortcutTypesAgreeOnEverySharedKey() {
        // Keys both tables know, minus the ones TweakShortcut's tokenizer cannot express ("-" is a
        // separator there): for those the text forms differ by design.
        let shared = TweakShortcut.keyCodes.keys
            .filter { HotKeyShortcut.keyCodes[$0] != nil && $0 != "-" }
            .sorted()
        #expect(!shared.isEmpty)
        for key in shared {
            #expect(TweakShortcut.keyCodes[key] == HotKeyShortcut.keyCodes[key],
                    "key \(key) is \(TweakShortcut.keyCodes[key] ?? 0) for the tap but \(HotKeyShortcut.keyCodes[key] ?? 0) for Carbon")
        }

        var generator = TweaksStateMachineFuzz.SeededGenerator(seed: 11)
        let modifiers = ["ctrl", "opt", "shift", "cmd"]
        var checked = 0
        for _ in 0..<500 {
            let count = 1 + generator.int(below: 3)
            var parts: [String] = []
            for _ in 0..<count { parts.append(modifiers[generator.int(below: modifiers.count)]) }
            parts.append(shared[generator.int(below: shared.count)])
            let text = parts.joined(separator: "+")
            let tweak = TweakShortcut.parse(text)
            let hot = HotKeyShortcut.parse(text)
            // The modifier rule must be the same rule in both: ⌘, ⌃ or ⌥ is required, ⇧ alone is not.
            let hasStrongModifier = parts.dropLast().contains { ["ctrl", "opt", "cmd"].contains($0) }
            if hasStrongModifier {
                #expect(tweak != nil, "TweakShortcut refused \(text)")
                #expect(hot != nil, "HotKeyShortcut refused \(text)")
                if tweak != nil, hot != nil { checked += 1 }
            } else {
                #expect(tweak == nil, "TweakShortcut accepted a ⇧-only shortcut \(text)")
                #expect(hot == nil, "HotKeyShortcut accepted a ⇧-only shortcut \(text)")
            }
        }
        #expect(checked > 50)
    }

    /// The status line a person sees explains a shortcut that does nothing and stays silent about one
    /// that works, for every text the parser accepts.
    @Test func theStatusExplainsExactlyTheShortcutsThatCannotWork() {
        var generator = TweaksStateMachineFuzz.SeededGenerator(seed: 13)
        let alphabet = Array("ctrl+opt shifcmd=&[]- 12wW⌃⌥⇧⌘+")
        for _ in 0..<400 {
            let text = String((0..<(1 + generator.int(below: 12))).map { _ in
                alphabet[generator.int(below: alphabet.count)]
            })
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let reason = HotKeyShortcut.statusReason(for: text, refused: false)
            let parses = HotKeyShortcut.parse(trimmed) != nil
            if parses {
                #expect(reason == nil, "a working shortcut \(text.debugDescription) reported \(String(describing: reason))")
            } else {
                #expect(reason != nil, "a typo \(text.debugDescription) reported nothing")
                #expect(reason?.contains(trimmed) == true, "the reason does not quote \(trimmed.debugDescription)")
            }
            // A refused but well-formed shortcut says so; a typo keeps its own message.
            if parses {
                #expect(HotKeyShortcut.statusReason(for: text, refused: true) == "global shortcut unavailable")
            }
        }
    }
}
