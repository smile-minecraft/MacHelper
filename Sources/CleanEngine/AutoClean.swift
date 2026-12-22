import Darwin
import Foundation

/// Scheduled low-risk cleaning. The app edits this config and registers a LaunchAgent that runs
/// `machelper autoclean --run-if-due` every 30 minutes; the CLI decides whether a run is due and records the result.
public struct AutoCleanConfig: Codable, Sendable, Equatable {
    public enum Frequency: String, Codable, Sendable, CaseIterable {
        case every30Minutes = "every-30-minutes"
        case hourly = "hourly"
        case every3Hours = "every-3-hours"
        case daily, weekly

        /// Slightly less than the nominal period, so a scheduled check never drifts a whole period.
        public var interval: TimeInterval {
            switch self {
            case .every30Minutes: 30 * 60 - 60
            case .hourly: 3600 - 60
            case .every3Hours: 3 * 3600 - 180
            case .daily: 23 * 3600
            case .weekly: 7 * 86_400 - 3600
            }
        }
    }

    public var enabled = false
    public var frequency: Frequency = .weekly
    /// Delete permanently instead of moving to the Trash. Off by default. Kept for older config
    /// files; since low-risk rules delete by default it only matters for rules that say "trash".
    public var permanent = false
    /// Move everything to the Trash instead of following each rule's action. Optional so config
    /// files written before it existed still decode; nil means off.
    public var trashInstead: Bool?
    /// Maintenance task ids to run with each clean, from `AutoClean.maintenanceTaskIDs`. Optional so
    /// older config files still decode; nil means all of them.
    public var maintenanceTasks: [String]?
    /// Remove expired files from this user's temporary folder after each clean. Optional so
    /// older config files still decode; nil means off. The sweep's retention does not depend
    /// on the schedule frequency, and its removal action follows the same setting matrix
    /// as the low-risk rules (see `ExpiredTempClean.defaultOptions`).
    public var tempClean: Bool?
    public var lastRun: Date?
    public var lastTrashedBytes: UInt64 = 0
    public var lastFreedBytes: UInt64 = 0
    public var lastItemCount = 0
    public var lastError: String?
    /// Maintenance tasks from the last run. Optional for older config files.
    public var lastTasks: [TaskOutcome]?

    public init() {}

    /// The maintenance tasks this config runs, in catalog order, limited to the allowlist.
    public var enabledMaintenanceTasks: [String] {
        let chosen = Set(maintenanceTasks ?? AutoClean.maintenanceTaskIDs)
        return AutoClean.maintenanceTaskIDs.filter(chosen.contains)
    }

    public func isDue(now: Date = Date()) -> Bool {
        guard enabled else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= frequency.interval
    }

    public var nextRun: Date? {
        guard enabled else { return nil }
        return (lastRun ?? Date()).addingTimeInterval(lastRun == nil ? 0 : frequency.interval)
    }
}

public enum AutoClean {
    public static let configURL = MacHelperPaths.supportDirectory.appending(path: "autoclean.json")
    /// The only risk level scheduled cleaning ever touches.
    public static let maxRisk: RiskLevel = .low

    public static func load(from url: URL = configURL) -> AutoCleanConfig {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let c = try? decoder.decode(AutoCleanConfig.self, from: data) else {
            return AutoCleanConfig()
        }
        return c
    }

    public static func save(_ config: AutoCleanConfig, to url: URL = configURL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(config).write(to: url, options: .atomic)
    }

    /// Where the clean claim lives: beside the config file, so a config moved somewhere else (a
    /// test's temporary folder) carries its lock with it and the real one is never touched.
    public static func lockURL(for configURL: URL = AutoClean.configURL) -> URL {
        URL(fileURLWithPath: configURL.path + ".lock")
    }

    /// Maintenance tasks scheduled cleaning may run: low risk, user level, safe to repeat, and
    /// nothing lost that the system doesn't rebuild. Anything else needs a person to choose it.
    public static let maintenanceTaskIDs = ["quicklook.reset", "simulators.unavailable"]

