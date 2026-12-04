import Darwin
import Foundation
import Testing
@testable import CleanEngine

/// The cache rules that point at folders where macOS keeps a live SQLite database: Siri's
/// suggestions, the Help cache, Spotlight's parsecd, Apple Media Services and media analysis.
/// Removing the database while its `-wal`/`-shm` companions stay (or the other way round) leaves a
/// torn store that the running daemon keeps writing to, so these rules only offer the loose cache
/// files around it.
///
/// Every test works on a synthetic home folder; nothing here reads or removes anything in the real
/// one. The interesting assertions are the ones about what is *not* offered.
@Suite struct RuleCoverageDatabaseRuleTests {
    /// One database-backed rule: the files a real folder of it holds, and the files that stay
    /// removable once the database family is left alone.
    struct DatabaseRule: Sendable, CustomTestStringConvertible {
        let id: String
        let files: [String]
        let offered: [String]
        var testDescription: String { id }
    }

    static let databaseRules: [DatabaseRule] = [
        // Every file in ~/Library/Suggestions is part of a database, so nothing is removable.
        DatabaseRule(id: "apple.siri-suggestions",
                     files: ["Library/Suggestions/snippets.db", "Library/Suggestions/snippets.db-wal",
                             "Library/Suggestions/snippets.db-shm", "Library/Suggestions/entities.db",
                             "Library/Suggestions/entities.db-wal", "Library/Suggestions/entities.db-shm"],
                     offered: []),
        DatabaseRule(id: "apple.help-cache",
                     files: ["Library/Caches/com.apple.helpd/Cache.db", "Library/Caches/com.apple.helpd/Cache.db-wal",
                             "Library/Caches/com.apple.helpd/Cache.db-shm", "Library/Caches/com.apple.helpd/CSHelpIndex.plist"],
                     offered: ["Library/Caches/com.apple.helpd/CSHelpIndex.plist"]),
        DatabaseRule(id: "apple.parsecd",
                     files: ["Library/Caches/com.apple.parsecd/Cache.db", "Library/Caches/com.apple.parsecd/Cache.db-wal",
                             "Library/Caches/com.apple.parsecd/Cache.db-shm", "Library/Caches/com.apple.parsecd/results.bin"],
                     offered: ["Library/Caches/com.apple.parsecd/results.bin"]),
        DatabaseRule(id: "apple.media-services",
                     files: ["Library/Caches/com.apple.AppleMediaServices/store.plist",
                             "Library/Caches/com.apple.AppleMediaServices/metrics.sqlitedb",
                             "Library/Caches/com.apple.AppleMediaServices/metrics.sqlitedb-wal",
                             "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp/page.bin",
                             "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp/store.sqlite",
                             "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp/store.sqlite-wal"],
                     offered: ["Library/Caches/com.apple.AppleMediaServices/store.plist",
                               "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp/page.bin"]),
        DatabaseRule(id: "apple.media-analysis",
                     files: ["Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches/analysis.bin",
                             "Library/Containers/com.apple.mediaanalysisd/Data/tmp/scratch.bin",
                             "Library/Containers/com.apple.mediaanalysisd/Data/tmp/scratch.db",
                             "Library/Containers/com.apple.mediaanalysisd/Data/tmp/scratch.db-wal"],
                     offered: ["Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches/analysis.bin",
                               "Library/Containers/com.apple.mediaanalysisd/Data/tmp/scratch.bin"]),
    ]

    /// Old enough for every rule here (they all keep anything newer than a day).
    static let staleDays: Double = 10

    private func shippedRule(_ id: String) throws -> CleanRule {
        try #require(try RuleSet.load(includeUserRules: false).first { $0.id == id }, "\(id) missing")
    }

