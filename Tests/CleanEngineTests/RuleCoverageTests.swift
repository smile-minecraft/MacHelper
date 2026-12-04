import Foundation
import Testing
@testable import CleanEngine

/// Coverage for the rules added when the cleaning rules were checked item by item against what a
/// dedicated cleanup tool removes: Apple's per-service caches, browser and editor caches that live
/// outside `~/Library/Caches`, and Microsoft Word's container.
///
/// Every test works on a synthetic home folder, so nothing here reads or removes anything in the
/// real one. The interesting assertions are the ones about what must *not* happen: user data stays
/// unreachable, and the safety policy refuses it even if a rule pointed there.
@Suite struct RuleCoverageTests {
    /// One new rule and representative files a real app writes through that rule's paths.
    struct CoveredRule: Sendable, CustomTestStringConvertible {
        let id: String
        let files: [String]
        var testDescription: String { id }
    }

    static let newRules: [CoveredRule] = [
        // Every file in ~/Library/Suggestions is part of a live database, so this rule offers
        // nothing there; RuleCoverageDatabaseRuleTests holds that behaviour.
        CoveredRule(id: "apple.siri-suggestions", files: []),
        CoveredRule(id: "apple.wallpaper-caches", files: [
            "Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.agent/cache.db",
            "Library/Containers/com.apple.wallpaper.extension.aerials/Data/tmp/aerial.tmp",
        ]),
        CoveredRule(id: "apple.media-analysis", files: [
            "Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches/com.apple.mediaanalysisd/analysis.db",
            "Library/Containers/com.apple.mediaanalysisd/Data/tmp/scratch.bin",
        ]),
        CoveredRule(id: "apple.geod-temp", files: ["Library/Containers/com.apple.geod/Data/tmp/tile.tmp"]),
        CoveredRule(id: "apple.help-cache", files: [
            "Library/Caches/com.apple.helpd/Cache.db",
            "Library/Caches/com.apple.helpd/Generated/help.html",
        ]),
        CoveredRule(id: "apple.media-services", files: [
            "Library/Caches/com.apple.AppleMediaServices/store.plist",
            "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp/page.bin",
        ]),
        CoveredRule(id: "apple.parsecd", files: ["Library/Caches/com.apple.parsecd/results.db"]),
        CoveredRule(id: "apple.python", files: ["Library/Caches/com.apple.python/site.cpython-39.pyc"]),
        CoveredRule(id: "dev.rustup-downloads", files: [".rustup/downloads/2024-06-01/rust-1.79.0-aarch64-apple-darwin.tar.xz",
                                                        ".rustup/tmp/unpack-staging"]),
        CoveredRule(id: "dev.npm", files: [".npm/_prebuilds/abc/node.napi.node"]),
        CoveredRule(id: "app-support.caches", files: [
            "Library/Application Support/SomeBrowser/Code Cache/js/index",
            "Library/Application Support/SomeBrowser/GPUCache/data_0",
            "Library/Application Support/SomeBrowser/Crashpad/completed/report.dmp",
        ]),
        CoveredRule(id: "browser.zen", files: ["Library/Caches/zen/Profiles/abc.Default (release)/settings/main"]),
        CoveredRule(id: "dev.antigravity", files: [
            "Library/Application Support/Antigravity/Cache/data_1",
            "Library/Application Support/Antigravity/DawnWebGPUCache/data_2",
            "Library/Application Support/Antigravity/Crashpad/completed/report.dmp",
        ]),
        CoveredRule(id: "dev.vscode", files: [
            "Library/Application Support/Code/DawnGraphiteCache/data_3",
            "Library/Application Support/Code/Crashpad/completed/report.dmp",
        ]),
        CoveredRule(id: "office.word-caches", files: [
            "Library/Containers/com.microsoft.Word/Data/Library/Caches/com.microsoft.Word/cache.db",
            "Library/Containers/com.microsoft.Word/Data/tmp/word.tmp",
            "Library/Containers/com.microsoft.Word/Data/Library/Logs/Diagnostics/log.txt",
        ]),
    ]

