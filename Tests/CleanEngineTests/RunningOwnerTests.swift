import Foundation
import Testing
@testable import CleanEngine

/// The owner guard: a wildcard rule stays away from the folders of an app that is running.
@Suite struct RunningOwnerTests {
    private let staleDays: Double = 30
    private let slack = RunningOwner(bundleID: "com.tinyspeck.slackmacgap", names: ["Slack"])

    private func safety(_ t: TempDir) -> PathSafety {
        PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
    }

    /// A rule decoded from JSON, so user rules and the shipped rules go through the same decoder.
    private func rule(paths: [String], minAgeDays: Int = 0, skipIfOwnerRunning: Bool = true,
                      selected: Bool = true) throws -> CleanRule {
        var json: [String: Any] = ["id": "test.owner", "title": "owner", "category": "test", "risk": "medium",
                                   "paths": paths, "exclude": [], "minAgeDays": minAgeDays,
                                   "selectedByDefault": selected]
        if skipIfOwnerRunning { json["skipIfOwnerRunning"] = true }
        return try JSONDecoder().decode(CleanRule.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// A fixed app list, for the tests that only need the guard to make a decision.
    private func owners(_ apps: [RunningOwner]) -> RunningApplications {
        RunningApplications(bundleIDs: { [] }, processNames: { [] }, runningOwners: { RunningOwners(apps) })
    }

    /// The paths a scan left out because their owner is running.
    private func skippedPaths(_ result: RuleResult, all paths: [String]) -> Set<String> {
        Set(paths).subtracting(result.candidates.map(\.path))
    }

    // MARK: Which app owns a folder

    @Test func ownerLookupUsesNamesAndBundleIdentifiers() {
        let owners = RunningOwners([
            RunningOwner(bundleID: "com.tinyspeck.slackmacgap", names: ["Slack", "slack"]),
            RunningOwner(bundleID: "com.microsoft.VSCode", names: ["Code"]),
            RunningOwner(bundleID: nil, names: ["BackgroundOnly"]),
        ])
        let home = "/Users/someone"

        // Any case, any of the four areas, any depth.
        #expect(owners.owner(of: home + "/Library/Application Support/slack/Code Cache/x.bin", home: home)?.displayName == "Slack")
        #expect(owners.owner(of: home + "/Library/Caches/SLACK", home: home)?.displayName == "Slack")
        #expect(owners.owner(of: home + "/Library/Logs/Slack/a.log", home: home)?.displayName == "Slack")
        // A cache folder named after the bundle identifier, or its last segment.
        #expect(owners.owner(of: home + "/Library/Caches/com.tinyspeck.slackmacgap/x", home: home)?.displayName == "Slack")
        #expect(owners.owner(of: home + "/Library/Caches/slackmacgap/x", home: home)?.displayName == "Slack")
        // An app without a bundle identifier still owns the folders named after it.
        #expect(owners.owner(of: home + "/Library/Logs/backgroundonly/a.log", home: home)?.displayName == "BackgroundOnly")
        // Containers carry the bundle identifier only, never the display name.
        #expect(owners.owner(of: home + "/Library/Containers/com.microsoft.vscode/x", home: home)?.displayName == "Code")
        #expect(owners.owner(of: home + "/Library/Containers/Code/x", home: home) == nil)
        // Unrelated folders, other homes and paths outside the four areas belong to nobody.
        #expect(owners.owner(of: home + "/Library/Application Support/Other/x", home: home) == nil)
        #expect(owners.owner(of: "/Users/elsewhere/Library/Caches/Slack/x", home: home) == nil)
        #expect(owners.owner(of: home + "/Documents/Slack/x", home: home) == nil)
        #expect(owners.owner(of: home + "/Library/Caches", home: home) == nil)
        #expect(owners.owner(of: home + "/Library/Caches/", home: home) == nil)
    }

    /// A bundle identifier's last segment is a folder name only when it names a product. A generic
    /// word would hand an app every folder of that name on the machine.
    @Test func genericBundleIdentifierTailsAreNotNameKeys() {
        let owners = RunningOwners([
            RunningOwner(bundleID: "com.example.desktop"),
            RunningOwner(bundleID: "com.example.ab"),
            RunningOwner(bundleID: "com.example.Helper"),
        ])
        let home = "/Users/someone"
        for folder in ["desktop", "ab", "helper"] {
            #expect(owners.owner(of: home + "/Library/Caches/\(folder)/x", home: home) == nil,
                    "\(folder) is a generic word, not a product name")
        }
        // The full identifier still matches, and a tail that names a product still matches.
        #expect(owners.owner(of: home + "/Library/Containers/com.example.desktop/x", home: home)?.bundleID == "com.example.desktop")
        let slackapp = RunningOwners([RunningOwner(bundleID: "com.tinyspeck.slackmacgap")])
        #expect(slackapp.owner(of: home + "/Library/Caches/slackmacgap/x", home: home)?.bundleID == "com.tinyspeck.slackmacgap")
    }

    // MARK: Scanning

    @Test func shippedWildcardRulesAskForTheOwnerGuard() throws {
        let rules = try RuleSet.load(includeUserRules: false)
        for id in ["app-support.caches", "user.caches", "user.logs"] {
            let rule = try #require(rules.first { $0.id == id }, "\(id) is missing")
            #expect(rule.skipIfOwnerRunning, "\(id) matches folders of every app, so it must ask who owns them")
        }
    }

    @Test func cacheFolderOfARunningAppIsNotOffered() throws {
        let t = try TempDir()
        try t.file("Library/Caches/com.tinyspeck.slackmacgap/Cache.db", bytes: 8_192, ageDays: staleDays)
        let folder = t.path + "/Library/Caches/com.tinyspeck.slackmacgap"
        let rule = try rule(paths: [t.path + "/Library/Caches/*"])
        let running = FakeRunningApplications(bundleIDs: ["com.tinyspeck.slackmacgap"], apps: [slack])

        let result = CleanScanner(rules: [rule], safety: safety(t), running: running.source, home: t.path)
            .scan().results[0]
        #expect(!result.candidates.contains { folder == $0.path || folder.hasPrefix($0.path + "/") },
                "a running app's cache folder must not be offered; got \(result.candidates.map(\.path))")
        #expect(result.ownerSkips.map(\.path) == [folder])
        #expect(result.ownerSkips.first?.reason.contains("Slack") == true, "the reason must name the app")
    }

