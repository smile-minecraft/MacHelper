import Foundation
import Testing
@testable import CleanEngine

/// The text shown for the two system databases deep clean gained: macOS's unified diagnostic log and
/// the power log. The Helper owns the folders and the name tests; this side only names and describes
/// them, so a target without a translation would show its id and its path to the person instead.
@Suite struct RuleCoverageCatalogTests {
    /// The English strings the catalog asks for, and the key they are stored under.
    static let databaseText = [
        "Rotated diagnostic log files",
        "Record files of the unified log database in /private/var/db/diagnostics untouched for 7 days: tracev3. The database’s structure, its timeline and the folders stay, and macOS keeps writing new records.",
        "Archived power logs",
        "Archived power logs in /private/var/db/powerlog untouched for 7 days. The current powerlog database is kept, so battery history keeps recording.",
    ]

    private func repoRoot() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()   // Tests/CleanEngineTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
    }

    @Test func databaseTargetsHaveTheirOwnTitleAndDescription() throws {
        let catalog = SystemCleanupCatalog.deep
        for id in ["deep.diagnostic-log-db", "deep.powerlog"] {
            let info = try #require(catalog.first { $0.id == id }, "\(id) is missing from the catalog")
            #expect(info.title != id && info.description != info.folder, "\(id) would show its id and path")
            #expect(info.deep, "\(id) must be marked as deep clean")
            // A live system database is never preselected, and never deleted outright.
            #expect(!info.selectedByDefault, "\(id) must not start selected")
            #expect(info.risk == .medium, "\(id): \(info.risk)")
        }
    }

    @Test func databaseTextIsTranslatedInAllSixLanguages() throws {
        let data = try Data(contentsOf: repoRoot().appending(path: "Sources/CleanEngine/Localizable.xcstrings"))
        let table = try JSONDecoder().decode(CatalogStrings.self, from: data)
        for key in Self.databaseText {
            let entry = try #require(table.strings[key], "Localizable.xcstrings has no entry for “\(key)”")
            for lang in ["es", "ja", "ko", "zh-Hans", "zh-Hant"] {
                let unit = try #require(entry.localizations[lang]?.stringUnit, "\(key): \(lang) missing")
                #expect(unit.state == "translated" && !unit.value.isEmpty, "\(key): \(lang)")
            }
        }
    }

    @Test func everyCatalogStringTheTargetsAskForIsTranslated() throws {
        // The keys above are the ones this change adds; this one holds the whole catalog to the same
        // rule, so a later target cannot ship with English-only text either.
        let source = try String(contentsOf: repoRoot().appending(path: "Sources/CleanEngine/SystemCleanupCatalog.swift"),
                                encoding: .utf8)
        let data = try Data(contentsOf: repoRoot().appending(path: "Sources/CleanEngine/Localizable.xcstrings"))
        let table = try JSONDecoder().decode(CatalogStrings.self, from: data)
        let literals = Self.localizedLiterals(in: source)
        #expect(!literals.isEmpty, "no String(localized:) call found")
        for key in literals {
            let entry = try #require(table.strings[key], "no entry for “\(key)”")
            for lang in ["es", "ja", "ko", "zh-Hans", "zh-Hant"] {
                #expect(entry.localizations[lang]?.stringUnit?.state == "translated", "\(key): \(lang)")
            }
        }
    }

    /// The first argument of every `String(localized: "…", bundle: .module)` call in `source`.
    static func localizedLiterals(in source: String) -> [String] {
        var found: [String] = []
        var rest = Substring(source)
        let open = "String(localized: \""
        while let start = rest.range(of: open) {
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { break }
            found.append(String(rest[..<end]))
            rest = rest[rest.index(after: end)...]
        }
        return found
    }
}

/// The subset of the .xcstrings shape these tests need.
private struct CatalogStrings: Decodable {
    var strings: [String: Entry]
    struct Entry: Decodable {
        var localizations: [String: Localization]
        struct Localization: Decodable {
            var stringUnit: StringUnit?
            struct StringUnit: Decodable {
                var state: String
                var value: String
            }
        }
    }
}
