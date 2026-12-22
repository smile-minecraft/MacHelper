import Dispatch
import Foundation
import Testing
@testable import CleanEngine

/// The claim that keeps a scheduled clean and a manual one apart, exercised in a temporary folder:
/// the real `~/Library/Application Support/MacHelper/autoclean.json` is never read, locked or
/// written here, and every clean is a stub that touches nothing.
@Suite struct AutoCleanClaimTests {
    /// A clean that announces that it started and then waits, so a test can send a second check
    /// while the first one is still inside the clean.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var starts = 0
        let started = DispatchSemaphore(value: 0)
        private let finish = DispatchSemaphore(value: 0)

        func run() -> (CleanReport, [TaskOutcome]) {
            lock.lock()
            starts += 1
            lock.unlock()
            started.signal()
            // Bounded: a check that wrongly entered the clean fails its assertions instead of
            // wedging the test run.
            _ = finish.wait(timeout: .now() + 5)
            return (CleanReport(schemaVersion: 1, dryRun: false, items: []), [])
        }

        func release() { finish.signal() }

        var startCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return starts
        }
    }

    /// One guarded clean running on a background queue, with its outcome kept for the test.
    private final class Attempt: @unchecked Sendable {
        private let configURL: URL
        private let now: Date
        private let regardlessOfSchedule: Bool
        private let gate: Gate
        private let lock = NSLock()
        private var stored: Result<AutoClean.GuardedRun, Error>?
        let finished = DispatchSemaphore(value: 0)

        init(configURL: URL, now: Date, regardlessOfSchedule: Bool, gate: Gate) {
            self.configURL = configURL
            self.now = now
            self.regardlessOfSchedule = regardlessOfSchedule
            self.gate = gate
        }

        func start() {
            DispatchQueue.global().async {
                let result = Result {
                    try AutoClean.runIfDue(configURL: self.configURL, now: self.now,
                                           regardlessOfSchedule: self.regardlessOfSchedule,
                                           rules: { [] }, clean: { _, _ in self.gate.run() })
                }
                self.lock.lock()
                self.stored = result
                self.lock.unlock()
                self.finished.signal()
            }
        }

        var outcome: Result<AutoClean.GuardedRun, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private func waitForSignal(_ semaphore: DispatchSemaphore, timeout: TimeInterval = 10) async -> Bool {
        // A semaphore cannot be awaited from an async context; the wait itself is short and bounded.
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: semaphore.wait(timeout: .now() + timeout) == .success)
            }
        }
    }

    private func dueConfig(in t: TempDir) throws -> URL {
        let configURL = t.url.appending(path: "autoclean.json")
        var config = AutoCleanConfig()
        config.enabled = true
        config.frequency = .hourly
        try AutoClean.save(config, to: configURL)
        return configURL
    }

    @Test func claimIsExclusiveAndComesBackAfterRelease() throws {
        let t = try TempDir()
        let lockURL = AutoClean.lockURL(for: t.url.appending(path: "autoclean.json"))
        #expect(lockURL.path == t.path + "/autoclean.json.lock", "the lock lives beside the config")

        let held = try #require(try AutoCleanClaim.acquire(at: lockURL))
        #expect(try AutoCleanClaim.acquire(at: lockURL) == nil, "a second claim on a held lock is refused")
        held.release()
        let again = try #require(try AutoCleanClaim.acquire(at: lockURL))
        again.release()
    }

    /// Two due checks of the same config, overlapping in time: the first holds the claim while it
    /// cleans, and the second one, arriving inside that clean, finds the claim taken.
    @Test func overlappingDueChecksCleanOnce() async throws {
        let t = try TempDir()
        let configURL = try dueConfig(in: t)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let gate = Gate()
        let first = Attempt(configURL: configURL, now: now, regardlessOfSchedule: false, gate: gate)
        first.start()
        try #require(await waitForSignal(gate.started), "the first check never reached its clean")

        // The first check is inside the clean and holds the claim. This second check of the same
        // due config must stand down instead of cleaning alongside it.
        let second = try AutoClean.runIfDue(configURL: configURL, now: now, rules: { [] },
                                            clean: { _, _ in gate.run() })
        gate.release()
        try #require(await waitForSignal(first.finished), "the first check never returned")

        if case .alreadyClaimed = second {} else {
            Issue.record("the second check did not stand down: \(second)")
        }
        guard case .ran(let recorded, _, _) = try #require(first.outcome).get() else {
            Issue.record("the first check never ran the clean")
            return
        }
        #expect(gate.startCount == 1, "two overlapping checks cleaned \(gate.startCount) times")
        #expect(recorded.lastRun == now)
        #expect(AutoClean.load(from: configURL).lastRun == now)

        // The claim went with the first check: once the interval has passed again, the next check
        // cleans normally.
        var laterRuns = 0
        let later = try AutoClean.runIfDue(configURL: configURL, now: now.addingTimeInterval(3_600),
                                           rules: { [] },
                                           clean: { _, _ in
                                               laterRuns += 1
                                               return (CleanReport(schemaVersion: 1, dryRun: false, items: []), [])
                                           })
        if case .ran = later {} else { Issue.record("the claim was never released: \(later)") }
        #expect(laterRuns == 1)
    }

    /// `--now` takes the same claim as the schedule: a manual run and a scheduled check never
    /// clean at the same time, even when the schedule itself would not be due.
    @Test func manualRunTakesTheSameClaimAsTheSchedule() async throws {
        let t = try TempDir()
        let configURL = t.url.appending(path: "autoclean.json")
        try AutoClean.save(AutoCleanConfig(), to: configURL)   // disabled: the schedule is not due
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let gate = Gate()
        let first = Attempt(configURL: configURL, now: now, regardlessOfSchedule: true, gate: gate)
        first.start()
        try #require(await waitForSignal(gate.started), "the manual check never reached its clean")

        let second = try AutoClean.runIfDue(configURL: configURL, now: now, regardlessOfSchedule: true,
                                            rules: { [] }, clean: { _, _ in gate.run() })
        gate.release()
        try #require(await waitForSignal(first.finished), "the manual check never returned")

        if case .alreadyClaimed = second {} else {
            Issue.record("the second manual check did not stand down: \(second)")
        }
        #expect(gate.startCount == 1)
    }

    /// A lock file that cannot be created (a folder with no write permission) is not permission to
    /// clean: the check throws and runs nothing.
    @Test func anUnusableLockFileRunsNoClean() throws {
        let t = try TempDir()
        let folder = t.url.appending(path: "read-only")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configURL = folder.appending(path: "autoclean.json")
        var config = AutoCleanConfig()
        config.enabled = true
        try AutoClean.save(config, to: configURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        let counter = Gate()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(throws: AutoCleanLockError.self) {
            _ = try AutoClean.runIfDue(configURL: configURL, now: now, rules: { [] },
                                       clean: { _, _ in counter.run() })
        }
        #expect(counter.startCount == 0, "the clean ran without the claim")
        #expect(AutoClean.load(from: configURL).lastRun == nil)
    }
}