    /// The rule as shipped, with `~` pointed at the synthetic home and its process guards removed so
    /// the scan does not depend on what runs on this machine.
    private func syntheticRule(_ id: String, home: TempDir) throws -> CleanRule {
        var rule = try shippedRule(id)
        rule.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: home.path) }
        rule.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: home.path) }
        rule.skipIfRunning = []
        rule.skipIfProcessRunning = []
        return rule
    }

    private func safety(_ t: TempDir) -> PathSafety {
        PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
    }

    /// A synthetic home holding `files`, all back-dated past every age condition.
    private func home(_ files: [String]) throws -> TempDir {
        let t = try TempDir()
        for f in files { try t.file(f, bytes: 8_192, ageDays: Self.staleDays) }
        return t
    }

    // MARK: The database family is never offered

    @Test(arguments: databaseRules)
    func databaseFilesAreNeverOffered(_ item: DatabaseRule) throws {
        let t = try home(item.files)
        let result = try #require(CleanScanner(rules: [try syntheticRule(item.id, home: t)], safety: safety(t))
            .scan().results.first)
        #expect(result.refused.isEmpty, "PathSafety must allow these paths")
        let offered = result.candidates.map { $0.path.replacingOccurrences(of: t.path + "/", with: "") }.sorted()
        #expect(offered == item.offered.sorted(), "offered \(offered)")
        for database in item.files where Self.isDatabaseFile(database) {
            #expect(!offered.contains(database), "\(item.id) offered the database file \(database)")
        }
    }

    static func isDatabaseFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.contains(".db") || name.contains(".sqlite")
    }

    @Test func databaseRulesExcludeTheWholeSQLiteFamily() throws {
        // The config, not just the scan: every folder a rule globs must skip `.db`, its `-wal`/`-shm`
        // companions and anything named `*.sqlite*`, so a later path cannot reintroduce the gap.
        for id in Self.databaseRules.map(\.id) {
            let rule = try shippedRule(id)
            let exclude = rule.exclude.map(expandTilde)
            for pattern in rule.paths {
                let folder = String(expandTilde(pattern).dropLast(2))   // "…/*" -> "…"
                for name in ["snippets.db", "snippets.db-wal", "snippets.db-shm", "snippets.sqlite", "snippets.sqlite-wal"] {
                    let path = folder + "/" + name
                    #expect(exclude.contains { fnmatch($0, path, FNM_PATHNAME) == 0 },
                            "\(id) would offer \(name); exclude is \(rule.exclude)")
                }
            }
        }
    }

    @Test func foldersThatAreDatabasesThemselvesAreExcluded() throws {
        // parsecd keeps its Census store in Cohorts/ and Apple Media Services keeps one metrics
        // database per app in Metrics/. A folder is removed as a whole, so excluding the files inside
        // it would not help: the folder itself has to be skipped.
        for (id, folder) in [("apple.parsecd", "Library/Caches/com.apple.parsecd/Cohorts"),
                             ("apple.media-services", "Library/Caches/com.apple.AppleMediaServices/Metrics")] {
            let t = try home([])
            try t.file(folder + "/store.sqlite", bytes: 8_192, ageDays: Self.staleDays)
            try t.file(folder + "/store.sqlite-wal", bytes: 8_192, ageDays: Self.staleDays)
            try t.setAge(folder, days: Self.staleDays)
            let ordinary = "Library/Caches/" + (id == "apple.parsecd" ? "com.apple.parsecd" : "com.apple.AppleMediaServices")
            try t.file(ordinary + "/ordinary.cache", bytes: 8_192, ageDays: Self.staleDays)

            let result = CleanScanner(rules: [try syntheticRule(id, home: t)], safety: safety(t)).scan().results[0]
            let offered = result.candidates.map { $0.path.replacingOccurrences(of: t.path + "/", with: "") }
            #expect(!offered.contains(folder), "\(id) offered \(folder); offered \(offered)")
            #expect(offered.contains(ordinary + "/ordinary.cache"), "\(id) offered \(offered)")
        }
    }

    // MARK: Full Disk Access and two-deep Application Support paths

    @Test func siriSuggestionsNeedsFullDiskAccess() throws {
        // ~/Library/Suggestions is not readable without Full Disk Access, so a rule that scans it must
        // say so; otherwise the person sees an empty rule and cannot tell why.
        #expect(try shippedRule("apple.siri-suggestions").needsFullDiskAccess)
    }

    @Test func applicationSupportRuleSkipsMacHelpersOwnPathsAtEveryDepth() throws {
        // app-support.caches globs one level deep, but MacHelper's own folders must stay out of reach
        // even if a later path adds a second level: protect both depths now.
        let rule = try shippedRule("app-support.caches")
        let exclude = rule.exclude.map(expandTilde)
        for path in ["MacHelper/Code Cache", "MacHelper/Data/GPUCache",
                     "com.machelper.Helper/Code Cache", "com.machelper.Helper/Data/GPUCache"] {
            let full = MacHelperPaths.home.appending(path: "Library/Application Support").appending(path: path).path
            #expect(exclude.contains { fnmatch($0, full, FNM_PATHNAME) == 0 },
                    "app-support.caches would offer \(path); exclude is \(rule.exclude)")
        }
    }

    // MARK: The English catalog matches the rule files

    @Test func englishRuleTextMatchesTheRuleFiles() throws {
        // Two places name every rule: the JSON files (fallback text) and Rules.xcstrings (the text the
        // six languages are translated from). When they drift, the shipped description and the
        // translation describe different rules.
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()   // Tests/CleanEngineTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let catalog = try Data(contentsOf: repoRoot.appending(path: "Sources/CleanEngine/Rules.xcstrings"))
        let table = try JSONDecoder().decode(DatabaseRuleStrings.self, from: catalog)
        let files = try FileManager.default.contentsOfDirectory(at: repoRoot.appending(path: "Sources/CleanEngine/Rules"),
                                                               includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        #expect(!files.isEmpty)
        for file in files {
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            for rule in (raw?["rules"] as? [[String: Any]]) ?? [] {
                let id = try #require(rule["id"] as? String)
                for (suffix, field) in [("title", "title"), ("description", "description")] {
                    let source = try #require(rule[field] as? String, "\(id): no \(field)")
                    let key = "rule.\(id).\(suffix)"
                    let entry = try #require(table.strings[key], "\(key) missing")
                    #expect(entry.localizations["en"]?.stringUnit?.value == source,
                            "\(key) drifted from \(file.lastPathComponent)")
                }
            }
        }
    }
}

/// The subset of the Rules.xcstrings shape these tests need.
private struct DatabaseRuleStrings: Decodable {
    var strings: [String: Entry]
    struct Entry: Decodable {
        var localizations: [String: Localization]
        struct Localization: Decodable {
            var stringUnit: StringUnit?
            struct StringUnit: Decodable {
                var value: String
            }
        }
    }
}
