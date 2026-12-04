import Foundation
import Testing
@testable import CleanEngine

/// Reproducible timing for the cleaning and artifact scans on a fixed, generated fake home folder.
///
/// Disabled unless `CLEAN_SCAN_BENCH=1` is set: the real test suite must not spend minutes scanning.
/// The fixture is generated once under `CLEAN_SCAN_BENCH_HOME` and reused, so the same tree can be
/// scanned by an old and a new build of the package (`scripts/perf/clean-scan-bench.sh` does the
/// interleaving and prints the medians). Nothing here reads or removes the real home folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLEAN_SCAN_BENCH"] == "1"))
struct CleanScanPerfBenchmark {
    static var home: String {
        ProcessInfo.processInfo.environment["CLEAN_SCAN_BENCH_HOME"]
            ?? FileManager.default.temporaryDirectory.appending(path: "clean-scan-bench-home").path
    }

    @Test func scan() throws {
        let home = try BenchHome.prepare(at: Self.home)
        let rules = try BenchHome.rules(home: home)
        let safety = BenchHome.safety(home: home)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let running = RunningApplications(bundleIDs: { ["com.bench.runningapp"] }, processNames: { ["benchprocess"] })

        // One warm-up scan so page cache and dyld work are not counted.
        _ = CleanScanner(rules: rules, safety: safety, now: now, running: running).scan()

        let clock = ContinuousClock()
        let started = clock.now
        let plan = CleanScanner(rules: rules, safety: safety, now: now, running: running).scan()
        let elapsed = clock.now - started
        let candidates = plan.results.flatMap(\.candidates)
        print("BENCH name=clean-scan ms=\(BenchHome.format(elapsed)) rules=\(rules.count) candidates=\(candidates.count) bytes=\(plan.totalSize)")
    }

    @Test func artifacts() throws {
        let home = try BenchHome.prepare(at: Self.home)
        let roots = [home + "/Code"]
        let detectors = try ArtifactDetector.loadBuiltIn()
        let safety = BenchHome.safety(home: home)
        let scanner = ArtifactScanner(detectors: detectors)

        _ = scanner.scan(roots: roots, safety: safety)

        let clock = ContinuousClock()
        let started = clock.now
        let result = scanner.scan(roots: roots, safety: safety)
        let elapsed = clock.now - started
        print("BENCH name=clean-artifacts ms=\(BenchHome.format(elapsed)) artifacts=\(result.artifacts.count) skipped=\(result.skipped.count)")
    }

    /// Phase breakdown, used to explain the number. Not part of the pass/fail contract.
    @Test func phases() throws {
        let home = try BenchHome.prepare(at: Self.home)
        let rules = try BenchHome.rules(home: home)
        let safety = BenchHome.safety(home: home)
        let clock = ContinuousClock()

        let globStarted = clock.now
        var expanded: [String] = []
        for rule in rules {
            for pattern in rule.paths { expanded += expandGlob(pattern) }
        }
        print("BENCH name=phase-expand ms=\(BenchHome.format(globStarted.duration(to: clock.now))) paths=\(expanded.count)")

        let normalized = expanded.map(PathSafety.normalize)
        let parents = Set(normalized.map { ($0 as NSString).deletingLastPathComponent })
        let safetyStarted = clock.now
        var allowed = 0
        for path in normalized where safety.check(path) == .allowed { allowed += 1 }
        print("BENCH name=phase-safety ms=\(BenchHome.format(safetyStarted.duration(to: clock.now))) paths=\(normalized.count) uniqueParents=\(parents.count) allowed=\(allowed)")

        var st = stat()
        let files = normalized.filter { lstat($0, &st) == 0 && (st.st_mode & S_IFMT) != S_IFDIR }
        let dirs = normalized.filter { lstat($0, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR }
        let filesStarted = clock.now
        _ = CleanScanner.measure(files)
        print("BENCH name=phase-measure-files ms=\(BenchHome.format(filesStarted.duration(to: clock.now))) files=\(files.count)")
        let dirsStarted = clock.now
        _ = CleanScanner.measure(dirs)
        print("BENCH name=phase-measure-dirs ms=\(BenchHome.format(dirsStarted.duration(to: clock.now))) dirs=\(dirs.count)")
    }
}

// MARK: - Fixture

private enum BenchHome {
    static let benchBundleID = "com.bench.BigApp"
    static let version = 4

    static func format(_ d: Duration) -> String {
        let millis = Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000
        return String(format: "%.3f", millis)
    }

    /// The cleaning policy the real app uses, with the fake home as the only writable root.
    static func safety(home: String) -> PathSafety {
        let protected = PathSafety.protectedInHome + PathSafety.personalFolders
        return PathSafety(protectedPaths: PathSafety.systemPaths.filter { $0 != "/Volumes" } + protected.map { home + "/" + $0 },
                          whitelist: [home + "/Library/Caches/com.keep.me", home + "/Library/Logs/BigApp/*.log"],
                          allowedRoots: [home], minimumDepth: 2)
    }

    /// Built-in rules pointed at the fake home instead of `~`.
    static func rules(home: String) throws -> [CleanRule] {
        try RuleSet.load(includeUserRules: false).map { rule in
            var rule = rule
            rule.paths = rule.paths.map { home + String($0.dropFirst()) }
            rule.exclude = rule.exclude.map { home + String($0.dropFirst()) }
            return rule
        }
    }

