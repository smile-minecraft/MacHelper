import AppKit
import Darwin
import DiskScan
import Foundation

/// One removable item found by a rule.
public struct CleanCandidate: Codable, Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let ruleID: String
    public let path: String
    public let size: UInt64
    public let modified: Date?
    public let isDirectory: Bool
    public var selected: Bool
    /// Why it is not preselected, when relevant (e.g. its app is running).
    public var note: String?
}

public struct RuleResult: Codable, Sendable, Identifiable {
    public var id: String { rule.id }
    public let rule: CleanRule
    public var candidates: [CleanCandidate]
    /// Why the whole rule was skipped (app running, …).
    public let skippedReason: String?
    /// Matches that were refused by PathSafety, for transparency.
    public let refused: [String]
    /// Matches left alone because the app that owns them is running.
    public let ownerSkips: [OwnerSkip]

    public init(rule: CleanRule, candidates: [CleanCandidate], skippedReason: String?, refused: [String],
                ownerSkips: [OwnerSkip] = []) {
        self.rule = rule
        self.candidates = candidates
        self.skippedReason = skippedReason
        self.refused = refused
        self.ownerSkips = ownerSkips
    }

    /// Plans written before the owner guard existed have no `ownerSkips`: they decode to an empty
    /// list instead of failing, so a stored plan stays readable across the upgrade.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rule = try container.decode(CleanRule.self, forKey: .rule)
        candidates = try container.decode([CleanCandidate].self, forKey: .candidates)
        skippedReason = try container.decodeIfPresent(String.self, forKey: .skippedReason)
        refused = try container.decode([String].self, forKey: .refused)
        ownerSkips = try container.decodeIfPresent([OwnerSkip].self, forKey: .ownerSkips) ?? []
    }

    public var totalSize: UInt64 { candidates.reduce(0) { $0 + $1.size } }
    public var selectedSize: UInt64 { candidates.filter(\.selected).reduce(0) { $0 + $1.size } }
}

/// A match a rule passed over because the app that owns it is running.
public struct OwnerSkip: Codable, Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    /// Why it was skipped, in the same wording the rule-level guard uses ("Slack is running").
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

public struct CleanPlan: Codable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public var results: [RuleResult]

    public var totalSize: UInt64 { results.reduce(0) { $0 + $1.totalSize } }
    public var selectedSize: UInt64 { results.reduce(0) { $0 + $1.selectedSize } }
    public var selectedCandidates: [CleanCandidate] { results.flatMap { $0.candidates.filter(\.selected) } }
}

/// Where the guard checks read the live system: which apps and executables are running.
///
/// Production reads the process table and AppKit. Tests supply their own answer, so a guard can be
/// proven without starting a process or depending on what else runs on the machine.
public struct RunningApplications: Sendable {
    public let bundleIDs: @Sendable () -> Set<String>
    public let processNames: @Sendable () -> Set<String>
    /// The running apps as their folders see them. Read once per scan and once per removal batch,
    /// not once per rule, path or item.
    public let runningOwners: @Sendable () -> RunningOwners

    public init(bundleIDs: @escaping @Sendable () -> Set<String>,
                processNames: @escaping @Sendable () -> Set<String>,
                runningOwners: @escaping @Sendable () -> RunningOwners = { RunningOwners([]) }) {
        self.bundleIDs = bundleIDs
        self.processNames = processNames
        self.runningOwners = runningOwners
    }

    public static let system = RunningApplications(
        bundleIDs: { CleanScanner.runningBundleIDs() },
        processNames: { CleanScanner.runningProcessNames() },
        runningOwners: { RunningOwners.current() })
}

/// Evaluates rules into a preview plan. Read-only: never removes anything.
public struct CleanScanner: Sendable {
    public let rules: [CleanRule]
    public let safety: PathSafety
    public let now: Date
    /// Where "is its app running?" is read from. Production reads the system.
    public let running: RunningApplications
    /// The home folder rule paths are expanded against, and the one owner detection compares against.
    public let home: String

