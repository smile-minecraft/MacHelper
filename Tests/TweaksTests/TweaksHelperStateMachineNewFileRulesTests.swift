import Foundation
import Testing
@testable import Tweaks

/// Naming rules for the file the Finder tweak creates. They are pure, and they are the last thing
/// between a person's setting and a file on disk, so every generated name has to be usable as-is.
@Suite struct TweaksHelperStateMachineNewFileRulesTests {
    private static let reserved = CharacterSet(charactersIn: "/:").union(.controlCharacters)

    /// A sanitized name is a name: no separators, no control characters, not hidden, not empty, and
    /// already in the form the uniqueness check and the file system compare.
    @Test func aSanitizedBaseNameIsAlwaysUsable() {
        TweaksStateMachineFuzz.check({ generator in
            let alphabet: [Character] = Array("ab/:. \t\n\u{0}\u{7}XYZ-_") + ["\u{1F600}"]
            return (0..<10).map { _ in
                String((0..<(1 + generator.int(below: 160))).map { _ in
                    alphabet[generator.int(below: alphabet.count)]
                })
            }
        }, { names in
            for raw in names {
                let name = FinderNewFileRules.sanitizedBaseName(raw)
                if name.isEmpty { return "empty name from \(raw.debugDescription)" }
                if name.hasPrefix(".") { return "hidden name from \(raw.debugDescription)" }
                if name.rangeOfCharacter(from: Self.reserved) != nil {
                    return "separator or control character survived \(raw.debugDescription) → \(name.debugDescription)"
                }
                // The rules trim the name; a name the file system would trim again is not the name
                // the uniqueness check compared, so the next file could overwrite this one.
                if name != name.trimmingCharacters(in: .whitespacesAndNewlines) {
                    return "untrimmed name \(raw.debugDescription) → \(name.debugDescription)"
                }
                if name.count > 120 { return "name longer than the cap: \(name.count)" }
            }
            return nil
        })
    }

    /// The unique name never collides with what is already there, and it keeps the extension the
    /// template asked for.
    @Test func aUniqueNameNeverCollidesAndKeepsItsExtension() {
        TweaksStateMachineFuzz.check({ generator in
            (0..<8).map { _ in
                let base = ["Untitled", "Notes", "a b", "Report", "x"][generator.int(below: 5)]
                let existing = Set((0..<generator.int(below: 6)).map { index in
                    index == 0 ? base + ".txt" : "\(base) \(index + 1).txt"
                })
                return (base: base, extension: generator.chance(15) ? "" : "txt", existing: existing)
            }
        }, { cases in
            for (base, pathExtension, existing) in cases {
                let name = FinderNewFileRules.uniqueFileName(base: base, pathExtension: pathExtension, existing: existing)
                if existing.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    return "generated an existing name \(name) next to \(existing.sorted())"
                }
                if !pathExtension.isEmpty, !name.lowercased().hasSuffix("." + pathExtension.lowercased()) {
                    return "lost the extension in \(name)"
                }
                if let dot = name.lastIndex(of: "."), dot > name.startIndex {
                    let stem = String(name[name.startIndex..<dot])
                    if stem.isEmpty || stem.hasSuffix(" ") { return "unusable stem in \(name.debugDescription)" }
                }
            }
            return nil
        })
    }

    /// A custom extension is a suffix, never a path: whatever the person typed, the result cannot
    /// add a separator or a hidden-file marker.
    @Test func aCustomExtensionIsAlwaysASafeSuffix() {
        TweaksStateMachineFuzz.check({ generator in
            let alphabet: [Character] = Array("./: \t\\*?\"<>|\u{0}swift")
            return (0..<10).map { _ in
                String((0..<(1 + generator.int(below: 20))).map { _ in
                    alphabet[generator.int(below: alphabet.count)]
                })
            }
        }, { extensions in
            for custom in extensions {
                let suffix = FinderNewFileRules.fileExtension(template: .custom, customExtension: custom)
                if suffix.hasPrefix(".") { return "leading dot survived \(custom.debugDescription)" }
                if suffix.rangeOfCharacter(from: Self.reserved) != nil {
                    return "separator or control character survived \(custom.debugDescription) → \(suffix.debugDescription)"
                }
                if suffix != suffix.trimmingCharacters(in: .whitespacesAndNewlines) {
                    return "untrimmed extension \(custom.debugDescription) → \(suffix.debugDescription)"
                }
            }
            return nil
        })
    }

    /// A new folder takes the next free name with no extension, and a file of the same name in a
    /// different case is already taken: the volume compares names case-insensitively.
    @Test func aNewFolderSkipsTakenNamesCaseInsensitively() {
        #expect(FinderNewFileRules.uniqueFolderName(base: "untitled folder", existing: []) == "untitled folder")
        #expect(FinderNewFileRules.uniqueFolderName(base: "untitled folder", existing: ["untitled folder"]) == "untitled folder 2")
        #expect(FinderNewFileRules.uniqueFolderName(base: "untitled folder", existing: ["UNTITLED FOLDER"]) == "untitled folder 2")
        #expect(FinderNewFileRules.uniqueFolderName(base: "untitled folder",
                                                    existing: ["Untitled Folder", "untitled folder 2"]) == "untitled folder 3")
    }

    /// The file-creation half of these rules is tested in `Tests/AppTests`, where the app's
    /// `FinderFileActions` is reachable.
}