    /// The tasks a run would execute: enabled in the config, in the catalog, still user-level and
    /// low risk (re-checked here so a catalog change can't widen what runs unattended).
    public static func maintenanceTasks(for config: AutoCleanConfig, catalog: [MaintenanceTask] = MaintenanceCatalog.all) -> [MaintenanceTask] {
        config.enabledMaintenanceTasks.compactMap { id in
            catalog.first { $0.id == id && !$0.requiresRoot && $0.risk <= maxRisk }
        }
    }

    /// Runs one scheduled clean: low-risk rules, default selection, running apps skipped; then
    /// the enabled maintenance tasks; then, when enabled in the config, the sweep of expired
    /// temporary files. The sweep's removals land in the same report, following the same
    /// setting matrix as the low-risk rules (permanent wins, then trashInstead): with the
    /// Trash setting off, surviving entries are deleted permanently and free space; with it
    /// on, they move to the Trash (recoverable, taking space only until the Trash is emptied).
    /// Its pass/fail and summary ride in the tasks list. Tasks not available on this Mac are
    /// skipped, not failed.
    public static func run(config: AutoCleanConfig, rules: [CleanRule],
                           runTask: (MaintenanceTask) -> TaskOutcome = { MaintenanceRunner().run($0, dryRun: false, command: "autoclean") },
                           tempClean: (AutoCleanConfig) -> ExpiredTempClean.ExpiredTempCleanResult = { config in
                               ExpiredTempClean.run(options: ExpiredTempClean.defaultOptions(for: config))
                           })
        -> (CleanPlan, CleanReport, [TaskOutcome]) {
        let eligible = rules.filter { $0.risk <= maxRisk && $0.selectedByDefault }
        let plan = CleanScanner(rules: eligible).scan()
        let report = CleanExecutor(safety: .forCleaning(), permanent: config.permanent, alwaysTrash: config.trashInstead == true)
            .execute(plan.removalItems, dryRun: false, command: "autoclean")

        var items = report.items
        var outcomes = runMaintenance(config: config, runTask: runTask)
        if config.tempClean == true {
            let sweep = tempClean(config)
            items += sweep.items
            outcomes.append(TaskOutcome(id: ExpiredTempClean.taskID, ok: sweep.isSuccess, dryRun: false, output: sweep.summary))
        }
        return (plan, CleanReport(schemaVersion: report.schemaVersion, dryRun: false, items: items), outcomes)
    }

    /// What one guarded scheduled-clean attempt did.
    public enum GuardedRun {
        /// Another process held the claim: nothing was read, cleaned or recorded.
        case alreadyClaimed
        /// The config is disabled, or its interval has not passed: nothing ran.
        case notDue(AutoCleanConfig)
        /// The clean ran under the claim and its result was written to the config file.
        case ran(config: AutoCleanConfig, report: CleanReport, tasks: [TaskOutcome])
    }

    /// Runs the scheduled clean at most once across processes.
    ///
    /// The claim (an exclusive, non-blocking `flock` on `lockURL(for:)`) is held across the whole
    /// decision: the config is read only after the claim is taken, the run happens under it, and
    /// the result is written back before it is released. A check that judged `isDue` on a config
    /// read before the lock would be looking at the snapshot the process now holding the lock is
    /// about to replace, which is how two checks both used to see `isDue` true.
    ///
    /// Throws when the claim cannot be taken for a reason other than another holder (an unwritable
    /// or missing folder): a clean that cannot be claimed must not run either.
    ///
    /// `rules` and `clean` are parameters so a test can drive the whole sequence against a
    /// temporary folder without scanning the real home. `regardlessOfSchedule` is `--now`: it still
    /// takes the claim, so a person cleaning by hand cannot collide with the background agent.
    public static func runIfDue(configURL: URL = AutoClean.configURL,
                                now: Date = Date(),
                                regardlessOfSchedule: Bool = false,
                                rules: () throws -> [CleanRule] = { try RuleSet.load() },
                                clean: (AutoCleanConfig, [CleanRule]) -> (CleanReport, [TaskOutcome]) = { config, rules in
                                    let (_, report, tasks) = AutoClean.run(config: config, rules: rules)
                                    return (report, tasks)
                                }) throws -> GuardedRun {
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        guard let claim = try AutoCleanClaim.acquire(at: lockURL(for: configURL)) else { return .alreadyClaimed }
        defer { claim.release() }
        let config = load(from: configURL)
        guard regardlessOfSchedule || config.isDue(now: now) else { return .notDue(config) }
        let loadedRules = try rules()
        let (report, tasks) = clean(config, loadedRules)
        // Another process (the app) may have edited the schedule while the clean ran.
        // Re-read the file and only overwrite the run-result fields, so those edits survive.
        var fresh = load(from: configURL)
        record(report, tasks: tasks, into: &fresh, at: now)
        try save(fresh, to: configURL)
        return .ran(config: fresh, report: report, tasks: tasks)
    }

