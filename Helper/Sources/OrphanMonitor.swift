import Darwin
import Foundation
import HelperProtocol
import os
import PrivilegedOps

private let orphanLog = Logger(subsystem: HelperConstants.helperBundleIdentifier, category: "orphan")

/// Watches the app bundle this Helper was launched from and cleans up when that app is gone.
///
/// The Helper is a root LaunchDaemon that is meant to keep running a temperature curve while the
/// app is closed, so nothing else notices a user dragging the app to the Trash: without this watch
/// the daemon would hold the fans until the next reboot. Triggering is deliberately slow (see
/// `OrphanDecision.Thresholds`) so Sparkle and Homebrew can replace the bundle without the Helper
/// treating the swap as a removal.
final class OrphanMonitor: @unchecked Sendable {
    /// Fixed at launch: the Helper only ever watches the bundle it was started from.
    private let appPath: String
    private let engine: FanControlEngine
    private let queue = DispatchQueue(label: "com.machelper.helper.orphan")
    private let checkInterval: TimeInterval
    private var decision: OrphanDecision
    private var timer: DispatchSourceTimer?

    /// Nil when the Helper does not run from inside an app bundle (a build directory, a test run):
    /// there is no app to watch, so monitoring never starts.
    init?(
        engine: FanControlEngine,
        thresholds: OrphanDecision.Thresholds = OrphanDecision.Thresholds(),
        checkInterval: TimeInterval = 60
    ) {
        guard let appURL = ClientVerifier.enclosingAppURL else {
            orphanLog.notice("Helper is not inside an app bundle; orphan watch disabled")
            return nil
        }
        appPath = appURL.path
        self.engine = engine
        self.checkInterval = checkInterval
        decision = OrphanDecision(thresholds: thresholds)
    }

    func start() {
        queue.sync {
            let t = DispatchSource.makeTimerSource(queue: queue)
            // Leeway lets the system coalesce the check with other timers: a minute of delay on
            // an already five-minute grace period costs nothing.
            t.schedule(deadline: .now() + checkInterval, repeating: checkInterval, leeway: .seconds(10))
            t.setEventHandler { [weak self] in self?.check() }
            t.resume()
            timer = t
        }
        orphanLog.notice("Watching \(self.appPath, privacy: .public) every \(Int(self.checkInterval), privacy: .public)s")
    }

    // MARK: Checks (queue only)

    private func check() {
        let present = appIsPresent()
        switch decision.record(present: present, at: Self.uptime()) {
        case .keepRunning:
            guard !present else { return }
            orphanLog.notice(
                "App bundle missing at \(self.appPath, privacy: .public): \(self.decision.consecutiveMisses, privacy: .public) miss(es) in a row")
        case .orphaned:
            orphanLog.notice("App bundle gone: \(self.appPath, privacy: .public); handing the fans back")
            finish()
        }
    }

    /// Only a path that is genuinely not there counts as missing. Every other failure — no
    /// permission, an I/O error, a busy volume — is reported as present, so a transient problem can
    /// never make the Helper abandon the fans.
    private func appIsPresent() -> Bool {
        var info = stat()
        if lstat(appPath, &info) == 0 { return true }
        switch errno {
        case ENOENT, ENOTDIR: return false
        default: return true
        }
    }

    /// Time since boot from a clock that does not advance while the Mac sleeps, so a laptop closed
    /// for an hour does not count as an hour of the app being gone.
    private static func uptime() -> Duration {
        .nanoseconds(Int64(clamping: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)))
    }

    // MARK: Shutdown sequence

    /// Fixed order: hand the fans back, confirm they are out of manual mode, delete the settings,
    /// exit 0. A failed confirmation stops the sequence right here — leaving with a fan still under
    /// manual control is worse than staying — and the next check tries again.
    private func finish() {
        guard engine.retireForOrphan() else {
            orphanLog.error("Fans not confirmed under firmware control; staying alive and retrying")
            return
        }
        switch OrphanSettingsPolicy.action(appAt: appPath, volumeIsMounted: { Self.isMountedVolume(at: $0) }) {
        case .keep:
            orphanLog.notice("App lives on a volume that is not mounted; keeping the policy file")
        case .remove:
            removeSettings()
        }
        orphanLog.notice("Fans handed back and settings handled; exiting 0")
        exit(0)
    }

    /// A `/Volumes/<Name>` path that exists as a directory is a mounted volume. Anything else —
    /// absent, or a file — means the disk is not mounted right now.
    private static func isMountedVolume(at mountPoint: String) -> Bool {
        var info = stat()
        guard lstat(mountPoint, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Deletes the Helper's own policy file and, if that leaves it empty, its folder. Nothing
    /// recursive, nothing outside those two fixed paths, and no symlink is ever followed.
    private func removeSettings() {
        let directory = FanControlEngine.policyURL.deletingLastPathComponent().path
        let policyFile = FanControlEngine.policyURL.path

        // lstat first: if the folder is a symlink, something else owns that path and the Helper
        // leaves the whole thing alone instead of deleting through the link.
        var dirInfo = stat()
        if lstat(directory, &dirInfo) == 0 {
            guard (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                orphanLog.error("\(directory, privacy: .public) is not a directory; leaving settings alone")
                return
            }
        } else if errno == ENOENT {
            return
        } else {
            orphanLog.error("Could not inspect \(directory, privacy: .public): errno \(errno, privacy: .public)")
            return
        }

        // unlink does not follow symlinks: a fan-policy.json replaced by a link is removed as a link.
        if unlink(policyFile) != 0 {
            let code = errno
            if code != ENOENT {
                orphanLog.error("Could not remove \(policyFile, privacy: .public): errno \(code, privacy: .public)")
                return
            }
        }
        // rmdir only removes an empty folder; anything else inside keeps it.
        if rmdir(directory) != 0 {
            let code = errno
            if code != ENOTEMPTY && code != ENOENT && code != EEXIST {
                orphanLog.error("Could not remove \(directory, privacy: .public): errno \(code, privacy: .public)")
            }
        }
    }
}
