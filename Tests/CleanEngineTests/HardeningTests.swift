import Foundation
import Testing
@testable import CleanEngine

/// Hardening tests for the operation log, user-rule boundary, executor guards, scanner
/// cancellation/dedup, subprocess timeouts and the small caches. Each test uses a temporary
/// tree and injected fakes; nothing here touches the real Trash, the shared operations log,
/// or the machine's process table.
@Suite struct HardeningTests {
    // MARK: - OperationLog

    @Test func appendIsAtomicAndReadBack() throws {
        let t = try TempDir()
        let log = OperationLog(url: t.url.appending(path: "operations.jsonl"))
        log.append([OperationLog.Entry(time: Date(), command: "clean", path: "/tmp/a", source: "r", bytes: 1, result: "deleted", message: nil),
                    OperationLog.Entry(time: Date(), command: "clean", path: "/tmp/b", source: "r", bytes: 2, result: "trashed", message: nil)])
        log.append([OperationLog.Entry(time: Date(), command: "clean", path: "/tmp/c", source: "r", bytes: 3, result: "deleted", message: nil)])
        #expect(log.read(limit: 10).map(\.path) == ["/tmp/c", "/tmp/b", "/tmp/a"])
        #expect(log.readAll().skippedLines == 0)
    }

    @Test func oversizedLogRotatesKeepingOneGeneration() throws {
        let t = try TempDir()
        let url = t.url.appending(path: "operations.jsonl")
        let log = OperationLog(url: url)
        // Seed a log larger than the 2 MB cap; the next append must rotate it to .1 first.
        let filler = String(repeating: "x", count: 2 * 1024 * 1024 + 1024)
        try (filler + "\n").write(to: url, atomically: false, encoding: .utf8)
        log.append([OperationLog.Entry(time: Date(), command: "clean", path: "/after-rotate", source: "r", bytes: 1, result: "deleted", message: nil)])
        let rotated = url.path + ".1"
        #expect(FileManager.default.fileExists(atPath: rotated))
        let rotatedSize = try FileManager.default.attributesOfItem(atPath: rotated)[.size] as? Int ?? 0
        #expect(rotatedSize > 2 * 1024 * 1024)
        #expect(log.read(limit: 5).map(\.path) == ["/after-rotate"])
        #expect(log.read(limit: 1).first?.path == "/after-rotate")
    }

    @Test func tailReadSurvivesLineBoundaries() throws {
        let t = try TempDir()
        let log = OperationLog(url: t.url.appending(path: "operations.jsonl"))
        let entries = (0..<300).map { i in
            OperationLog.Entry(time: Date(), command: "clean", path: "/p/\(i)", source: "r", bytes: UInt64(i), result: "deleted", message: nil)
        }
        log.append(entries)
        let tail = log.read(limit: 5)
        #expect(tail.map(\.path) == ["/p/299", "/p/298", "/p/297", "/p/296", "/p/295"])
    }

    // MARK: - User rules

    private func userRule(_ id: String, paths: [String], risk: RiskLevel = .low, action: CleanAction = .trash,
                          selected: Bool? = nil, minAgeDays: Int = 0) -> CleanRule {
        CleanRule(id: id, title: id, description: "", category: "test", risk: risk, paths: paths,
                  minAgeDays: minAgeDays, selectedByDefault: selected, action: action)
    }

    @Test func userRuleBoundary() {
        #expect(userRule("ok", paths: ["~/Library/Caches/x/*"]).userRuleViolation() == nil)
        #expect(userRule("abs", paths: ["/etc/passwd"]).userRuleViolation() == .pathNotUnderHome("/etc/passwd"))
        #expect(userRule("escape", paths: ["~/../etc/*"]).userRuleViolation() == .parentReference("~/../etc/*"))
        #expect(userRule("age", paths: ["~/x/*"], minAgeDays: -1).userRuleViolation() == .negativeMinAge(-1))
        #expect(userRule("perm", paths: ["~/Library/Caches/x/*"], action: .delete).userRuleViolation() == .permanentDeleteOutsideTrash)
        #expect(userRule("trash-del", paths: ["~/.Trash/*"], action: .delete).userRuleViolation() == nil)
        #expect(userRule("high", paths: ["~/Downloads/*"], risk: .high, selected: true).userRuleViolation() == .highRiskPreSelected)
        #expect(userRule("high-ok", paths: ["~/Downloads/*"], risk: .high, selected: false).userRuleViolation() == nil)
    }

    // MARK: - PathSafety whitelist aliases

    @Test func whitelistMatchesThroughAliasPrefixes() {
        let home = MacHelperPaths.home.path
        let safety = PathSafety(protectedPaths: ["/System"], whitelist: ["/tmp/keep-*", "/var/keep"],
                                allowedRoots: [home, "/private/tmp", "/private/var"], minimumDepth: 1)
        #expect(safety.check("/private/tmp/keep-one") == .whitelisted("/private/tmp/keep-*"))
        #expect(safety.check("/private/var/keep") == .whitelisted("/private/var/keep"))
    }

    // MARK: - Executor: busy-marker memo and identity guard

