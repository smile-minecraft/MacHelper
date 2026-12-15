import Foundation

/// A maintenance action. Defined in code, never in rule files: rules can name paths, not commands.
public struct MaintenanceTask: Sendable, Identifiable {
    public enum Runner: Sendable {
        /// Runs as the user.
        case user([[String]])
        /// Needs root; only the Helper (through the app) can run it.
        case helper
    }

    public let id: String
    public let title: String
    public let description: String
    public let risk: RiskLevel
    public let selectedByDefault: Bool
    public let runner: Runner
    /// Executables that must exist for the task to apply.
    public let requires: [String]
    /// Optional command that must succeed for the task to apply (e.g. Xcode installed anywhere).
    public var probe: [String]? = nil

    public var requiresRoot: Bool {
        if case .helper = runner { return true }
        return false
    }

    public var isAvailable: Bool {
        guard requires.allSatisfy({ FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        guard let probe else { return true }
        // The probe spawns a subprocess; memoize its verdict per process so repeated scans do
        // not fork/exec it again. The key covers the whole probe command, so two tasks probing
        // differently never share an entry.
        let key = probe.joined(separator: "\0")
        return AvailabilityCache.shared.verdict(key: key) {
            MaintenanceRunner.exec(probe, timeout: 10).0 == 0
        }
    }
}


/// Process-wide memo for `MaintenanceTask.isAvailable` probe results.
///
/// The probe for a task (for example `xcodebuild -version`) spawns a subprocess, and scans ask
/// about availability repeatedly, so every task's verdict is computed at most once per process
/// unless the binary set underneath it changes. Entries are keyed by everything the verdict
/// depends on: the task id, its probe command and its required executables. A missing required
/// executable is never memoized, so installing the tool later is noticed without a restart.
/// Thread-safe: scans read availability from several threads at once.
final class AvailabilityCache: @unchecked Sendable {
    static let shared = AvailabilityCache()

    private let lock = NSLock()
    private var entries: [String: Bool] = [:]

    /// The memoized verdict for `key`, computing and storing it on a miss.
    func verdict(key: String, compute: () -> Bool) -> Bool {
        lock.lock()
        if let cached = entries[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        entries[key] = value
        lock.unlock()
        return value
    }

    /// Drops every memoized verdict. Tests use it to re-probe after changing the world; production
    /// code never needs it because availability of an installed tool does not change mid-run.
    func reset() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

public enum MaintenanceCatalog {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    /// The Docker CLI, whichever engine provides it (Docker Desktop, OrbStack, Colima via Homebrew).
    public static let docker: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "\(home)/.orbstack/bin/docker", "\(home)/.docker/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker", "/Applications/OrbStack.app/Contents/MacOS/xbin/docker"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// `$(getconf DARWIN_USER_CACHE_DIR)/clang/ModuleCache`: precompiled module cache shared by Xcode and swift builds.
    public static let clangModuleCache: String? = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
        let dir = URL(fileURLWithPath: String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).appending(path: "clang/ModuleCache").path
        // Must stay inside this user's private /var/folders area.
        return dir.hasPrefix("/var/folders/") || dir.hasPrefix("/private/var/folders/") ? dir : nil
    }()

    public static let all: [MaintenanceTask] = {
        var tasks: [MaintenanceTask] = [
            MaintenanceTask(id: "quicklook.reset", title: String(localized: "Reset QuickLook thumbnail cache", bundle: .module),
                            description: String(localized: "Clears the preview thumbnail cache and reloads QuickLook plug-ins, fixing wrong or stale thumbnails.", bundle: .module),
                            risk: .low, selectedByDefault: true,
                            runner: .user([["/usr/bin/qlmanage", "-r", "cache"], ["/usr/bin/qlmanage", "-r"]]),
                            requires: ["/usr/bin/qlmanage"]),
            MaintenanceTask(id: "simulators.unavailable", title: String(localized: "Delete unavailable simulators", bundle: .module),
                            description: String(localized: "Removes iOS simulators whose runtime no longer exists (xcrun simctl delete unavailable).", bundle: .module),
                            risk: .low, selectedByDefault: true,
                            runner: .user([["/usr/bin/xcrun", "simctl", "delete", "unavailable"]]),
                            requires: ["/usr/bin/xcrun", "/usr/bin/xcode-select"],
                            // xcode-select -p first: without developer tools, xcrun pops up an install dialog,
                            // which must never happen from the scheduled background run.
                            probe: ["/bin/sh", "-c", "/usr/bin/xcode-select -p >/dev/null 2>&1 && /usr/bin/xcrun --find simctl >/dev/null 2>&1"]),
            MaintenanceTask(id: "dock.refresh", title: String(localized: "Restart the Dock", bundle: .module),
                            description: String(localized: "Useful when Dock or Launchpad icons misbehave. The Dock flickers briefly, then comes back.", bundle: .module),
                            risk: .low, selectedByDefault: false,
                            runner: .user([["/usr/bin/killall", "Dock"]]), requires: ["/usr/bin/killall"]),
            MaintenanceTask(id: "finder.refresh", title: String(localized: "Restart Finder", bundle: .module),
                            description: String(localized: "Useful when Finder hangs or shows wrong icons. Copies in progress are interrupted.", bundle: .module),
                            risk: .medium, selectedByDefault: false,
                            runner: .user([["/usr/bin/killall", "Finder"]]), requires: ["/usr/bin/killall"]),
            MaintenanceTask(id: "launchservices.rebuild", title: String(localized: "Rebuild the LaunchServices database", bundle: .module),
                            description: String(localized: "Fixes duplicate or wrong entries in the Open With menu. Resets default apps for file types and takes a few minutes.", bundle: .module),
                            risk: .high, selectedByDefault: false,
                            runner: .user([[lsregister, "-r", "-domain", "local", "-domain", "system", "-domain", "user"]]),
                            requires: [lsregister]),
            MaintenanceTask(id: "dns.flush", title: String(localized: "Flush the DNS cache", bundle: .module),
                            description: String(localized: "Useful when name resolution goes wrong or right after changing DNS settings.", bundle: .module),
                            risk: .low, selectedByDefault: true, runner: .helper, requires: ["/usr/bin/dscacheutil", "/usr/bin/killall"]),
            MaintenanceTask(id: "memory.purge", title: String(localized: "Free inactive memory", bundle: .module),
                            description: String(localized: "Purges the disk cache (purge). macOS manages this itself, so it’s rarely needed; file reads are slower for a while afterwards.", bundle: .module),
                            risk: .medium, selectedByDefault: false, runner: .helper, requires: ["/usr/sbin/purge"]),
            MaintenanceTask(id: "periodic.run", title: String(localized: "Run periodic maintenance scripts", bundle: .module),
                            description: String(localized: "Runs the daily / weekly / monthly scripts (rotates and compresses system logs, cleans temporary files).", bundle: .module),
                            // Removed from macOS 27; kept so older systems still get it.
                            risk: .low, selectedByDefault: false, runner: .helper, requires: ["/usr/sbin/periodic"]),
        ]
        if let clang = clangModuleCache {
            tasks.append(MaintenanceTask(id: "clang.module-cache", title: String(localized: "Clear the Clang module cache", bundle: .module),
                                         description: String(localized: "Deletes precompiled modules shared by Xcode and Swift builds; the next build rebuilds them and is slower. Deleted permanently (it’s a cache). Don’t run it while a build is in progress.", bundle: .module),
                                         risk: .low, selectedByDefault: false,
                                         runner: .user([["/bin/rm", "-rf", clang]]), requires: ["/bin/rm"],
                                         probe: ["/bin/test", "-d", clang]))
        }
        if let brew {
            tasks.append(MaintenanceTask(id: "brew.cleanup", title: String(localized: "Homebrew: remove old versions", bundle: .module),
                                         description: String(localized: "Removes old versions of installed packages and stale downloads (brew cleanup).", bundle: .module),
                                         risk: .low, selectedByDefault: true,
                                         runner: .user([[brew, "cleanup"]]), requires: [brew]))
        }
        if let docker {
            tasks.append(MaintenanceTask(id: "docker.prune", title: String(localized: "Docker cleanup", bundle: .module),
                                         description: String(localized: "Removes stopped containers, unused networks, dangling images and build cache (docker system prune -f). Docker must be running.", bundle: .module),
                                         risk: .medium, selectedByDefault: false,
                                         runner: .user([[docker, "system", "prune", "-f"]]), requires: [docker]))
            tasks.append(MaintenanceTask(id: "docker.builder.all", title: String(localized: "Docker: clear all build cache", bundle: .module),
                                         description: String(localized: "Removes all unused build cache, not only dangling layers (docker builder prune -a -f). The next image builds are slower. Docker must be running.", bundle: .module),
                                         risk: .medium, selectedByDefault: false,
                                         runner: .user([[docker, "builder", "prune", "-a", "-f"]]), requires: [docker]))
            tasks.append(MaintenanceTask(id: "docker.images.unused", title: String(localized: "Docker: remove unused images", bundle: .module),
                                         description: String(localized: "Removes every image no container uses, including tagged images you pulled or built (docker image prune -a -f). They have to be downloaded or rebuilt the next time you need them. Docker must be running.", bundle: .module),
                                         risk: .high, selectedByDefault: false,
                                         runner: .user([[docker, "image", "prune", "-a", "-f"]]), requires: [docker]))
        }
        return tasks
    }()
}

public struct TaskOutcome: Codable, Sendable, Equatable {
    public let id: String
    public let ok: Bool
    public let dryRun: Bool
    public let output: String

    public init(id: String, ok: Bool, dryRun: Bool, output: String) {
        self.id = id
        self.ok = ok
        self.dryRun = dryRun
        self.output = output
    }
}

public struct MaintenanceRunner: Sendable {
    public let log: OperationLog
    public init(log: OperationLog = .shared) { self.log = log }

    /// Runs user-level tasks. Helper tasks return an outcome explaining they need the app.
    /// `command` is the operations-log command: "optimize" from the Optimize page, "autoclean" when scheduled.
    public func run(_ task: MaintenanceTask, dryRun: Bool, timeout: TimeInterval = 300, command: String = "optimize") -> TaskOutcome {
        guard task.isAvailable else { return TaskOutcome(id: task.id, ok: false, dryRun: dryRun, output: "not available on this Mac") }
        guard case .user(let commands) = task.runner else {
            return TaskOutcome(id: task.id, ok: false, dryRun: dryRun, output: "requires root: run it from the MacHelper app (Helper)")
        }
        if dryRun {
            return TaskOutcome(id: task.id, ok: true, dryRun: true, output: commands.map { $0.joined(separator: " ") }.joined(separator: "; "))
        }
        var output = ""
        var ok = true
        for argv in commands {
            let (status, text) = Self.exec(argv, timeout: timeout)
            output += text
            if status != 0 { ok = false; output += "\n(exit \(status))"; break }
        }
        log.append([OperationLog.Entry(time: Date(), command: command, path: "", source: task.id, bytes: 0,
                                       result: ok ? "ok" : "failed", message: ok ? nil : String(output.suffix(300)))])
        return TaskOutcome(id: task.id, ok: ok, dryRun: false, output: output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Runs one command with a hard deadline and null stdin (see `SubprocessRunner`).
    /// stdout and stderr are merged into the returned text, as callers have always seen them;
    /// a timeout reports status -1 with whatever the tool printed before it was stopped.
    static func exec(_ argv: [String], timeout: TimeInterval) -> (Int32, String) {
        let result = SubprocessRunner.run(argv, timeout: timeout, mergeStderr: true)
        if let launchError = result.launchError { return (-1, launchError) }
        let text = String(decoding: result.stdout, as: UTF8.self)
        if result.timedOut { return (-1, text) }
        return (result.status, text)
    }
}
