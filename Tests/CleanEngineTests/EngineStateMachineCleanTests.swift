import Foundation
import Testing
@testable import CleanEngine

/// Property checks for clean execution, the auto-clean schedule, the operations log, expired temp
/// names, maintenance selection and volume-trash roots. Helpers stay inside this file.
@Suite struct EngineStateMachineCleanTests {
    @Test func executorRefusesProtectedPathsAndConvergesAfterFailure() throws {
        let failure = try EngineStateMachineCleanProbe.executorSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func scheduleBecomesDueOnlyAfterItsInterval() {
        let failure = EngineStateMachineCleanProbe.scheduleSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func aRecordedRunEndsTheDueWindow() throws {
        // Two checks of one due config, one after the other: the first cleans and records the run,
        // and the second finds the interval unpassed and cleans nothing. Checks that overlap in
        // time are covered by `AutoCleanClaimTests`, which holds one inside a clean while the
        // other arrives.
        let t = try TempDir()
        let configURL = t.url.appending(path: "autoclean.json")
        var config = AutoCleanConfig()
        config.enabled = true
        config.frequency = .hourly
        try AutoClean.save(config, to: configURL)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        var runs = 0
        let clean: (AutoCleanConfig, [CleanRule]) -> (CleanReport, [TaskOutcome]) = { _, _ in
            runs += 1
            return (CleanReport(schemaVersion: 1, dryRun: false, items: []), [])
        }
        let rules: () throws -> [CleanRule] = { [] }

        guard case .ran(let recorded, _, _) = try AutoClean.runIfDue(configURL: configURL, now: now, rules: rules, clean: clean) else {
            Issue.record("the first due check should have cleaned")
            return
        }
        #expect(runs == 1)
        #expect(recorded.lastRun == now)

        let second = try AutoClean.runIfDue(configURL: configURL, now: now.addingTimeInterval(60), rules: rules, clean: clean)
        if case .notDue = second {} else {
            Issue.record("the second check inside the interval should not have cleaned")
        }
        #expect(runs == 1, "one clean for two checks of the same due window")
    }

    @Test func protectedTempNamesIgnoreCase() {
        let failure = EngineStateMachineCleanProbe.protectedNames()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func maintenanceSelectionStaysInsideTheUnattendedAllowlist() {
        let failure = EngineStateMachineCleanProbe.maintenanceSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func volumeTrashCannotEscapeItsFolder() throws {
        let failure = try EngineStateMachineCleanProbe.volumeTrashSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func historyTotalsMatchTheLoggedRemovals() {
        let failure = EngineStateMachineCleanProbe.historySequences()
        #expect(failure == nil, "\(failure ?? "")")
    }
}

private enum EngineStateMachineCleanProbe {
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    final class SelectiveRemoval: @unchecked Sendable {
        var failPaths: Set<String> = []
        private let lock = NSLock()
        private var trashCalls: [String] = []
        private var deleteCalls: [String] = []

        var backend: RemovalBackend {
            .custom(
                trash: { url in try self.perform(trash: true, url) },
                delete: { url in try self.perform(trash: false, url) }
            )
        }

        func trashed() -> [String] { lock.lock(); defer { lock.unlock() }; return trashCalls }
        func deleted() -> [String] { lock.lock(); defer { lock.unlock() }; return deleteCalls }

        private func perform(trash: Bool, _ url: URL) throws {
            lock.lock()
            let fail = failPaths.contains(url.path)
            if !fail {
                if trash { trashCalls.append(url.path) } else { deleteCalls.append(url.path) }
            }
            lock.unlock()
            if fail { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.removeItem(at: url)
        }
    }

    static func iterations() -> Int {
        if let raw = ProcessInfo.processInfo.environment["ENGINE_STATE_MACHINE_ITERATIONS"], let n = Int(raw), n > 0 {
            return min(n, 40)
        }
        return 8
    }

    static func executorSequences() throws -> String? {
        for index in 0..<iterations() {
            let seed = 0xC1EA_0001 &+ UInt64(index)
            if let failure = try oneExecutor(seed: seed) {
                return failure
            }
        }
        return nil
    }

    static func oneExecutor(seed: UInt64) throws -> String? {
        var rng = SplitMix(state: seed)
        let root = try TempDir()
        let keep = try root.file("keep/safe/leave.bin", bytes: 32)
        let first = try root.file("work/item/one.bin", bytes: 40)
        let second = try root.file("work/item/two.bin", bytes: 48)
        let removal = SelectiveRemoval()
        if Bool.random(using: &rng) { removal.failPaths = [second] }
        let log = OperationLog(url: root.url.appending(path: "operations.jsonl"))
        let safety = PathSafety(protectedPaths: [keep], whitelist: [], allowedRoots: [root.path], minimumDepth: 2)
        let executor = CleanExecutor.injected(
            safety: safety, log: log, removal: removal.backend, running: nothingRunning, permanent: false, alwaysTrash: false)
        let items = [keep, first, second].map {
            RemovalItem(path: $0, source: "engine", bytes: 40, action: .trash)
        }
        let firstReport = executor.execute(items, dryRun: false, command: "clean")
        removal.failPaths = []
        let secondReport = executor.execute(items, dryRun: false, command: "clean")
        if FileManager.default.fileExists(atPath: keep) == false {
            return "seed=\(seed) protected path was removed"
        }
        if removal.trashed().contains(keep) || removal.deleted().contains(keep) {
            return "seed=\(seed) protected path was handed to the removal backend"
        }
        if FileManager.default.fileExists(atPath: first) || FileManager.default.fileExists(atPath: second) {
            return "seed=\(seed) rerun did not converge; events=[fail-second=\(items.count), retry]"
        }
        let logged = log.readAll().entries
        let outcomes = firstReport.items + secondReport.items
        for outcome in outcomes where outcome.result == .trashed || outcome.result == .deleted {
            let match = logged.contains { $0.path == outcome.path && $0.result == outcome.result.rawValue && $0.bytes == outcome.bytes }
            if !match {
                return "seed=\(seed) log missing \(outcome.result.rawValue) \(outcome.path)"
            }
        }
        if logged.contains(where: { $0.path == keep && ($0.result == "trashed" || $0.result == "deleted") }) {
            return "seed=\(seed) log recorded a removal of the protected path"
        }
        return nil
    }

    static func scheduleSequences() -> String? {
        var rng = SplitMix(state: 0x5CED_0001)
        var config = AutoCleanConfig()
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0..<40 {
            switch Int.random(in: 0...3, using: &rng) {
            case 0:
                config.enabled.toggle()
            case 1:
                config.frequency = AutoCleanConfig.Frequency.allCases.randomElement(using: &rng) ?? .weekly
            case 2:
                now = now.addingTimeInterval(Double.random(in: -100...(config.frequency.interval + 10), using: &rng))
            default:
                let report = CleanReport(schemaVersion: 1, dryRun: false, items: [])
                AutoClean.record(report, into: &config, at: now)
            }
            if !config.enabled, config.isDue(now: now) {
                return "seed=schedule step=\(step) disabled config was due"
            }
            if let last = config.lastRun, config.enabled {
                let elapsed = now.timeIntervalSince(last)
                let due = elapsed >= config.frequency.interval
                if config.isDue(now: now) != due {
                    return "seed=schedule step=\(step) elapsed=\(elapsed) interval=\(config.frequency.interval) due=\(config.isDue(now: now))"
                }
                if elapsed == 0, config.isDue(now: now) {
                    return "seed=schedule step=\(step) due on the same instant it was recorded"
                }
            }
            if config.enabled, config.lastRun == nil, !config.isDue(now: now) {
                return "seed=schedule step=\(step) never-run config was not due"
            }
        }
        return nil
    }

    static func protectedNames() -> String? {
        let samples = [
            "TemporaryItems", "temporaryitems", "TEMPORARYITEMS-backup",
            "com.apple.cache", "COM.APPLE.cache", "Com.Apple.foo",
            "com.apple", "com.applex", "notes", "Temporary",
        ]
        var rng = SplitMix(state: 0x7E40_0001)
        var names = samples
        for _ in 0..<12 {
            let base = samples[Int.random(in: 0..<samples.count, using: &rng)]
            names.append(base + "-\(Int.random(in: 0...9, using: &rng))")
        }
        for name in names {
            let folded = name.lowercased()
            let expect = folded == "temporaryitems" || folded.hasPrefix("temporaryitems")
                || folded.hasPrefix("com.apple.")
            if ExpiredTempClean.isProtected(name) != expect {
                return "seed=temp-name name=\(name) protected=\(ExpiredTempClean.isProtected(name)) expected=\(expect)"
            }
        }
        return nil
    }

    static func maintenanceSequences() -> String? {
        var bits = SplitMix(state: 0xA117_0001)
        for index in 0..<16 {
            let evil = MaintenanceTask(
                id: "quicklook.reset", title: "t", description: "d", risk: .high, selectedByDefault: true,
                runner: .helper, requires: [])
            let safe = MaintenanceTask(
                id: "simulators.unavailable", title: "t", description: "d", risk: .low, selectedByDefault: true,
                runner: .user([["/usr/bin/true"]]), requires: [])
            var config = AutoCleanConfig()
            config.maintenanceTasks = Bool.random(using: &bits) ? ["quicklook.reset", "dns.flush"] : nil
            let chosen = AutoClean.maintenanceTasks(for: config, catalog: [evil, safe])
            if chosen.contains(where: { $0.requiresRoot || $0.risk > AutoClean.maxRisk }) {
                return "seed=\(index) unattended selection included a root or high-risk task"
            }
            if chosen.contains(where: { !AutoClean.maintenanceTaskIDs.contains($0.id) }) {
                return "seed=\(index) selection left the allowlist"
            }
            if !chosen.allSatisfy({ $0.id != evil.id }) {
                return "seed=\(index) high-risk quicklook task was selected events=[catalog-swap]"
            }
        }
        return nil
    }

    static func volumeTrashSequences() throws -> String? {
        // A real temp directory sits under /private, which cleaning treats as protected. The trash
        // root has to look like a mounted volume or the check is about the wrong rule.
        let trash = "/Volumes/EngineStateDisk/.Trashes/501"
        let safety = VolumeTrash.safety(trashFolders: [trash], whitelist: [])
        let inside = trash + "/old-download"
        let escaped = trash + "/../501-sibling"
        let system = "/System/Library/Caches/com.example"
        if safety.check(inside) != .allowed {
            return "seed=volume inside trash was \(safety.check(inside))"
        }
        if safety.check(trash) == .allowed {
            return "seed=volume trash folder itself was removable"
        }
        if safety.check(escaped) == .allowed || safety.check(system) == .allowed {
            return "seed=volume escaped or system path was allowed events=[\(escaped), \(system)]"
        }
        return nil
    }

    static func historySequences() -> String? {
        var rng = SplitMix(state: 0x4157_0001)
        for index in 0..<12 {
            var entries: [OperationLog.Entry] = []
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            for item in 0..<8 {
                let result = ["trashed", "deleted", "skipped", "failed"].randomElement(using: &rng) ?? "skipped"
                let bytes = result == "trashed" || result == "deleted" ? UInt64(Int.random(in: 0...500, using: &rng)) : 0
                entries.append(OperationLog.Entry(
                    time: base.addingTimeInterval(Double(item)), command: "clean", path: "/tmp/item-\(item)",
                    source: "engine", bytes: bytes, result: result, message: nil))
            }
            let summary = OperationHistorySummary(entries: entries)
            let trashed = entries.filter { $0.result == "trashed" }.reduce(UInt64(0)) { $0 + $1.bytes }
            let deleted = entries.filter { $0.result == "deleted" }.reduce(UInt64(0)) { $0 + $1.bytes }
            if summary.trashedBytes != trashed || summary.deletedBytes != deleted {
                return "seed=\(index) history bytes diverged from the log"
            }
            if summary.recordCount != entries.count {
                return "seed=\(index) history dropped a record"
            }
        }
        return nil
    }
}