    public init(rules: [CleanRule], safety: PathSafety = .forCleaning(), now: Date = Date(),
                running: RunningApplications = .system, home: String = MacHelperPaths.home.path) {
        self.rules = rules
        self.safety = safety
        self.now = now
        self.running = running
        self.home = home
    }

    public func scan() -> CleanPlan { scan(progress: { _, _ in }, shouldStop: { false }) }

    /// Scans rule by rule. `progress(done, total)` is called before each rule; when `shouldStop`
    /// returns true the scan ends early and the plan holds only the rules finished so far.
    public func scan(progress: (Int, Int) -> Void, shouldStop: () -> Bool) -> CleanPlan {
        var claimed = ClaimedPaths()   // earlier (more specific) rules win overlapping paths
        var results: [RuleResult] = []
        var normalized: [String: String] = [:]
        func normalizedPath(_ path: String) -> String {
            if let cached = normalized[path] { return cached }
            let value = PathSafety.normalize(path)
            normalized[path] = value
            return value
        }

        let appBundleIDs = running.bundleIDs()
        // Resolve each parent directory's symlinks once per scan instead of once per candidate.
        let safety = self.safety.withResolutionCache()
        let processes = rules.contains { !$0.skipIfProcessRunning.isEmpty }
            ? Set(running.processNames().map { $0.lowercased() }) : []
        // One read per scan, not one per path: expanding a wildcard rule can produce hundreds.
        let owners = rules.contains { $0.skipIfOwnerRunning } ? running.runningOwners() : RunningOwners([])
        let home = PathSafety.normalize(self.home)
        for (index, rule) in rules.enumerated() {
            if shouldStop() { break }
            progress(index, rules.count)
            let busy = rule.skipIfRunning.first(where: appBundleIDs.contains)
                ?? rule.skipIfProcessRunning.first { processes.contains(String($0.prefix(Self.processNameLength)).lowercased()) }
            if let app = busy {
                // Reserve the rule's paths so a broader rule (e.g. all of ~/Library/Caches) cannot take them.
                for path in rule.paths.flatMap(expandGlob) { claimed.insert(normalizedPath(path)) }
                results.append(RuleResult(rule: rule, candidates: [], skippedReason: String(localized: "\(app) is running", bundle: .module), refused: []))
                continue
            }
            let excluded = rule.exclude.map(expandTilde)
            var paths: [String] = []
            var refused: [String] = []
            var ownerSkips: [OwnerSkip] = []
            for pattern in rule.paths {
                for path in expandGlob(pattern) {
                    let p = normalizedPath(path)
                    if excluded.contains(where: { fnmatch($0, p, FNM_PATHNAME) == 0 }) { continue }
                    if claimed.overlaps(p) { continue }
                    // A running app's own folder is live data. Reserve it as well, so a broader rule
                    // dealt with later cannot offer what this one just passed over.
                    if rule.skipIfOwnerRunning, let app = owners.owner(of: p, home: home) {
                        ownerSkips.append(OwnerSkip(path: p, reason: String(localized: "\(app.displayName) is running",
                                                                          bundle: .module)))
                        claimed.insert(p)
                        continue
                    }
                    guard safety.check(p) == .allowed else { refused.append(p); continue }
                    paths.append(p)
                }
            }
            let minAge = TimeInterval(rule.minAgeDays) * 86_400
            // Age is a cheap lstat filter: drop items the rule would discard anyway before paying
            // for a directory walk. The survivors are measured and filtered again on the exact
            // timestamp `measure` read, so the order of the two filters cannot change the result.
            let fresh = minAge > 0 ? paths.filter { Self.isOldEnough($0, minAge: minAge, now: now) } : paths
            let candidates = Self.measure(fresh).compactMap { item -> CleanCandidate? in
                guard item.size > 0 else { return nil }
                if minAge > 0, let m = item.modified, now.timeIntervalSince(m) < minAge { return nil }
                // Folders named after a running app's bundle id (~/Library/Caches/com.foo.App) are its live data.
                let owner = (item.path as NSString).lastPathComponent
                let ownerRunning = appBundleIDs.contains(owner)
                return CleanCandidate(ruleID: rule.id, path: item.path, size: item.size, modified: item.modified,
                                      isDirectory: item.isDirectory, selected: rule.selectedByDefault && !ownerRunning,
                                      note: ownerRunning ? String(localized: "App is running", bundle: .module) : nil)
            }
            for candidate in candidates { claimed.insert(candidate.path) }
            results.append(RuleResult(rule: rule, candidates: candidates.sorted { $0.size > $1.size },
                                      skippedReason: nil, refused: refused, ownerSkips: ownerSkips))
        }
        return CleanPlan(schemaVersion: 1, generatedAt: now, results: results)
    }

