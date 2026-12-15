import Foundation

public struct ItemOutcome: Codable, Sendable {
    public enum Result: String, Codable, Sendable { case trashed, deleted, wouldTrash, wouldDelete, skipped, failed }
    public let path: String
    public let source: String      // rule id, artifact detector id, …
    public let bytes: UInt64
    public let result: Result
    public let message: String?
}

public struct CleanReport: Codable, Sendable {
    public let schemaVersion: Int
    public let dryRun: Bool
    public let items: [ItemOutcome]

    public init(schemaVersion: Int, dryRun: Bool, items: [ItemOutcome]) {
        self.schemaVersion = schemaVersion
        self.dryRun = dryRun
        self.items = items
    }

    /// Space actually released now (permanent deletions).
    public var freedBytes: UInt64 { items.filter { $0.result == .deleted }.reduce(0) { $0 + $1.bytes } }
    /// Moved to the Trash: released once the Trash is emptied.
    public var trashedBytes: UInt64 { items.filter { $0.result == .trashed }.reduce(0) { $0 + $1.bytes } }
    public var plannedBytes: UInt64 {
        items.filter { $0.result == .wouldTrash || $0.result == .wouldDelete }.reduce(0) { $0 + $1.bytes }
    }
    public var failures: [ItemOutcome] { items.filter { $0.result == .failed } }
}

/// A removal request: what, how, and on whose behalf.
public struct RemovalItem: Sendable {
    public let path: String
    public let source: String
    public let bytes: UInt64
    public let action: CleanAction
    /// Bundle identifiers that must not be running for this item to be removed.
    public let skipIfRunning: [String]
    /// Executable names that must not be running for this item to be removed. Matched against the
    /// first 32 characters of the name, case-insensitively.
    public let skipIfProcessRunning: [String]
    /// The app that owns this item must not be running for it to be removed.
    public let skipIfOwnerRunning: Bool
    /// The rule's age condition, re-checked at removal time: a file modified since the preview
    /// (a resumed session appending to it, for example) is left in place. 0 means no condition.
    public let minAgeDays: Int
    /// Device and inode captured when the item was previewed. Right before removal a fresh
    /// `lstat` must produce the same pair, so a path swapped for a different file (or a symlink)
    /// since the preview is skipped instead of removed. nil when no identity was captured.
    public let expectedDevice: Int32?
    public let expectedInode: UInt64?
    public init(path: String, source: String, bytes: UInt64, action: CleanAction,
                skipIfRunning: [String] = [], skipIfProcessRunning: [String] = [], skipIfOwnerRunning: Bool = false,
                minAgeDays: Int = 0, expectedDevice: Int32? = nil, expectedInode: UInt64? = nil) {
        self.path = path
        self.source = source
        self.bytes = bytes
        self.action = action
        self.skipIfRunning = skipIfRunning
        self.skipIfProcessRunning = skipIfProcessRunning
        self.skipIfOwnerRunning = skipIfOwnerRunning
        self.minAgeDays = minAgeDays
        self.expectedDevice = expectedDevice
        self.expectedInode = expectedInode
    }

    /// Whether this item consults the process tables at all (either guard list is non-empty).
    var hasProcessGuard: Bool { !skipIfRunning.isEmpty || !skipIfProcessRunning.isEmpty }

    /// The identity of the object currently at `path` (device + inode), for TOCTOU checks.
    /// Uses `lstat`, so a symlink's own identity is reported, never its target's.
    static func identity(of path: String) -> (device: Int32, inode: UInt64)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return (device: st.st_dev, inode: UInt64(st.st_ino))
    }
}

/// The two removal operations the executor can perform. Production always uses the system Trash
/// and permanent deletion; tests inject a directory-backed backend so they can exercise the real
/// executor without touching the user's Trash.
enum RemovalBackend: Sendable {
    case system
    case custom(trash: @Sendable (URL) throws -> Void, delete: @Sendable (URL) throws -> Void)

    func trash(_ url: URL) throws {
        switch self {
        case .system: try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .custom(let trash, _): try trash(url)
        }
    }

    func delete(_ url: URL) throws {
        switch self {
        case .system: try FileManager.default.removeItem(at: url)
        case .custom(_, let delete): try delete(url)
        }
    }
}