    /// The case the work started from: a wildcard rule over Application Support, an app running under
    /// a name that only its Info.plist carries.
    @Test func applicationSupportCachesAreSkippedWhileSlackRuns() throws {
        let t = try TempDir()
        try t.file("Library/Application Support/Slack/Code Cache/x.bin", bytes: 8_192, ageDays: staleDays)
        try t.setAge("Library/Application Support/Slack/Code Cache", days: staleDays)
        try t.file("Library/Application Support/Other/Code Cache/y.bin", bytes: 8_192, ageDays: staleDays)
        try t.setAge("Library/Application Support/Other/Code Cache", days: staleDays)
        let slackCache = t.path + "/Library/Application Support/Slack/Code Cache"
        let otherCache = t.path + "/Library/Application Support/Other/Code Cache"
        let rule = try rule(paths: [t.path + "/Library/Application Support/*/Code Cache"], minAgeDays: 7)

        // Nothing runs: the rule offers both, so the skip below is the guard's doing.
        let idle = CleanScanner(rules: [rule], safety: safety(t), running: owners([]), home: t.path)
            .scan().results[0]
        #expect(Set(idle.candidates.map(\.path)) == [slackCache, otherCache])

        let result = CleanScanner(rules: [rule], safety: safety(t), running: owners([slack]), home: t.path)
            .scan().results[0]
        #expect(result.candidates.map(\.path) == [otherCache], "only Slack's own cache may be left alone")
        #expect(result.ownerSkips.map(\.path) == [slackCache])
        #expect(result.ownerSkips.first?.reason.contains("Slack") == true)
        #expect(result.skippedReason == nil, "the rule itself still runs; only one of its paths is skipped")
    }

    @Test func containerFoldersMatchTheBundleIdentifier() throws {
        let t = try TempDir()
        try t.file("Library/Containers/com.tinyspeck.slackmacgap/Data/Caches/x.bin", bytes: 4_096, ageDays: staleDays)
        let container = t.path + "/Library/Containers/com.tinyspeck.slackmacgap"
        let rule = try rule(paths: [t.path + "/Library/Containers/*"])
        let running = FakeRunningApplications(apps: [slack])

        let result = CleanScanner(rules: [rule], safety: safety(t), running: running.source, home: t.path)
            .scan().results[0]
        #expect(skippedPaths(result, all: [container]) == [container])
        #expect(result.ownerSkips.first?.reason.contains("Slack") == true)
    }

