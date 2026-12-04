import Darwin
import Foundation
import Testing
@testable import CleanEngine

/// Proves that the optimised scan picks exactly the same items as the original implementation.
///
/// The reference below is a literal copy of the pre-optimisation loop in `CleanScanner.scan`:
/// a linear `claimed` list and an uncached `PathSafety.check` for every expanded path. The test
/// runs both against randomly generated trees, rules, exclusions and whitelists and compares every
/// field of every candidate, plus the refused matches and the skipped rules.
///
/// `CLEAN_SCAN_EQUIVALENCE_ITERATIONS` raises or lowers the number of trees (default 24).
@Suite struct CleanScanPerfEquivalenceTests {
    static var iterations: Int {
        Int(ProcessInfo.processInfo.environment["CLEAN_SCAN_EQUIVALENCE_ITERATIONS"] ?? "") ?? 24
    }

    @Test func randomTreesMatchReference() throws {
        var generator = SplitMix64(seed: 0xC1EA5_5CA9)
        for iteration in 0..<Self.iterations {
            let fixture = try FuzzFixture(generator: &generator)
            let actual = CleanScanner(rules: fixture.rules, safety: fixture.safety, now: fixture.now,
                                      running: fixture.running).scan()
            let expected = fixture.referencePlan()

            #expect(actual.results.count == expected.count, "iteration \(iteration) seed \(fixture.seed)")
            for index in actual.results.indices where index < expected.count {
                let got = actual.results[index]
                let want = expected[index]
                let context = "iteration \(iteration) seed \(fixture.seed) rule \(want.rule.id)"

                #expect(got.skippedReason == want.skippedReason, "\(context) skipped")
                #expect(Set(got.refused) == Set(want.refused), "\(context) refused got \(got.refused) want \(want.refused)")
                #expect(Set(got.candidates.map(\.path)) == Set(want.candidates.map(\.path)),
                        "\(context) candidates got \(got.candidates.map(\.path)) want \(want.candidates.map(\.path))")

                let gotByPath = Dictionary(got.candidates.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                for candidate in want.candidates {
                    guard let match = gotByPath[candidate.path] else { continue }
                    #expect(match.size == candidate.size, "\(context) size \(candidate.path)")
                    #expect(match.isDirectory == candidate.isDirectory, "\(context) kind \(candidate.path)")
                    #expect(match.selected == candidate.selected, "\(context) selected \(candidate.path)")
                    #expect((match.note == nil) == (candidate.note == nil), "\(context) note \(candidate.path)")
                    if let a = match.modified, let b = candidate.modified {
                        #expect(abs(a.timeIntervalSince(b)) < 1, "\(context) modified \(candidate.path)")
                    } else {
                        #expect(match.modified == nil && candidate.modified == nil, "\(context) modified \(candidate.path)")
                    }
                }

            }
            for candidate in actual.results.flatMap(\.candidates) {
                #expect(fixture.safety.check(candidate.path) == .allowed, "iteration \(iteration) unsafe candidate \(candidate.path)")
                #expect(!fixture.insideProtected(candidate.path), "iteration \(iteration) protected candidate \(candidate.path)")
            }
        }
    }

    /// The fast subtree sizer must report the same allocated bytes as a per-item walk, including
    /// hard links that appear in two separately measured directories.
    @Test func measuredSizesMatchPerItemAccounting() throws {
        let t = try TempDir()
        try t.dir("one/nested")
        try t.dir("two")
        try t.file("one/a.bin", bytes: 9_000)
        try t.file("one/nested/b.bin", bytes: 17_000)
        try t.file("two/c.bin", bytes: 3_000)
        try FileManager.default.linkItem(atPath: t.path + "/one/a.bin", toPath: t.path + "/two/linked.bin")

        for dir in ["one", "one/nested", "two"] {
            let path = t.path + "/" + dir
            var seen: Set<UInt64> = []
            let expected = referenceSize(path, seen: &seen)
            let measured = CleanScanner.measure(path)
            #expect(measured?.size == expected, "\(dir): got \(String(describing: measured?.size)) want \(expected)")
            #expect(measured?.isDirectory == true)
        }
    }