    @Test func busyMarkerTableIsReadOncePerBatch() throws {
        let t = try TempDir()
        let counter = CounterBox()
        let running = RunningApplications(bundleIDs: { counter.bump(); return [] },
                                        processNames: { counter.bump(); return [] })
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "trash"))
        let safety = PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
        let executor = CleanExecutor.injected(safety: safety, log: OperationLog(url: t.url.appending(path: "ops.jsonl")),
                                               removal: backend.backend, running: running)
        let file = try t.file("x/y.bin")
        let item = RemovalItem(path: file, source: "r", bytes: 1, action: .trash,
                               skipIfRunning: ["com.example.never"], skipIfProcessRunning: ["never-proc"])
        // Four items stay at or below the sharing bound, so the memo is deliberately not used:
        // every item re-reads fresh (the same semantics the guard tests rely on).
        let report = executor.execute([item, item, item, item], dryRun: true, command: "test")
        #expect(report.items.count == 4)
        #expect(counter.count >= 4, "short batches re-read per item, got \(counter.count)")
        // A large batch shares one read across items while it is inside the TTL.
        let many = (0..<60).map { _ in item }
        counter.resetForTest()
        let large = executor.execute(many, dryRun: true, command: "test")
        #expect(large.items.count == 60)
        #expect(counter.count <= 4, "large batch reads tables once, got \(counter.count)")
    }

    @Test func identityMismatchIsSkippedNotRemoved() throws {
        let t = try TempDir()
        let file = try t.file("x/y.bin")
        func identity(_ path: String) -> (device: Int32, inode: UInt64)? {
            var st = stat()
            guard lstat(path, &st) == 0 else { return nil }
            return (device: st.st_dev, inode: UInt64(st.st_ino))
        }
        let real = try #require(identity(file))
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "trash"))
        let safety = PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
        let executor = CleanExecutor.injected(safety: safety, log: OperationLog(url: t.url.appending(path: "ops.jsonl")),
                                               removal: backend.backend, running: nothingRunning)
        let mismatched = RemovalItem(path: file, source: "r", bytes: 1, action: .trash,
                                     expectedDevice: real.device, expectedInode: real.inode + 1)
        let report = executor.execute([mismatched], dryRun: false, command: "test")
        #expect(report.items.first?.result == .skipped)
        #expect(report.items.first?.message == "changed since the preview")
        #expect(t.exists("x/y.bin"))
        #expect(backend.trashedPaths.isEmpty && backend.deletedPaths.isEmpty)
    }

    @Test func matchingIdentityRemoves() throws {
        let t = try TempDir()
        let file = try t.file("x/y.bin")
        var st = stat()
        #expect(lstat(file, &st) == 0)
        let backend = TestTrashBackend(trashDirectory: t.url.appending(path: "trash"))
        let safety = PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
        let executor = CleanExecutor.injected(safety: safety, log: OperationLog(url: t.url.appending(path: "ops.jsonl")),
                                               removal: backend.backend, running: nothingRunning)
        let item = RemovalItem(path: file, source: "r", bytes: 1, action: .trash,
                               expectedDevice: st.st_dev, expectedInode: UInt64(st.st_ino))
        let report = executor.execute([item], dryRun: false, command: "test")
        #expect(report.items.first?.result == .trashed)
        #expect(!t.exists("x/y.bin"))
    }

    // MARK: - Scanner dedup and cancellation

    @Test func hardLinksAreMeasuredOnce() throws {
        let t = try TempDir()
        let original = try t.file("a/one.bin")
        let link = t.path + "/a/two.bin"
        try FileManager.default.linkItem(atPath: original, toPath: link)
        let measured = CleanScanner.measure([original, link])
        let unique = CleanScanner.deDuplicatedByIdentity(measured)
        #expect(unique.count == 1)
    }

    // MARK: - Subprocess hard timeout

    @Test func subprocessTimesOutAndIsKilled() {
        let start = Date()
        let result = SubprocessRunner.run(["/bin/sh", "-c", "sleep 5"], timeout: 0.3)
        let elapsed = Date().timeIntervalSince(start)
        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(elapsed < 4, "hard deadline, got \(elapsed)s")
    }

    @Test func subprocessNoStdinHang() {
        // `/bin/cat` with stdin = null device reads EOF at once and exits 0 without ever being
        // given terminal input; the runner must return promptly with that success, not hang.
        let start = Date()
        let result = SubprocessRunner.run(["/bin/cat"], timeout: 5)
        let elapsed = Date().timeIntervalSince(start)
        #expect(result.status == 0)
        #expect(!result.timedOut)
        #expect(elapsed < 4, "null stdin returns promptly, got \(elapsed)s")
    }

    // MARK: - Availability and directory caches

    @Test func availabilityProbeIsMemoized() {
        AvailabilityCache.shared.reset()
        var runs = 0
        let lock = NSLock()
        func probe() -> Bool {
            lock.lock()
            runs += 1
            lock.unlock()
            return true
        }
        let first = AvailabilityCache.shared.verdict(key: "hardening.test.probe") { probe() }
        let second = AvailabilityCache.shared.verdict(key: "hardening.test.probe") { probe() }
        #expect(first && second)
        #expect(runs == 1)
    }

    @Test func directoryEntriesAreMemoized() throws {
        let t = try TempDir()
        try t.file("d/a.txt")
        let cache = DirectoryEntriesCache()
        var loads = 0
        let load: () -> [String] = { loads += 1; return ["a.txt"] }
        #expect(cache.entries(in: t.path + "/d") { load() } == ["a.txt"])
        #expect(cache.entries(in: t.path + "/d") { load() } == ["a.txt"])
        #expect(loads == 1)
        cache.reset()
        #expect(cache.entries(in: t.path + "/d") { load() } == ["a.txt"])
        #expect(loads == 2)
    }
}

/// Thread-safe call counter for the busy-marker memo test.
final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func bump() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func resetForTest() {
        lock.lock()
        value = 0
        lock.unlock()
    }
}