    @Test func rulesWithoutTheOptionKeepTheirMatches() throws {
        let t = try TempDir()
        try t.file("Library/Caches/Slack/x.bin", bytes: 4_096, ageDays: staleDays)
        let folder = t.path + "/Library/Caches/Slack"
        let rule = try rule(paths: [t.path + "/Library/Caches/*"], skipIfOwnerRunning: false)
        let result = CleanScanner(rules: [rule], safety: safety(t), running: owners([slack]), home: t.path)
            .scan().results[0]
        #expect(result.candidates.map(\.path) == [folder], "the guard is opt-in per rule")
        #expect(result.ownerSkips.isEmpty)
    }

    @Test func runningListIsReadOncePerScan() throws {
        let t = try TempDir()
        for folder in ["Slack", "Other", "Third"] {
            try t.file("Library/Caches/\(folder)/x.bin", bytes: 4_096, ageDays: staleDays)
        }
        let counter = OwnerReadCounter()
        let running = counter.source(owners: [slack])
        let rules = [try rule(paths: [t.path + "/Library/Caches/*"]),
                     try rule(paths: [t.path + "/Library/Logs/*"])]

        _ = CleanScanner(rules: rules, safety: safety(t), running: running, home: t.path).scan()
        #expect(counter.reads == 1, "a scan reads the app list once, not once per rule or path")

        // A scan whose rules do not ask for the guard never pays for the list.
        let unused = OwnerReadCounter()
        _ = CleanScanner(rules: [try rule(paths: [t.path + "/Library/Caches/*"], skipIfOwnerRunning: false)],
                         safety: safety(t), running: unused.source(owners: [slack]), home: t.path).scan()
        #expect(unused.reads == 0)
    }

    // MARK: Removing