/// Short-lived memo for the running-app and process tables a batch of removals guards against.
/// A few hundred guarded items used to re-scan the process table (and the workspace app list)
/// once per item. `execute` primes the memo once per batch and every item then reads the same
/// snapshot for up to `ttl` seconds; a caller that runs outside a batch reads a fresh table
/// because the entry is already stale. A lock guards the snapshot so concurrent single-item
/// callers stay safe.
final class RunningTableCache: @unchecked Sendable {
    private struct Snapshot {
        var bundleIDs: Set<String>
        var processNames: Set<String>
        var owners: RunningOwners?
        var fetchedAt: Date
    }

    private let running: RunningApplications
    private let ttl: TimeInterval
    private let lock = NSLock()
    private var snapshot: Snapshot?
    private var hasReadTables = false

    init(running: RunningApplications, ttl: TimeInterval = 1.5) {
        self.running = running
        self.ttl = ttl
    }

    /// The bundle identifiers running now, reusing the batch snapshot while it is fresh.
    func bundleIDs() -> Set<String> {
        locked {
            if let fresh = freshSnapshot() { return fresh.bundleIDs }
            hasReadTables = true
            let ids = running.bundleIDs()
            store(Snapshot(bundleIDs: ids, processNames: snapshot?.processNames ?? [],
                         owners: snapshot?.owners, fetchedAt: Date()))
            return ids
        }
    }

    /// The process names running now, reusing the batch snapshot while it is fresh.
    func processNames() -> Set<String> {
        locked {
            if let fresh = freshSnapshot() { return fresh.processNames }
            hasReadTables = true
            let names = running.processNames()
            store(Snapshot(bundleIDs: snapshot?.bundleIDs ?? [], processNames: names,
                           owners: snapshot?.owners, fetchedAt: Date()))
            return names
        }
    }

    /// Starts a new batch: drops the previous batch's snapshot so the process tables are read
    /// afresh for the batch that is about to run. (A long-lived executor reused across batches
    /// must see an app that started between batches; the memo only shares within one batch.)
    func beginBatch() {
        locked {
            snapshot = nil
            hasReadTables = false
        }
    }

    /// Reads the owner list once for a whole batch; items that ask for the owner guard share it.
    func prime(owners: Bool) {
        locked {
            let ownerList = owners ? running.runningOwners() : nil
            store(Snapshot(bundleIDs: snapshot?.bundleIDs ?? [], processNames: snapshot?.processNames ?? [],
                           owners: ownerList, fetchedAt: Date()))
        }
    }

    /// Whether this batch has already read the process tables once. Used to decide if a later
    /// item may reuse the snapshot or must refresh (the batch-length rule in `CleanExecutor`).
    func hasReadProcessTables() -> Bool {
        locked { hasReadTables }
    }

    /// Records that the tables were read at `date` by the current batch, so the TTL window is
    /// measured from the actual read and later items in a large batch may reuse the snapshot.
    func markTablesRead(at date: Date) {
        locked {
            hasReadTables = true
            if var current = snapshot {
                current.fetchedAt = date
                snapshot = current
            }
        }
    }

    /// The owner list primed for this batch, or nil when the batch asked for no owner guard.
    func primedOwners() -> RunningOwners? {
        locked { snapshot?.owners }
    }

    private func freshSnapshot() -> Snapshot? {
        guard let snapshot, Date().timeIntervalSince(snapshot.fetchedAt) < ttl else { return nil }
        return snapshot
    }

    private func store(_ value: Snapshot) { snapshot = value }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

public struct CleanExecutor: Sendable {
    public let safety: PathSafety
    public let log: OperationLog
    /// Override: delete permanently instead of moving to the Trash.
    public let permanent: Bool
    /// Override: move everything to the Trash, even items whose rule deletes them. Items already in
    /// the Trash (emptying it) are still deleted. Ignored when `permanent` is set.
    public let alwaysTrash: Bool

    let removal: RemovalBackend
    /// Where the per-item guard reads "is it running?" from. The process and bundle identifier
    /// tables are re-read for every item by default; the app list behind the owner guard is read
    /// once per batch (`RunningApplications.runningOwners` costs a workspace scan per call).
    let running: RunningApplications
    /// Short-lived memo for the process tables, filled once per batch (see `execute`).
    let runningCache: RunningTableCache
    /// How long a batch may reuse one process-table read. Long enough that a hundred-item batch
    /// does not re-scan the process table per item; short enough that an app starting mid-batch
    /// is still noticed promptly.
    var runningTableTTL: TimeInterval = 1.5
    /// Batches larger than this may reuse one process-table read across items; short batches
    /// always re-read, so a guard that appeared after the scan (or between two batches on the
    /// same executor) is observed on the very next item.
    var maxItemsPerProcessSnapshot: Int = 4
    /// The home folder owner detection compares an item's path against.
    let home: String