    /// A symlink inside the writable area that points at protected data must be refused, not
    /// even when the same parent is checked many times.
    @Test func symlinkedParentsStayProtected() throws {
        let t = try TempDir()
        try t.dir("Library/Caches/real")
        try t.file("Library/Keychains/secret/db", bytes: 100)
        try t.file("Documents/notes.txt", bytes: 100)
        try t.file("Library/Caches/real/keep.bin", bytes: 100)
        try FileManager.default.createSymbolicLink(atPath: t.path + "/Library/Caches/keys",
                                                   withDestinationPath: t.path + "/Library/Keychains/secret")
        try FileManager.default.createSymbolicLink(atPath: t.path + "/Library/Caches/docs",
                                                   withDestinationPath: t.path + "/Documents")

        let safety = PathSafety(protectedPaths: [t.path + "/Library/Keychains", t.path + "/Documents"],
                                whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
        let rules = try [
            fuzzRule("cache", ["\(t.path)/Library/Caches/*"], minAge: 0),
            fuzzRule("cache-deep", ["\(t.path)/Library/Caches/*/*"], minAge: 0),
        ]
        let plan = CleanScanner(rules: rules, safety: safety, now: Date(),
                                running: RunningApplications(bundleIDs: { [] }, processNames: { [] })).scan()
        let candidates = plan.results.flatMap(\.candidates)
        #expect(candidates.allSatisfy { safety.check($0.path) == .allowed })
        #expect(!candidates.contains { $0.path.hasPrefix(t.path + "/Library/Keychains") })
        #expect(!candidates.contains { $0.path.hasPrefix(t.path + "/Documents") })
        #expect(plan.results.flatMap(\.refused).contains(t.path + "/Library/Caches/keys/db"))
        #expect(plan.results.flatMap(\.refused).contains(t.path + "/Library/Caches/docs/notes.txt"))
    }
}

// MARK: - Reference scan

/// The pre-optimisation algorithm, kept literal on purpose: linear claimed list, uncached checks.
private struct ReferenceScan {
    let rules: [CleanRule]
    let safety: PathSafety
    let now: Date
    let running: RunningApplications

    func plan() -> [RuleResult] {
        var claimed: [String] = []
        var results: [RuleResult] = []
        let appBundleIDs = running.bundleIDs()
        let processes = rules.contains { !$0.skipIfProcessRunning.isEmpty }
            ? Set(running.processNames().map { $0.lowercased() }) : []
        for rule in rules {
            let busy = rule.skipIfRunning.first(where: appBundleIDs.contains)
                ?? rule.skipIfProcessRunning.first { processes.contains(String($0.prefix(32)).lowercased()) }
            if let app = busy {
                claimed += rule.paths.flatMap(expandGlob).map(PathSafety.normalize)
                results.append(RuleResult(rule: rule, candidates: [], skippedReason: "\(app) is running", refused: []))
                continue
            }
            let excluded = rule.exclude.map(expandTilde)
            var paths: [String] = []
            var refused: [String] = []
            for pattern in rule.paths {
                for path in expandGlob(pattern) {
                    let p = PathSafety.normalize(path)
                    if excluded.contains(where: { fnmatch($0, p, FNM_PATHNAME) == 0 }) { continue }
                    if claimed.contains(where: { p == $0 || p.hasPrefix($0 + "/") || $0.hasPrefix(p + "/") }) { continue }
                    guard safety.check(p) == .allowed else { refused.append(p); continue }
                    paths.append(p)
                }
            }
            let minAge = TimeInterval(rule.minAgeDays) * 86_400
            let candidates = CleanScanner.measure(paths).compactMap { item -> CleanCandidate? in
                guard item.size > 0 else { return nil }
                if minAge > 0, let m = item.modified, now.timeIntervalSince(m) < minAge { return nil }
                let owner = (item.path as NSString).lastPathComponent
                let ownerRunning = appBundleIDs.contains(owner)
                return CleanCandidate(ruleID: rule.id, path: item.path, size: item.size, modified: item.modified,
                                      isDirectory: item.isDirectory, selected: rule.selectedByDefault && !ownerRunning,
                                      note: ownerRunning ? "App is running" : nil)
            }
            claimed += candidates.map(\.path)
            results.append(RuleResult(rule: rule, candidates: candidates.sorted { $0.size > $1.size },
                                      skippedReason: nil, refused: refused))
        }
        return results
    }
}

// MARK: - Random fixture

private struct FuzzFixture {
    private let temp: TempDir
    let seed: UInt64
    let home: String
    let safety: PathSafety
    let rules: [CleanRule]
    let now: Date
    let running: RunningApplications
    let protectedPaths: [String]