    @Test func appStartedAfterTheScanStopsTheRemoval() throws {
        let t = try TempDir()
        try t.file("Library/Caches/com.tinyspeck.slackmacgap/Cache.db", bytes: 512, ageDays: staleDays)
        let folder = t.path + "/Library/Caches/com.tinyspeck.slackmacgap"
        let rule = try rule(paths: [t.path + "/Library/Caches/*"])
        let running = FakeRunningApplications()

        let plan = CleanScanner(rules: [rule], safety: safety(t), running: running.source, home: t.path).scan()
        #expect(plan.results[0].candidates.map(\.path) == [folder], "the preview offers it while nothing runs")

        running.start(app: slack)   // the user launches Slack between the preview and the removal
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "test-trash"))
        let executor = CleanExecutor.injected(safety: safety(t),
                                              log: OperationLog(url: t.url.appending(path: "operations.jsonl")),
                                              removal: backend.backend, running: running.source, home: t.path)
        let report = executor.execute(plan.removalItems, dryRun: false, command: "test")

        #expect(report.items.map(\.result) == [.skipped])
        #expect(report.items.first?.message?.contains("Slack is running") == true)
        #expect(t.exists("Library/Caches/com.tinyspeck.slackmacgap/Cache.db"), "the app is using it")
        #expect(backend.trashedPaths.isEmpty && backend.deletedPaths.isEmpty)
    }

    /// A rule can ask both guards at once. An executable name that is not running must not end the
    /// check before the owner gets its turn: the folder is live data either way.
    @Test func unmatchedProcessGuardStillChecksTheOwner() throws {
        let t = try TempDir()
        try t.file("Library/Caches/com.tinyspeck.slackmacgap/Cache.db", bytes: 512, ageDays: staleDays)
        let folder = t.path + "/Library/Caches/com.tinyspeck.slackmacgap"
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "test-trash"))
        let executor = CleanExecutor.injected(safety: safety(t),
                                              log: OperationLog(url: t.url.appending(path: "operations.jsonl")),
                                              removal: backend.backend,
                                              running: owners([slack]), home: t.path)
        let item = RemovalItem(path: folder, source: "test.owner", bytes: 512, action: .trash,
                               skipIfProcessRunning: ["cursor"], skipIfOwnerRunning: true)

        let report = executor.execute([item], dryRun: false, command: "test")

        #expect(report.items.map(\.result) == [.skipped], "Slack owns the folder even though cursor is not running")
        #expect(report.items.first?.message?.contains("Slack is running") == true)
        #expect(t.exists("Library/Caches/com.tinyspeck.slackmacgap/Cache.db"))
        #expect(backend.trashedPaths.isEmpty && backend.deletedPaths.isEmpty)
    }

    /// The app list costs a workspace scan, so a batch asks for it once instead of once per item.
    @Test func aBatchReadsTheOwnerListOnce() throws {
        let t = try TempDir()
        var items: [RemovalItem] = []
        for folder in ["Slack", "Other", "Third"] {
            try t.file("Library/Caches/\(folder)/x.bin", bytes: 512, ageDays: staleDays)
            items.append(RemovalItem(path: t.path + "/Library/Caches/\(folder)", source: "test.owner",
                                     bytes: 512, action: .trash, skipIfOwnerRunning: true))
        }
        let counter = OwnerReadCounter()
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "test-trash"))
        let executor = CleanExecutor.injected(safety: safety(t),
                                              log: OperationLog(url: t.url.appending(path: "operations.jsonl")),
                                              removal: backend.backend,
                                              running: counter.source(owners: [slack]), home: t.path)

        let report = executor.execute(items, dryRun: false, command: "test")

        #expect(counter.reads == 1, "a batch reads the app list once, not once per item")
        #expect(report.items.map(\.result) == [.skipped, .trashed, .trashed])
        #expect(report.items.first?.message?.contains("Slack is running") == true)

        // A batch that asks for no owner guard never pays for the list.
        let unused = OwnerReadCounter()
        let plain = CleanExecutor.injected(safety: safety(t),
                                           log: OperationLog(url: t.url.appending(path: "plain.jsonl")),
                                           removal: backend.backend,
                                           running: unused.source(owners: [slack]), home: t.path)
        _ = plain.execute([RemovalItem(path: t.path + "/Library/Caches/Other", source: "test.owner",
                                       bytes: 512, action: .trash)], dryRun: true, command: "test")
        #expect(unused.reads == 0)
    }

    // MARK: Compatibility

    /// A stored plan written before the owner guard existed has no `ownerSkips` field.
    @Test func oldPlanWithoutOwnerSkipsDecodes() throws {
        let t = try TempDir()
        try t.file("Library/Caches/Slack/x.bin", bytes: 512, ageDays: staleDays)
        let plan = CleanScanner(rules: [try rule(paths: [t.path + "/Library/Caches/*"])], safety: safety(t),
                                running: owners([slack]), home: t.path).scan()
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        var results = try #require(object["results"] as? [[String: Any]])
        #expect(results.first?["ownerSkips"] != nil, "the current encoder writes the field")
        results[0]["ownerSkips"] = nil
        object["results"] = results

        let decoded = try JSONDecoder().decode(CleanPlan.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.results.first?.ownerSkips.isEmpty == true)
        #expect(decoded.results.first?.rule.id == "test.owner")
    }

    /// The home folder reaches the guard in whatever case the caller's path happened to use.
    @Test func homePrefixComparisonIgnoresCase() {
        let owners = RunningOwners([slack])
        #expect(owners.owner(of: "/Users/Someone/Library/Caches/Slack/x", home: "/Users/someone")?.displayName == "Slack")
        #expect(owners.owner(of: "/users/someone/library/caches/slack/x", home: "/Users/Someone")?.displayName == "Slack")
        #expect(owners.owner(of: "/users/someone/library/caches/other/x", home: "/Users/Someone") == nil)
    }

    // MARK: Property

    @Test func skippedPathsAreExactlyTheRunningOwners() throws {
        let seed = ProcessInfo.processInfo.environment["RUNNING_OWNER_SEED"].flatMap(UInt64.init) ?? 0x5EED_01
        let iterations = ProcessInfo.processInfo.environment["RUNNING_OWNER_ITERATIONS"].flatMap(Int.init) ?? 20
        var rng = RunningOwnerGenerator.SplitMix64(seed: seed)
        for _ in 0..<iterations {
            let testCase = RunningOwnerGenerator.case(using: &rng)
            guard let failure = try mismatch(testCase) else { continue }
            let minimal = try shrink(testCase)
            Issue.record("""
                seed \(seed): \(failure)
                smallest failing case: apps \(minimal.apps.map { "\($0.displayName) \($0.bundleID ?? "-") \($0.names)" }), \
                folders \(minimal.folders)
                """)
            return
        }
    }

    // MARK: Property helpers

    /// One generated scan: what runs, and the folder names a wildcard rule expands to.
    fileprivate struct GeneratedCase {
        var apps: [RunningOwner]
        var folders: [String]
    }

    /// What the guard must do, worked out from the rule's documented contract rather than from the
    /// implementation: a folder belongs to an app when its lowercased name equals one of the app's
    /// names, its bundle identifier, or that identifier's last segment.
    private func ownerKeys(_ apps: [RunningOwner]) -> Set<String> {
        // Words that describe an app rather than name it, plus anything too short to be a product.
        let generic: Set<String> = ["app", "mac", "macos", "desktop", "client", "browser", "helper",
                                    "agent", "service", "daemon", "launcher", "updater", "main", "core", "ui"]
        var keys = Set<String>()
        for app in apps {
            for name in app.names where !name.isEmpty { keys.insert(name.lowercased()) }
            if let id = app.bundleID?.lowercased(), !id.isEmpty {
                keys.insert(id)
                if let tail = id.split(separator: ".").last.map(String.init), tail.count > 2,
                   !generic.contains(tail) { keys.insert(tail) }
            }
        }
        return keys
    }

    /// Runs one generated case and returns a description of what disagreed, or nil when it agreed.
    private func mismatch(_ c: GeneratedCase) throws -> String? {
        let t = try TempDir()
        for folder in c.folders {
            try t.file("Library/Application Support/\(folder)/Code Cache/x.bin", bytes: 4_096, ageDays: staleDays)
        }
        let rule = try rule(paths: [t.path + "/Library/Application Support/*/Code Cache"])
        let result = CleanScanner(rules: [rule], safety: safety(t), running: owners(c.apps), home: t.path)
            .scan().results[0]
        let keys = ownerKeys(c.apps)
        let all = c.folders.map { t.path + "/Library/Application Support/\($0)/Code Cache" }
        let expected = Set(zip(c.folders, all).filter { keys.contains($0.0.lowercased()) }.map(\.1))
        let skipped = skippedPaths(result, all: all)
        if skipped != expected {
            return "skipped \(skipped.sorted()) but expected \(expected.sorted()) for folders \(c.folders)"
        }
        let reported = Set(result.ownerSkips.map(\.path))
        if reported != expected { return "reported \(reported.sorted()) but skipped \(expected.sorted())" }
        if result.ownerSkips.contains(where: { $0.reason.isEmpty }) { return "a skip reason is empty" }
        return nil
    }

    /// Greedily removes apps and folders for as long as the case keeps failing, so the report shows a
    /// small witness instead of a generated pile.
    private func shrink(_ c: GeneratedCase) throws -> GeneratedCase {
        var current = c
        var changed = true
        while changed {
            changed = false
            for index in current.apps.indices {
                var candidate = current
                candidate.apps.remove(at: index)
                if try mismatch(candidate) != nil { current = candidate; changed = true; break }
            }
            if changed { continue }
            for index in current.folders.indices where current.folders.count > 1 {
                var candidate = current
                candidate.folders.remove(at: index)
                if try mismatch(candidate) != nil { current = candidate; changed = true; break }
            }
        }
        return current
    }
}