    public static func runMaintenance(config: AutoCleanConfig, catalog: [MaintenanceTask] = MaintenanceCatalog.all,
                                      isAvailable: (MaintenanceTask) -> Bool = { $0.isAvailable },
                                      runTask: (MaintenanceTask) -> TaskOutcome) -> [TaskOutcome] {
        maintenanceTasks(for: config, catalog: catalog).filter(isAvailable).map(runTask)
    }

    /// Records a finished run into the config.
    public static func record(_ report: CleanReport, tasks: [TaskOutcome] = [], into config: inout AutoCleanConfig, at date: Date = Date()) {
        config.lastRun = date
        config.lastTrashedBytes = report.trashedBytes
        config.lastFreedBytes = report.freedBytes
        config.lastItemCount = report.items.filter { $0.result == .trashed || $0.result == .deleted }.count
        config.lastTasks = tasks
        var errors: [String] = []
        if !report.failures.isEmpty {
            errors.append(String(localized: "\(report.failures.count) items not processed: \(report.failures.first?.message ?? "")", bundle: .module))
        }
        let failedTasks = tasks.filter { !$0.ok }
        if !failedTasks.isEmpty {
            errors.append(String(localized: "Scheduled task failed: \(failedTasks.map(\.id).joined(separator: ", "))", bundle: .module))
        }
        config.lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}

/// Failures from the scheduled clean's cross-process claim.
public enum AutoCleanLockError: Error, LocalizedError, Equatable {
    /// The lock file could not be opened or locked, so the clean cannot be claimed.
    case lockUnavailable(path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .lockUnavailable(let path, let code):
            "Couldn’t claim \(path) for auto clean (errno \(code)). Nothing was cleaned; check that its folder is writable."
        }
    }
}

/// A held claim on the scheduled clean: an exclusive `flock` on a lock file beside the auto-clean
/// config, taken without waiting.
///
/// The claim is how two `machelper autoclean` processes — the background agent's `--run-if-due`
/// check and a person's `--now` — agree that only one clean runs at a time. A caller that cannot
/// take the claim runs nothing this round and says so instead of queueing behind the holder. The
/// kernel drops the lock if the holder dies, so a crashed clean cannot wedge the schedule, and the
/// descriptor is opened `O_CLOEXEC` so a subprocess the clean spawns never inherits the lock and
/// keeps it held past the clean that owns it.
public final class AutoCleanClaim: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    /// Takes the claim, or returns nil when another process already holds it.
    ///
    /// Throws when the lock file cannot be opened or locked for any other reason (a read-only
    /// folder, a path that is not a file): the caller must then not clean. A claim that cannot be
    /// taken is never permission to run.
    public static func acquire(at url: URL) throws -> AutoCleanClaim? {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw AutoCleanLockError.lockUnavailable(path: url.path, code: errno)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK || code == EAGAIN { return nil }
            throw AutoCleanLockError.lockUnavailable(path: url.path, code: code)
        }
        return AutoCleanClaim(descriptor: descriptor)
    }

    /// Drops the claim. Safe to call more than once. The lock file itself stays: unlinking it
    /// would let a third process create a fresh file and lock that beside the one still held.
    public func release() {
        lock.lock()
        let descriptor = self.descriptor
        self.descriptor = -1
        lock.unlock()
        guard descriptor >= 0 else { return }
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }

    deinit { release() }
}