    /// Generates the fixture once; later runs reuse the same tree.
    @discardableResult
    static func prepare(at home: String) throws -> String {
        let marker = home + "/.bench-version"
        if let existing = try? String(contentsOfFile: marker, encoding: .utf8), existing == "\(version)" { return home }
        let fm = FileManager.default
        try? fm.removeItem(atPath: home)
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: home)
        let old = Date().addingTimeInterval(-90 * 86_400)

        let data4k = Data(repeating: 0x41, count: 4096)
        let data16k = Data(repeating: 0x42, count: 16_384)
        func file(_ rel: String, _ data: Data = Data(repeating: 0x41, count: 4096), age: Date? = nil) throws {
            let url = root.appending(path: rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            if let age { try fm.setAttributes([.modificationDate: age], ofItemAtPath: url.path) }
        }

        // ~/Library/Caches: the broad `~/Library/Caches/*` rule, plus narrower rules inside it.
        for app in 0..<60 {
            for sub in 0..<3 {
                for f in 0..<6 {
                    try file("Library/Caches/app\(app)/sub\(sub)/file\(f).cache", data4k)
                }
            }
            try file("Library/Caches/app\(app)/index.db", data16k)
        }
        for f in 0..<80 { try file("Library/Caches/com.apple.Safari/Cache.db.\(f)", data4k, age: old) }
        for f in 0..<120 { try file("Library/Caches/Homebrew/downloads/pkg-\(f)--1.0.tar.gz", data16k) }
        for f in 0..<100 { try file("Library/Caches/ms-playwright/chromium-\(f)/chrome-mac/Chromium.app/Contents/x", data4k) }
        try file("Library/Caches/com.keep.me/data.bin")   // whitelisted in the fixture policy
        for f in 0..<40 { try file("Library/Caches/com.crashlytics.data/com.bench.BigApp/\(f).db", data4k) }

        // ~/Library/Developer/Xcode/DerivedData: many projects with deep build trees.
        for project in 0..<12 {
            for module in 0..<4 {
                for f in 0..<120 {
                    try file("Library/Developer/Xcode/DerivedData/Proj\(project)-abc/Build/Intermediates.noindex/Mod\(module)/Objects/file\(f).o", data4k)
                }
            }
            try file("Library/Developer/Xcode/DerivedData/Proj\(project)-abc/Build/Products/Release/Proj\(project).app/x", data16k)
        }

        // App caches and logs, plus the protected areas that must never show up.
        for f in 0..<60 { try file("Library/Application Support/Google/Chrome/Default/Code Cache/js/\(f)_0", data4k) }
        for f in 0..<40 { try file("Library/Application Support/Google/Chrome/Default/GPUCache/\(f)", data4k) }
        for f in 0..<200 { try file(".npm/_cacache/content-v2/sha512/ab/cd/\(f)", data4k) }
        for f in 0..<100 { try file(".cargo/registry/cache/index.crates.io-6f17d22bba15001f/crate-\(f).crate", data16k) }
        for f in 0..<90 { try file(".claude/projects/-Users-bench-proj/\(f).jsonl", data16k) }
        for f in 0..<120 { try file(".codex/sessions/2026/12/0\(f % 9)/rollout-\(f).jsonl", data4k) }
        for f in 0..<40 { try file("Library/Logs/DiagnosticReports/Proj-2026-11-\(f % 28)-120000.ips", data4k) }
        for f in 0..<30 { try file("Library/Logs/BigApp/bigapp-\(f).log", data4k, age: old) }
        for f in 0..<70 { try file(".Trash/trashed-\(f).bin", data4k) }
        for f in 0..<25 { try file(".omlx/logs/server.log.\(f)", data4k) }
        for f in 0..<10 { try file(".ollama/logs/server-\(f).log", data4k) }
        for f in 0..<50 { try file("Library/Containers/com.bench.BigApp/Data/Library/Caches/cache\(f)/x", data4k) }
        // Protected: never candidates.
        for f in 0..<10 { try file("Library/Keychains/key\(f).db", data4k) }
        for f in 0..<10 { try file("Documents/important-\(f).pdf", data4k) }
        for f in 0..<10 { try file("Library/Preferences/com.bench.\(f).plist", data4k) }

        // Project artifacts: node_modules, target, .build, vendor and nested repos.
        for project in 0..<8 {
            try file("Code/proj\(project)/package.json", Data("{}".utf8))
            for f in 0..<150 { try file("Code/proj\(project)/node_modules/pkg\(f % 30)/index.js", data4k) }
            try file("Code/proj\(project)/Cargo.toml", Data("[package]".utf8))
            for f in 0..<80 { try file("Code/proj\(project)/target/debug/build\(f).rlib", data16k) }
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: home + "/Code/proj\(project)/node_modules")
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: home + "/Code/proj\(project)/target")
        }
        for f in 0..<80 { try file("Code/nested\(f)/package.json", Data("{}".utf8)) }
        for _ in 0..<80 { try file("Code/nested/node_modules/.git/HEAD", Data("ref: x".utf8)) }
        for f in 0..<60 { try file("Code/vendored/vendor/lib\(f).swift", data4k) }

        try "\(version)".write(toFile: marker, atomically: true, encoding: .utf8)
        return home
    }
}
