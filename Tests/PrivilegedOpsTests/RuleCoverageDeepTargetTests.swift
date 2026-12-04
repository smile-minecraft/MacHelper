import Darwin
import Foundation
import Testing
@testable import PrivilegedOps

/// The two root-only system databases the cleaning comparison added: macOS's unified diagnostic log
/// and the power log. Both are live databases, so the interesting assertions are about what the
/// target refuses to touch — the structure of the database, the file macOS is writing right now and
/// anything younger than the age limit.
///
/// Every test runs against the real target's matchers on a scratch folder, never on the paths the
/// target names, so nothing here reads or removes anything on the machine.
@Suite struct RuleCoverageDeepTargetTests {
    /// A scratch folder whose files can be back-dated.
    private struct Scratch {
        let root: String

        init() throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "ruledeep-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            root = url.resolvingSymlinksInPath().path
        }

        @discardableResult
        func file(_ rel: String, ageDays: Double) throws -> String {
            let path = root + "/" + rel
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(repeating: 0x42, count: 4096).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ageDays * 86_400)], ofItemAtPath: path)
            return path
        }

        func dir(_ rel: String) throws {
            try FileManager.default.createDirectory(atPath: root + "/" + rel, withIntermediateDirectories: true)
        }

        func exists(_ rel: String) -> Bool {
            var st = stat()
            return lstat(root + "/" + rel, &st) == 0
        }

        func remove() { try? FileManager.default.removeItem(atPath: root) }
    }

    /// The shipped target with its root moved to the scratch folder: same id, same age limit, same
    /// depth limit, same name test and same skip list. Only the folder differs.
    private func rebased(_ id: String, on scratch: Scratch) throws -> SystemCleanupTarget {
        let real = try #require(SystemCleanup.deepTargets.first { $0.id == id }, "\(id) is not in the allowlist")
        return SystemCleanupTarget(id: real.id, root: scratch.root, maxDepth: real.maxDepth, minimumAge: real.minimumAge,
                                   requiresAuthorization: real.requiresAuthorization,
                                   skipsTopLevel: real.skipsTopLevel, matches: real.matches)
    }

    static let oldDays: Double = 10

    // MARK: Diagnostic log database

    @Test func diagnosticTargetOffersOnlyOldRecordFiles() throws {
        let s = try Scratch()
        defer { s.remove() }
        // Records macOS rotated a while ago, and one it is still writing.
        try s.file("Persist/000000000000a31f.tracev3", ageDays: Self.oldDays)
        try s.file("Special/0000000000008d05.tracev3", ageDays: Self.oldDays)
        try s.file("Signpost/0000000000002c01.tracev3", ageDays: Self.oldDays)
        // A timeline record next to them: never a candidate, however old it is.
        try s.file("timesync/000000000000000d.timesync", ageDays: Self.oldDays)
        try s.file("Persist/000000000000a3ff.tracev3", ageDays: 0)
        // The database's structure, and names that only resemble a record file.
        try s.file("version.plist", ageDays: Self.oldDays)
        try s.file("roles.plist", ageDays: Self.oldDays)
        try s.file("logd.0.log", ageDays: Self.oldDays)
        try s.file("logdata.statistics.0.txt", ageDays: Self.oldDays)
        try s.dir("shared")
        try s.dir("uuidtext")
        try s.dir("logd")
        try s.file("shared/preferences.plist", ageDays: Self.oldDays)
        try s.file("uuidtext/0000", ageDays: Self.oldDays)

        let result = SystemCleanup.process(try rebased("deep.diagnostic-log-db", on: s), dryRun: true)
        #expect(result.unavailable == nil)
        #expect(result.failures.isEmpty)
        #expect(result.files.map { $0.path.replacingOccurrences(of: s.root, with: "") }.sorted() == [
            "/Persist/000000000000a31f.tracev3",
            "/Signpost/0000000000002c01.tracev3",
            "/Special/0000000000008d05.tracev3",
        ], "offered \(result.files.map(\.path))")
        // The folder itself, the structure folders and their files are never candidates.
        for name in ["", "/Persist", "/shared", "/uuidtext", "/logd"] {
            #expect(!result.files.contains { $0.path == s.root + name }, "\(s.root + name) must not be a candidate")
        }
    }

    @Test func diagnosticTargetDeletesRecordsAndKeepsTheDatabase() throws {
        let s = try Scratch()
        defer { s.remove() }
        try s.file("Persist/0000000000old1.tracev3", ageDays: Self.oldDays)
        try s.file("timesync/000000000000000d.timesync", ageDays: Self.oldDays)
        try s.file("Persist/0000000000new1.tracev3", ageDays: 0)
        try s.file("version.plist", ageDays: Self.oldDays)
        try s.file("roles.plist", ageDays: Self.oldDays)
        try s.dir("shared")
        try s.dir("uuidtext")
        try s.file("shared/preferences.plist", ageDays: Self.oldDays)
        try s.file("uuidtext/0000", ageDays: Self.oldDays)

        let result = SystemCleanup.process(try rebased("deep.diagnostic-log-db", on: s), dryRun: false, now: Date())
        #expect(result.count == 1)
        #expect(result.failures.isEmpty)
        #expect(!s.exists("Persist/0000000000old1.tracev3"))
        // The timeline records stay: without them the records macOS still writes lose their place.
        #expect(s.exists("timesync/000000000000000d.timesync"))
        // Everything macOS reads the database through is still there, including the folders.
        for kept in ["Persist/0000000000new1.tracev3", "version.plist", "roles.plist", "shared/preferences.plist",
                     "uuidtext/0000"] {
            #expect(s.exists(kept), "\(kept) must survive")
        }
        #expect(s.exists(""))
    }

    // MARK: Power log

    @Test func powerLogTargetOffersOnlyOldArchives() throws {
        let s = try Scratch()
        defer { s.remove() }
        try s.file("Library/BatteryLife/Archives/powerlog_2026-11-29_D65E1377.PLSQL.gz", ageDays: Self.oldDays)
        try s.file("Library/BatteryLife/Archives/powerlog_2025-01-01_AAAAAAAA.PLSQL", ageDays: Self.oldDays)
        try s.file("Library/BatteryLife/Archives/powerlog_2026-12-03_BBBBBBBB.PLSQL.gz", ageDays: 0)
        // The live database is never a candidate, however old its modification date looks.
        try s.file("Library/BatteryLife/CurrentPowerlog.PLSQL", ageDays: 400)
        try s.file("Library/BatteryLife/CurrentPowerlog.PLSQL-wal", ageDays: 400)
        try s.file("Library/BatteryLife/CurrentPowerlog.PLSQL-shm", ageDays: 400)
        try s.dir("Library/PerfPowerTelemetry")

        let result = SystemCleanup.process(try rebased("deep.powerlog", on: s), dryRun: true)
        #expect(result.unavailable == nil)
        #expect(result.files.map { $0.path.replacingOccurrences(of: s.root, with: "") }.sorted() == [
            "/Library/BatteryLife/Archives/powerlog_2025-01-01_AAAAAAAA.PLSQL",
            "/Library/BatteryLife/Archives/powerlog_2026-11-29_D65E1377.PLSQL.gz",
        ], "offered \(result.files.map(\.path))")
        #expect(!result.files.contains { $0.path == s.root || $0.path.hasSuffix("CurrentPowerlog.PLSQL") })
    }

    @Test func powerLogTargetDeletesArchivesAndKeepsTheLiveDatabase() throws {
        let s = try Scratch()
        defer { s.remove() }
        try s.file("Library/BatteryLife/Archives/powerlog_2026-11-29_D65E1377.PLSQL.gz", ageDays: Self.oldDays)
        try s.file("Library/BatteryLife/Archives/powerlog_2026-12-03_BBBBBBBB.PLSQL.gz", ageDays: 0)
        try s.file("Library/BatteryLife/CurrentPowerlog.PLSQL", ageDays: 400)

        let result = SystemCleanup.process(try rebased("deep.powerlog", on: s), dryRun: false, now: Date())
        #expect(result.count == 1)
        #expect(result.failures.isEmpty)
        #expect(!s.exists("Library/BatteryLife/Archives/powerlog_2026-11-29_D65E1377.PLSQL.gz"))
        #expect(s.exists("Library/BatteryLife/Archives/powerlog_2026-12-03_BBBBBBBB.PLSQL.gz"))
        #expect(s.exists("Library/BatteryLife/CurrentPowerlog.PLSQL"))
    }

    // MARK: Name tests

    @Test func onlyTraceRecordsAreCandidates() throws {
        // A record file the database can live without is a `.tracev3`. The `…timesync` files carry the
        // timeline those records are read through, so they are part of the structure and never go.
        #expect(SystemCleanup.isDiagnosticRecordName("000000000000a31f.tracev3"))
        #expect(!SystemCleanup.isDiagnosticRecordName("000000000000000d.timesync"))
        #expect(!SystemCleanup.isDiagnosticRecordName("000000000000000d.timesync.0"))
        #expect(!SystemCleanup.isDiagnosticRecordName("version.plist"))
        #expect(!SystemCleanup.isDiagnosticRecordName("logd.0.log"))
    }

    @Test func theLivePowerLogIsRecognisedInAnyCase() throws {
        // The file macOS writes right now is `CurrentPowerlog.PLSQL`. A case variant would be the same
        // file on a case-insensitive volume, so the live-database check cannot care about case either.
        for live in ["CurrentPowerlog.PLSQL", "currentpowerlog.PLSQL", "CURRENTPOWERLOG.PLSQL",
                     "CurrentPowerlog.PLSQL.gz", "currentpowerlog.PLSQL-wal"] {
            #expect(!SystemCleanup.isArchivedPowerLogName(live), "\(live) must be kept")
        }
        for archive in ["powerlog_2026-11-29_D65E1377.PLSQL.gz", "powerlog_2025-01-01_AAAAAAAA.PLSQL"] {
            #expect(SystemCleanup.isArchivedPowerLogName(archive), "\(archive) is an archive")
        }
    }

    // MARK: Boundaries

    @Test func newTargetsAreBoundedLikeTheRestOfDeepClean() throws {
        for id in ["deep.diagnostic-log-db", "deep.powerlog"] {
            let target = try #require(SystemCleanup.deepTargets.first { $0.id == id })
            #expect(target.requiresAuthorization, "\(id) needs an administrator password")
            #expect(target.minimumAge >= SystemCleanup.deepMinimumAge, "\(id) must keep at least 7 days")
            #expect(target.minimumAge >= 7 * 86_400, "\(id) may not delete anything from the last week")
            #expect((1...6).contains(target.maxDepth), "\(id): \(target.maxDepth)")
            #expect(target.root.hasPrefix("/") && !target.root.hasSuffix("/"))
        }
    }

    @Test func aRootWithTraversalIsRefused() throws {
        let s = try Scratch()
        defer { s.remove() }
        for bad in [s.root + "/../escapes", "relative/path", "./escapes"] {
            let target = SystemCleanupTarget(id: "test.traversal", root: bad, maxDepth: 2,
                                             minimumAge: 7 * 86_400, requiresAuthorization: true,
                                             matches: SystemCleanup.anyFile)
            let result = SystemCleanup.process(target, dryRun: true)
            #expect(result.unavailable == "invalid root", "\(bad)")
            #expect(result.count == 0 && result.files.isEmpty)
        }
        // A folder that does not exist is reported, never guessed at.
        let missing = SystemCleanupTarget(id: "test.missing", root: s.root + "/nothing-here", maxDepth: 2,
                                          minimumAge: 7 * 86_400, requiresAuthorization: true,
                                          matches: SystemCleanup.anyFile)
        let absent = SystemCleanup.process(missing, dryRun: true)
        #expect(absent.unavailable != nil && absent.count == 0)
        // ... and the new targets are still named by id only, never by path.
        for bad in ["/private/var/db/diagnostics", "/private/var/db/powerlog", "../deep.powerlog",
                    "DEEP.POWERLOG", "deep.powerlog ", ""] {
            #expect(throws: SystemCleanupError.self, "\(bad)") { try SystemCleanup.resolve([bad]) }
        }
    }

    @Test func theLiveDatabasesAreNotInTheLeftoverAreas() throws {
        // The Helper's other entry point for system folders must not reach the two databases either:
        // leftovers are limited to the fixed areas, and those folders are not any of them.
        for path in ["/private/var/db/diagnostics/Persist", "/private/var/db/powerlog/Library"] {
            #expect(throws: SystemLeftovers.ValidationError.self, "\(path)") { try SystemLeftovers.validate(path) }
        }
    }
}