/// Counts how often a scan asks for the running app list.
private final class OwnerReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var reads: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func source(owners: [RunningOwner]) -> RunningApplications {
        RunningApplications(bundleIDs: { [] }, processNames: { [] },
                            runningOwners: {
                                self.lock.lock()
                                defer { self.lock.unlock() }
                                self.count += 1
                                return RunningOwners(owners)
                            })
    }
}

/// Generators for the owner property test. Namespaced and private to this file so parallel test work
/// cannot collide with it.
private enum RunningOwnerGenerator {
    /// Reproducible randomness: the same seed produces the same cases on every machine and run.
    struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }

        mutating func chance(_ oneIn: Int) -> Bool { int(0..<oneIn) == 0 }

        mutating func pick<T>(_ values: [T]) -> T { values[int(0..<values.count)] }

        mutating func casing(_ value: String) -> String {
            switch int(0..<4) {
            case 0: return value.lowercased()
            case 1: return value.uppercased()
            case 2: return value.capitalized
            default: return value
            }
        }
    }

    private static let productNames = ["Slack", "Discord", "Cursor", "Zed", "Safari", "Loop"]
    private static let decoys = ["Other", "Data", "Shared", "Library"]
    private static let vendors = ["com.tinyspeck", "com.hnc", "dev.zed", "com.apple", "io.loop"]

    static func `case`(using rng: inout SplitMix64) -> RunningOwnerTests.GeneratedCase {
        let appCount = rng.int(0..<4)
        let apps = (0..<appCount).map { _ -> RunningOwner in
            let product = rng.pick(productNames)
            var names = [rng.casing(product)]
            if rng.chance(2) { names.append(rng.casing(product) + " Helper") }
            let bundleID: String? = rng.chance(4) ? nil : "\(rng.pick(vendors)).\(rng.casing(product))"
            return RunningOwner(bundleID: bundleID, names: names)
        }
        let folderCount = rng.int(1..<5)
        var folders: [String] = []
        for _ in 0..<folderCount {
            let name = rng.chance(3) ? rng.pick(decoys) : rng.pick(productNames)
            let folder = rng.casing(name)
            if !folders.contains(where: { $0.lowercased() == folder.lowercased() }) { folders.append(folder) }
        }
        return RunningOwnerTests.GeneratedCase(apps: apps, folders: folders)
    }
}