    /// Paths that hold the person's own data and are offered by no rule at all. iOS backups and
    /// attachment copies are covered separately: they are deliberate, unselected choices.
    static let userData: [String] = [
        "Library/Mail/V10/MailData/Envelope Index",
        "Library/Containers/com.apple.mail/Data/Library/Mail/IMAP-account/INBOX",
        "Library/Messages/chat.db",
        "Library/Photos/Libraries/Photos Library.photoslibrary/database/Photos.sqlite",
        "Library/Keychains/login.keychain-db",
        "Library/Calendars/Calendar Cache",
        "Library/Safari/History.db",
        "Library/Application Support/Microsoft/Word/Report.docx",
        "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw",
        "Documents/taxes.pdf",
        "Desktop/notes.txt",
    ]

    /// Old enough for the largest age condition among the new rules (7 days).
    static let staleDays: Double = 10

    private func sample(_ pattern: String) -> String {
        expandTilde(pattern).replacingOccurrences(of: "*", with: "x")
    }

    /// The rule as shipped, with `~` pointed at the synthetic home and its process guards removed so
    /// the scan does not depend on what runs on this machine. `keepGuards` keeps them for the tests
    /// that check the guard itself.
    private func syntheticRule(_ id: String, home: TempDir, keepGuards: Bool = false) throws -> CleanRule {
        var rule = try #require(try RuleSet.load(includeUserRules: false).first { $0.id == id }, "\(id) missing")
        rule.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: home.path) }
        rule.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: home.path) }
        if !keepGuards {
            rule.skipIfRunning = []
            rule.skipIfProcessRunning = []
        }
        return rule
    }

    private func safety(_ t: TempDir) -> PathSafety {
        PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
    }

    /// Back-dates a path and every folder above it, so a rule that offers a folder sees the age too.
    private func backdate(_ rel: String, in t: TempDir, days: Double) throws {
        var components = rel.split(separator: "/").map(String.init)
        while components.count > 1 {
            components.removeLast()
            try? t.setAge(components.joined(separator: "/"), days: days)
        }
    }

    /// A synthetic home holding `files`, all `ageDays` old (files and their folders).
    private func home(_ files: [String], ageDays: Double = staleDays) throws -> TempDir {
        let t = try TempDir()
        for f in files {
            try t.file(f, bytes: 8_192, ageDays: ageDays)
            try backdate(f, in: t, days: ageDays)
        }
        return t
    }

    // MARK: Each new rule finds its files

    @Test(arguments: newRules)
    func ruleFindsItsFilesInAFakeHome(_ item: CoveredRule) throws {
        let t = try home(item.files)
        let result = try #require(CleanScanner(rules: [try syntheticRule(item.id, home: t)], safety: safety(t))
            .scan().results.first)
        #expect(result.skippedReason == nil)
        #expect(result.refused.isEmpty, "PathSafety must allow these paths")
        for file in item.files {
            let path = t.path + "/" + file
            #expect(result.candidates.contains { path == $0.path || path.hasPrefix($0.path + "/") },
                    "did not offer \(file); offered \(result.candidates.map(\.path))")
        }
    }

    @Test(arguments: newRules)
    func ruleIsSaneAndStaysInTheHomeFolder(_ item: CoveredRule) throws {
        let rule = try #require(try RuleSet.load(includeUserRules: false).first { $0.id == item.id }, "\(item.id) missing")
        #expect(rule.title != "rule.\(rule.id).title", "\(item.id) has no translation entry")
        #expect(rule.description != "rule.\(rule.id).description", "\(item.id) has no description entry")
        #expect(["caches", "developer", "browsers"].contains(rule.category), "\(item.id): \(rule.category)")
        let cleaning = PathSafety.forCleaning(whitelist: [])
        for p in rule.paths {
            #expect(p.hasPrefix("~/"), "\(item.id): \(p) must stay in the home folder")
            #expect(cleaning.check(sample(p)) == .allowed, "\(item.id): \(p) is refused by the cleaning policy")
        }
        // Only plain caches are preselected; anything the person should look at first is not.
        #expect(rule.selectedByDefault == (rule.risk == .low), "\(item.id): only low-risk rules start selected")
        #expect(rule.action == CleanAction.default(for: rule.risk), "\(item.id): action must follow its risk")
    }

    @Test(arguments: newRules)
    func ruleWithAnAgeConditionKeepsFreshFiles(_ item: CoveredRule) throws {
        let rule = try #require(try RuleSet.load(includeUserRules: false).first { $0.id == item.id })
        guard rule.minAgeDays > 0, let file = item.files.first else { return }
        let t = try home([file], ageDays: 0)
        let result = CleanScanner(rules: [try syntheticRule(item.id, home: t)], safety: safety(t)).scan().results[0]
        #expect(result.candidates.isEmpty, "must keep an item modified just now")
    }

    // MARK: Age conditions

    @Test func staleFilesPassTheAgeCondition() throws {
        // The counterpart of the test above: the same file, old enough, is offered.
        let item = try #require(Self.newRules.first { $0.id == "app-support.caches" })
        let file = try #require(item.files.first)
        let t = try home([file], ageDays: 8)   // the rule keeps anything newer than 7 days
        let result = CleanScanner(rules: [try syntheticRule(item.id, home: t)], safety: safety(t)).scan().results[0]
        #expect(result.candidates.count == 1)
    }

    // MARK: Running apps

    @Test func appRulesPauseWhileTheirAppRuns() throws {
        let rules = try RuleSet.load(includeUserRules: false)
        for (id, bundleID) in [("browser.zen", "app.zen-browser.zen"), ("dev.antigravity", "com.google.antigravity"),
                              ("office.word-caches", "com.microsoft.Word"), ("dev.vscode", "com.microsoft.VSCode")] {
            let rule = try #require(rules.first { $0.id == id }, "\(id) missing")
            #expect(rule.skipIfRunning == [bundleID], "\(id) must pause while its app runs")
        }

        // And the guard stops the scan, not just the JSON.
        let t = try home(["Library/Caches/zen/Profiles/abc.Default (release)/settings/main"])
        let running = FakeRunningApplications(bundleIDs: ["app.zen-browser.zen"])
        let result = CleanScanner(rules: [try syntheticRule("browser.zen", home: t, keepGuards: true)], safety: safety(t),
                                  running: running.source).scan().results[0]
        #expect(result.candidates.isEmpty && result.skippedReason != nil)
        // Without the guard the same rule finds the file, so the emptiness above is the guard's doing.
        let idle = CleanScanner(rules: [try syntheticRule("browser.zen", home: t, keepGuards: true)], safety: safety(t),
                                running: FakeRunningApplications().source).scan().results[0]
        #expect(idle.candidates.count == 1)
    }

    @Test func broadApplicationSupportRuleAsksFirst() throws {
        // It cannot list every browser-based app, so no process guard is possible: the whole rule
        // therefore starts unselected and moves its items to the Trash instead of deleting them.
        let rule = try #require(try RuleSet.load(includeUserRules: false).first { $0.id == "app-support.caches" })
        #expect(!rule.selectedByDefault && rule.action == .trash && rule.risk == .medium)
        #expect(rule.skipIfRunning.isEmpty, "a per-app guard cannot cover every app this rule may match")
        #expect(rule.minAgeDays >= 7, "an app's cache folder must be untouched for a week first")
    }

    @Test func sandboxedAppleContainersAreMarkedForFullDiskAccess() throws {
        let rules = try RuleSet.load(includeUserRules: false)
        for id in ["apple.wallpaper-caches", "apple.media-analysis", "apple.geod-temp", "apple.media-services"] {
            let rule = try #require(rules.first { $0.id == id }, "\(id) missing")
            #expect(rule.needsFullDiskAccess, "\(id) reads another app’s sandboxed container")
        }
        let own = try #require(rules.first { $0.id == "apple.help-cache" })
        #expect(!own.needsFullDiskAccess, "~/Library/Caches needs no special access")
    }

    @Test func costlyToRebuildCachesAreOfferedButNeverPreselected() throws {
        // Regenerating these takes hours of background work or loses what macOS has learned, so they
        // are offered to the person and moved to the Trash instead of being deleted outright.
        let rules = try RuleSet.load(includeUserRules: false)
        for id in ["apple.siri-suggestions", "apple.media-analysis"] {
            let rule = try #require(rules.first { $0.id == id }, "\(id) missing")
            #expect(rule.risk == .medium && rule.action == .trash && !rule.selectedByDefault, "\(id)")
        }
    }

    // MARK: Exclusions

    @Test func applicationSupportRuleLeavesAppleAndMacHelperAlone() throws {
        let t = try home([
            "Library/Application Support/com.apple.SomeStore/GPUCache/data_0",
            "Library/Application Support/com.apple.SomeStore/Crashpad/completed/report.dmp",
            "Library/Application Support/MacHelper/GPUCache/data_1",
            "Library/Application Support/com.machelper.Helper/GPUCache/data_2",
            "Library/Application Support/SomeBrowser/GPUCache/data_3",
        ])
        let result = CleanScanner(rules: [try syntheticRule("app-support.caches", home: t)], safety: safety(t))
            .scan().results[0]
        #expect(result.candidates.map(\.path) == [t.path + "/Library/Application Support/SomeBrowser/GPUCache"])
    }

    @Test func applicationSupportRuleNeverTakesAWholeAppFolder() throws {
        // The patterns end in a known cache folder name; an app folder that merely starts with one of
        // those names, or a service worker store, holds settings and logins and must not be matched.
        let t = try home([
            "Library/Application Support/SomeBrowser/GPUCache2/data_0",
            "Library/Application Support/SomeBrowser/Cache/data_1",
            "Library/Application Support/SomeBrowser/Service Worker/CacheStorage/x",
            "Library/Application Support/SomeBrowser/Local Storage/leveldb/000003.log",
        ])
        let result = CleanScanner(rules: [try syntheticRule("app-support.caches", home: t)], safety: safety(t))
            .scan().results[0]
        #expect(result.candidates.isEmpty, "offered \(result.candidates.map(\.path))")
    }

    @Test func genericAppCacheRuleLeavesAppleCachesToTheirOwnRules() throws {
        // The dedicated Apple rules are the ones that know what each cache rebuilds; the generic
        // sweep keeps its `com.apple.*` exclusion so it cannot take them first.
        let t = try home(["Library/Caches/com.apple.helpd/Cache.db", "Library/Caches/com.example.app/cache.db"])
        let plan = CleanScanner(rules: [try syntheticRule("user.caches", home: t)], safety: safety(t)).scan()
        #expect(plan.results[0].candidates.map(\.path) == [t.path + "/Library/Caches/com.example.app"])
    }

    @Test func dedicatedRulesWinOverTheBroadApplicationSupportSweep() throws {
        // Scan order decides overlapping paths, and the specific rule comes first, so the broad sweep
        // never takes a folder an app's own rule already covers.
        let t = try home([
            "Library/Application Support/Code/GPUCache/data_0",
            "Library/Application Support/OtherApp/GPUCache/data_1",
        ])
        let plan = CleanScanner(rules: [try syntheticRule("dev.vscode", home: t),
                                        try syntheticRule("app-support.caches", home: t)], safety: safety(t)).scan()
        let byRule = Dictionary(uniqueKeysWithValues: plan.results.map { ($0.rule.id, $0.candidates.map(\.path)) })
        #expect(byRule["dev.vscode"]?.isEmpty == false, "the app's own rule keeps its cache")
        #expect(byRule["dev.vscode"]?.allSatisfy { $0.hasPrefix(t.path + "/Library/Application Support/Code/") } == true)
        #expect(byRule["app-support.caches"] == [t.path + "/Library/Application Support/OtherApp/GPUCache"],
                "the broad sweep only gets apps without a dedicated rule")
    }

    // MARK: Protected user data

    @Test func noBuiltInRuleOffersUserData() throws {
        // The real rules over a fake home with the same layout: no candidate may be one of these
        // paths or contain one.
        let t = try home(Self.userData, ageDays: 400)
        let rules = try RuleSet.load(includeUserRules: false).map { rule -> CleanRule in
            var copy = rule
            copy.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.skipIfRunning = []
            copy.skipIfProcessRunning = []
            return copy
        }
        let candidates = CleanScanner(rules: rules, safety: safety(t)).scan().results.flatMap(\.candidates)
        for rel in Self.userData {
            let path = t.path + "/" + rel
            #expect(!candidates.contains { $0.path == path || path.hasPrefix($0.path + "/") || $0.path.hasPrefix(path) },
                    "a rule offered \(rel); offered \(candidates.map(\.path))")
        }
    }

    @Test func cleaningPolicyRefusesPersonalDataEvenIfARulePointedThere() {
        // The rules above are the first line; this is the second. Both have to hold, so the policy is
        // checked on its own, against the real home layout (no filesystem access involved).
        let safety = PathSafety.forCleaning(whitelist: [])
        let home = MacHelperPaths.home.path
        for rel in ["Library/Mail/V10/MailData/Envelope Index", "Library/Messages/chat.db",
                    "Library/Photos/Libraries/Photos Library.photoslibrary/database/Photos.sqlite",
                    "Library/Keychains/login.keychain-db", "Library/Calendars/Calendar Cache",
                    "Library/Safari/History.db", "Documents/taxes.pdf", "Desktop/notes.txt",
                    "Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/x"] {
            #expect(safety.check(home + "/" + rel) != .allowed, "\(rel) must be refused")
        }
    }

    @Test func iosBackupsAndAttachmentCopiesAreOfferedButNeverPreselected() throws {
        // The two rules that do point at user data: listed so the person can decide, never chosen,
        // and never deleted outright. The message store itself matches neither.
        let rules = try RuleSet.load(includeUserRules: false)
        for id in ["user.ios-backups", "user.mail-downloads"] {
            let rule = try #require(rules.first { $0.id == id }, "\(id) missing")
            #expect(!rule.selectedByDefault, "\(id) must never be preselected")
            #expect(rule.action == .trash, "\(id) must stay recoverable")
            #expect(!rule.paths.contains { $0.contains("Library/Mail/") }, "\(id) must not reach the message store")
        }
    }

    @Test func mailDataIsNeverACandidate() throws {
        // Mail is the clearest case of user data: the message store must not be reachable at all.
        let t = try home(["Library/Mail/V10/MailData/Envelope Index",
                          "Library/Containers/com.apple.mail/Data/Library/Mail/IMAP/INBOX"], ageDays: 400)
        let rules = try RuleSet.load(includeUserRules: false).map { rule -> CleanRule in
            var copy = rule
            copy.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.skipIfRunning = []
            copy.skipIfProcessRunning = []
            return copy
        }
        let candidates = CleanScanner(rules: rules, safety: safety(t)).scan().results.flatMap(\.candidates)
        #expect(!candidates.contains { $0.path.contains("/Mail") }, "offered \(candidates.map(\.path))")
    }

    @Test func dockerDataIsNeverACandidate() throws {
        // Docker's container data belongs to the person's containers, not to a cache: MacHelper only
        // shows how much `docker system df` reports (DockerUsage) and never offers to remove it.
        let t = try home(["Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"], ageDays: 400)
        let rules = try RuleSet.load(includeUserRules: false).map { rule -> CleanRule in
            var copy = rule
            copy.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: t.path) }
            copy.skipIfRunning = []
            copy.skipIfProcessRunning = []
            return copy
        }
        let candidates = CleanScanner(rules: rules, safety: safety(t)).scan().results.flatMap(\.candidates)
        #expect(!candidates.contains { $0.path.contains("/com.docker.") })
        // The read-only view is what MacHelper offers instead; it never removes anything.
        #expect(DockerUsage.parse(#"{"Type":"Images","TotalCount":"3","Size":"1.2GB","Reclaimable":"400MB"}"#)?.rows.count == 1)
    }

    // MARK: Translations

    @Test func newRulesAreTranslatedInAllSixLanguages() throws {
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()   // Tests/CleanEngineTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let data = try Data(contentsOf: repoRoot.appending(path: "Sources/CleanEngine/Rules.xcstrings"))
        let table = try JSONDecoder().decode(RuleCoverageStrings.self, from: data)
        for item in Self.newRules {
            for suffix in ["title", "description"] {
                let key = "rule.\(item.id).\(suffix)"
                let entry = try #require(table.strings[key], "\(key) missing")
                for lang in ["en", "zh-Hant", "zh-Hans", "ja", "ko", "es"] {
                    let unit = try #require(entry.localizations[lang]?.stringUnit, "\(key): \(lang) missing")
                    #expect(unit.state == "translated" && !unit.value.isEmpty, "\(key): \(lang)")
                }
            }
        }
    }
}

/// The subset of the .xcstrings shape the translation test needs.
private struct RuleCoverageStrings: Decodable {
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