    init(generator: inout SplitMix64) throws {
        let tempDir = try TempDir()
        temp = tempDir
        home = tempDir.path
        seed = generator.seed
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        now = fixedNow
        let fm = FileManager.default
        func write(_ path: String, bytes: Int, ageDays: Double) {
            writeFile(path, bytes: bytes, ageDays: ageDays, now: fixedNow)
        }

        let cacheNames = ["alpha", "beta", "gamma", "delta", "notes.txt", "empty.bin"]
        let logNames = ["one.log", "two.log", "old.log"]
        try fm.createDirectory(atPath: home + "/Library/Caches", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Caches/common", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Logs", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Preferences", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Keychains/secret", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/.npm/_cacache", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Code/App", withIntermediateDirectories: true)

        for name in cacheNames {
            if generator.next() % 3 != 0 { try fm.createDirectory(atPath: home + "/Library/Caches/" + name, withIntermediateDirectories: true) }
            for f in 0..<Int(generator.next() % 4) {
                write(home + "/Library/Caches/\(name)/file\(f).bin", bytes: Int(generator.next() % 3000),
                          ageDays: Double(generator.next() % 200))
            }
        }
        for f in 0..<Int(generator.next() % 5) {
            write(home + "/Library/Caches/common/deep\(f).bin", bytes: Int(generator.next() % 3000),
                      ageDays: Double(generator.next() % 200))
        }
        for name in logNames {
            write(home + "/Library/Logs/" + name, bytes: Int(generator.next() % 2000),
                      ageDays: Double(generator.next() % 200))
        }
        for f in 0..<2 { write(home + "/Library/Preferences/com.fuzz.\(f).plist", bytes: 200, ageDays: 100) }
        for f in 0..<2 { write(home + "/Library/Keychains/secret/key\(f).db", bytes: Int(generator.next() % 500) + 1, ageDays: 30) }
        for f in 0..<3 { write(home + "/Documents/note\(f).pdf", bytes: Int(generator.next() % 500) + 1, ageDays: 30) }
        for f in 0..<2 { write(home + "/.npm/_cacache/chunk\(f)", bytes: Int(generator.next() % 1500), ageDays: 10) }
        for f in 0..<2 { write(home + "/Code/App/build\(f).o", bytes: Int(generator.next() % 1500), ageDays: 10) }

        // Symlinked parents: one into protected data, one into a harmless sibling.
        if generator.next() % 2 == 0 {
            try? fm.createSymbolicLink(atPath: home + "/Library/Caches/keys",
                                       withDestinationPath: home + "/Library/Keychains/secret")
        }
        if generator.next() % 2 == 0 {
            try? fm.createSymbolicLink(atPath: home + "/Library/Caches/logs-link",
                                       withDestinationPath: home + "/Library/Logs")
        }

        protectedPaths = [home + "/Library/Keychains", home + "/Documents"]
        let whitelist: [String] = generator.next() % 3 == 0
            ? [home + "/Library/Caches/common", home + "/Library/Logs/old.log"] : []
        safety = PathSafety(protectedPaths: PathSafety.systemPaths.filter { $0 != "/Volumes" } + protectedPaths,
                            whitelist: whitelist, allowedRoots: [home], minimumDepth: 2)

        running = RunningApplications(bundleIDs: { ["com.fuzz.running"] }, processNames: { ["fuzzprocess"] })
        rules = try FuzzFixture.makeRules(generator: &generator, home: home)
    }