    public init(safety: PathSafety, log: OperationLog = .shared, permanent: Bool = false, alwaysTrash: Bool = false,
                home: String = MacHelperPaths.home.path) {
        self.init(safety: safety, log: log, permanent: permanent, alwaysTrash: alwaysTrash, removal: .system,
                  running: .system, home: home)
    }

    /// Test-only entry point. `removal`, `log` and `running` have no defaults, so a test that omits
    /// one fails to compile instead of silently using the system Trash, the shared operations log
    /// or this machine's process table.
    static func injected(safety: PathSafety, log: OperationLog, removal: RemovalBackend,
                         running: RunningApplications, home: String = MacHelperPaths.home.path,
                         permanent: Bool = false, alwaysTrash: Bool = false) -> CleanExecutor {
        CleanExecutor(safety: safety, log: log, permanent: permanent, alwaysTrash: alwaysTrash, removal: removal,
                      running: running, home: home)
    }

    private init(safety: PathSafety, log: OperationLog, permanent: Bool, alwaysTrash: Bool,
                 removal: RemovalBackend, running: RunningApplications, home: String) {
        self.safety = safety
        self.log = log
        self.permanent = permanent
        self.alwaysTrash = alwaysTrash
        self.removal = removal
        self.running = running
        self.runningCache = RunningTableCache(running: running)
        self.home = home
    }

    static let trashDirectory = MacHelperPaths.home.appending(path: ".Trash").path

    func action(for item: RemovalItem) -> CleanAction {
        if permanent { return .delete }
        if alwaysTrash, !(item.path == Self.trashDirectory || item.path.hasPrefix(Self.trashDirectory + "/")) { return .trash }
        return item.action
    }

    /// Re-checks right before removal, so an agent that started after the scan stops the removal.
    /// Every guard the item asks for gets its turn: a name that is not running says nothing about the
    /// next guard. Unguarded items (uninstall leftovers, the Trash…) skip the queries entirely.
    ///
    /// `owners` is the app list the caller read for this batch; nil reads it now, for the single-item
    /// callers that are not running a batch.
    private func busyMarker(for item: RemovalItem, owners: RunningOwners?, cacheTables: Bool = true) -> String? {
        if !item.skipIfRunning.isEmpty {
            let runningIDs = cacheTables ? runningCache.bundleIDs() : running.bundleIDs()
            if let app = item.skipIfRunning.first(where: runningIDs.contains) { return app }
        }
        if !item.skipIfProcessRunning.isEmpty {
            let namesSource = cacheTables ? runningCache.processNames() : running.processNames()
            let runningNames = Set(namesSource.map { $0.lowercased() })
            if let process = item.skipIfProcessRunning.first(where: {
                runningNames.contains(String($0.prefix(CleanScanner.processNameLength)).lowercased())
            }) { return process }
        }
        if item.skipIfOwnerRunning,
           let app = (owners ?? runningCache.primedOwners() ?? running.runningOwners()).owner(of: PathSafety.normalize(item.path),
                                                               home: PathSafety.normalize(home)) {
            return app.displayName
        }
        return nil
    }

    public func execute(_ items: [RemovalItem], dryRun: Bool, command: String) -> CleanReport {
        // One read per batch: the app list costs a workspace scan, and a batch of guarded items would
        // pay for it once per item. A batch that asks for no owner guard never pays for it at all.
        // The process tables get the same treatment through `runningCache`, primed fresh here and
        // shared (within its TTL) by every item of this batch only.
        runningCache.beginBatch()
        runningCache.prime(owners: items.contains { $0.skipIfOwnerRunning })
        let owners = runningCache.primedOwners()
        // Sharing rule: the first item of a batch reads the tables fresh (it always observes the
        // process state as of this batch); each NEXT item reuses that read only while it is still
        // inside the TTL and only for a short batch. Once the batch passes either bound, the next
        // item reads fresh again (long batches still notice a mid-batch start, and a hundred-item
        // batch still does not re-scan the table for every single item).
        var outcomes: [ItemOutcome] = []
        outcomes.reserveCapacity(items.count)
        // The memo is shared only within a large batch: a short batch always reads the tables
        // fresh for every item (the guard must observe an app that started after the scan), while
        // a large batch reuses one read until the TTL expires or the batch passes the size bound.
        // `executeItem` reports back whether it consulted the tables at all.
        for (index, item) in items.enumerated() {
            let shareMemo = items.count > maxItemsPerProcessSnapshot
            let useCache = shareMemo && index > 0
            let (outcome, consulted) = executeItem(item, dryRun: dryRun, owners: owners, cacheProcessTables: useCache)
            outcomes.append(outcome)
            if shareMemo, consulted {
                runningCache.markTablesRead(at: Date())
            }
        }
        if !dryRun { log.append(command: command, outcomes: outcomes) }
        return CleanReport(schemaVersion: 1, dryRun: dryRun, items: outcomes)
    }