    /// True when `path` exists and its own modification date is at least `minAge` before `now`.
    /// Missing paths are dropped: `measure` would return nil for them too.
    static func isOldEnough(_ path: String, minAge: TimeInterval, now: Date) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        return now.timeIntervalSince(modified) >= minAge
    }

    struct Measured: Sendable {
        let path: String
        let size: UInt64
        let modified: Date?
        let isDirectory: Bool
    }

    /// Sizes items in parallel (allocated bytes; hard links / clones de-duplicated within an item).
    static func measure(_ paths: [String]) -> [Measured] {
        let results = UnsafeMutableBufferPointer<Measured?>.allocate(capacity: paths.count)
        results.initialize(repeating: nil)
        defer { results.deallocate() }
        let box = UncheckedBox(results)
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            box.value[i] = measure(paths[i])
        }
        return results.compactMap { $0 }
    }

    static func measure(_ path: String) -> Measured? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if isDir {
            var options = ScanOptions()
            options.threads = 2
            options.keepFilesLargerThan = .max   // only totals needed
            let size = (try? DiskScanner(options: options).scan(URL(fileURLWithPath: path)).root.size) ?? 0
            return Measured(path: path, size: size, modified: modified, isDirectory: true)
        }
        return Measured(path: path, size: UInt64(st.st_blocks) * 512, modified: modified, isDirectory: false)
    }

    static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// proc_name returns at most 2 × MAXCOMLEN characters.
    static let processNameLength = 32

    /// Executable names of this user's processes (others are not visible without root anyway).
    /// Returned as proc_name produced them; call sites compare case-insensitively.
    static func runningProcessNames() -> Set<String> {
        let capacity = proc_listallpids(nil, 0) + 64
        guard capacity > 64 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let count = proc_listallpids(&pids, capacity * Int32(MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: processNameLength + 1)
        for pid in pids.prefix(Int(count)) where pid > 0 {
            if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
                names.insert(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return names
    }
}

/// Paths already claimed by earlier rules, indexed so overlap checks do not scan the whole list.
///
/// `overlaps(p)` answers the original predicate `p == c || p.hasPrefix(c + "/") || c.hasPrefix(p + "/")`:
/// - exact matches and "p is below a claimed path" are checked by walking p's parents through `exact`;
/// - "a claimed path is below p" becomes a look-up in `ancestors`, holding every parent of every
///   claimed path.
struct ClaimedPaths {
    private var exact: Set<String> = []
    private var ancestors: Set<String> = []

    mutating func insert(_ path: String) {
        guard exact.insert(path).inserted else { return }
        var parent = path
        while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex {
            parent = String(parent[..<slash])
            ancestors.insert(parent)
        }
    }

    func overlaps(_ path: String) -> Bool {
        if exact.contains(path) || ancestors.contains(path) { return true }
        var parent = path
        while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex {
            parent = String(parent[..<slash])
            if exact.contains(parent) { return true }
        }
        return false
    }
}

/// Wrapper for handing a buffer to concurrentPerform; each index is written by one iteration only.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