    func referencePlan() -> [RuleResult] {
        ReferenceScan(rules: rules, safety: safety, now: now, running: running).plan()
    }

    func insideProtected(_ path: String) -> Bool {
        protectedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }


    private static func makeRules(generator: inout SplitMix64, home: String) throws -> [CleanRule] {
        let patternPool = [
            home + "/Library/Caches/*",
            home + "/Library/Caches/*/*",
            home + "/Library/Caches/common/*",
            home + "/Library/Logs/*",
            home + "/Library/Logs/*.log",
            home + "/Library/Preferences/*",
            home + "/Library/Keychains/*",
            home + "/Library/Keychains/secret/*",
            home + "/Documents/*",
            home + "/.npm/*",
            home + "/.npm/_cacache/*",
            home + "/Code/App/*",
            home + "/Library/Caches/notes.txt",
        ]
        let excludePool = [
            home + "/Library/Caches/common",
            home + "/Library/Caches/*/file0.bin",
            home + "/Library/Logs/old.log",
            home + "/Library/Logs/*.log",
        ]
        var rules: [CleanRule] = []
        for i in 0..<(2 + Int(generator.next() % 5)) {
            var paths: [String] = []
            for _ in 0..<(1 + Int(generator.next() % 3)) {
                paths.append(patternPool[Int(generator.next() % UInt64(patternPool.count))])
            }
            var exclude: [String] = []
            if generator.next() % 2 == 0 {
                exclude.append(excludePool[Int(generator.next() % UInt64(excludePool.count))])
            }
            let skip = generator.next() % 5 == 0
            rules.append(try fuzzRule("fuzz-\(i)", paths,
                                      exclude: exclude,
                                      minAge: generator.next() % 3 == 0 ? 30 : 0,
                                      selected: generator.next() % 2 == 0,
                                      skipRunning: skip ? ["com.fuzz.running"] : [],
                                      skipProcess: !skip && generator.next() % 6 == 0 ? ["fuzzprocess"] : []))
        }
        return rules
    }
}

private func fuzzRule(_ id: String, _ paths: [String], exclude: [String] = [], minAge: Int = 0,
                      selected: Bool = true, skipRunning: [String] = [], skipProcess: [String] = []) throws -> CleanRule {
    let json: [String: Any] = ["id": id, "title": id, "category": "test", "risk": "low", "paths": paths,
                               "exclude": exclude, "minAgeDays": minAge, "action": "delete",
                               "selectedByDefault": selected, "skipIfRunning": skipRunning,
                               "skipIfProcessRunning": skipProcess]
    return try JSONDecoder().decode(CleanRule.self, from: JSONSerialization.data(withJSONObject: json))
}

/// Allocated bytes below a directory, with hard links counted once for this item, as the original
/// `DiskScanner` walk did. Used only as an oracle in tests.
private func referenceSize(_ path: String, seen: inout Set<UInt64>) -> UInt64 {
    var st = stat()
    guard lstat(path, &st) == 0 else { return 0 }
    if (st.st_mode & S_IFMT) == S_IFDIR {
        let children = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return children.reduce(0) { $0 + referenceSize(path + "/" + $1, seen: &seen) }
    }
    let bytes = UInt64(st.st_blocks) * 512
    guard st.st_nlink > 1 else { return bytes }
    let key = UInt64(UInt32(bitPattern: st.st_dev)) << 40 ^ UInt64(st.st_ino)
    return seen.insert(key).inserted ? bytes : 0
}

private func writeFile(_ path: String, bytes: Int, ageDays: Double, now: Date) {
    FileManager.default.createFile(atPath: path, contents: Data(repeating: 7, count: bytes))
    if ageDays > 0 {
        try? FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ageDays * 86_400)],
                                              ofItemAtPath: path)
    }
}

// MARK: - Deterministic randomness

/// SplitMix64: tiny, fixed, and stable across machines, so a failing seed reproduces anywhere.
private struct SplitMix64 {
    private(set) var seed: UInt64
    init(seed: UInt64) { self.seed = seed }
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