    /// Executes a single item without logging so callers can interleave checks and operations,
    /// then append the outcomes in one batch.
    func executeItem(_ item: RemovalItem, dryRun: Bool, owners: RunningOwners? = nil, cacheProcessTables: Bool = true) -> (ItemOutcome, consultedProcessTables: Bool) {
        let action = action(for: item)
        // Re-check the agent's guard right before removal: it may have started after the scan
        // or while this batch was already running.
        if let busy = busyMarker(for: item, owners: owners, cacheTables: cacheProcessTables) {
            return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                       message: "guard: \(busy) is running"), true)
        }
        // Re-check right before removal: the tree may have changed since the preview.
        let verdict = safety.check(item.path)
        guard verdict == .allowed else {
            return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                       message: "safety: \(verdict)"), item.hasProcessGuard)
        }
        var st = stat()
        guard lstat(item.path, &st) == 0 else {
            return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                       message: "no longer exists"), item.hasProcessGuard)
        }
        // Identity check (TOCTOU): the path must still name the very object the preview measured.
        // A fresh lstat just below is compared immediately before the removal call, so swapping
        // the path for a symlink or a different file after the preview is refused here instead of
        // being followed into the Trash or permanently deleted.
        if let expectedDevice = item.expectedDevice, let expectedInode = item.expectedInode {
            guard Int32(st.st_dev) == expectedDevice, UInt64(st.st_ino) == expectedInode else {
                return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                       message: "changed since the preview"), item.hasProcessGuard)
            }
        }
        // Re-check the rule's age condition: a file modified since the preview (a resumed
        // session appending to it) is live data again, whatever the preview said.
        if item.minAgeDays > 0 {
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            if Date().timeIntervalSince(modified) < TimeInterval(item.minAgeDays) * 86_400 {
                return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                           message: "age: modified since the preview"), item.hasProcessGuard)
            }
        }
        if dryRun {
            return (ItemOutcome(path: item.path, source: item.source, bytes: item.bytes,
                                        result: action == .trash ? .wouldTrash : .wouldDelete, message: nil), item.hasProcessGuard)
        }
        let url = URL(fileURLWithPath: item.path)
        // Narrowest possible window: one last identity comparison immediately before the removal
        // call itself. Anything that changed the object at this path since the checks above is
        // refused rather than removed.
        if let expectedDevice = item.expectedDevice, let expectedInode = item.expectedInode {
            var again = stat()
            guard lstat(item.path, &again) == 0, Int32(again.st_dev) == expectedDevice,
                  UInt64(again.st_ino) == expectedInode else {
                return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .skipped,
                                       message: "changed since the preview"), item.hasProcessGuard)
            }
        }
        do {
            switch action {
            case .trash: try removal.trash(url)
            case .delete: try removal.delete(url)
            }
            return (ItemOutcome(path: item.path, source: item.source, bytes: item.bytes,
                                        result: action == .trash ? .trashed : .deleted, message: nil), item.hasProcessGuard)
        } catch {
            return (ItemOutcome(path: item.path, source: item.source, bytes: 0, result: .failed,
                                        message: (error as NSError).localizedDescription), item.hasProcessGuard)
        }
    }
}

extension CleanPlan {
    public var removalItems: [RemovalItem] {
        results.flatMap { r in
            r.candidates.filter(\.selected).map {
                RemovalItem(path: $0.path, source: r.rule.id, bytes: $0.size, action: r.rule.action,
                            skipIfRunning: r.rule.skipIfRunning, skipIfProcessRunning: r.rule.skipIfProcessRunning,
                            skipIfOwnerRunning: r.rule.skipIfOwnerRunning,
                            minAgeDays: r.rule.minAgeDays)
            }
        }
    }
}
