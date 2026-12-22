import AppKit
import CleanEngine
import Foundation
import Metrics
import SMCKit
import os

/// One line in the unified log when a file is written, so a recording can be found from Console
/// without opening the folder. Nothing in it carries a path or anything about the person.
private let memoryWatchLogger = Logger(subsystem: "com.machelper.MacHelper", category: "memory")

/// One window of the app, described without its title: the file stays on this Mac, but a window
/// title is the one field that could carry the name of a document or of a person.
struct MemoryWindowCapture: Sendable, Hashable, Codable {
    /// The class of the window, e.g. `NSWindow`. Never its title, its identifier or its content.
    var windowClass: String
    var visible: Bool
    /// Whether the window server says any part of the window is on screen.
    var occlusionState: String
    var width: Int
    var height: Int
    var level: Int

    init(windowClass: String, visible: Bool, occlusionState: String, width: Int, height: Int, level: Int) {
        self.windowClass = windowClass
        self.visible = visible
        self.occlusionState = occlusionState
        self.width = width
        self.height = height
        self.level = level
    }

    @MainActor
    init(_ window: NSWindow) {
        self.init(
            windowClass: String(describing: type(of: window)),
            visible: window.isVisible,
            occlusionState: window.occlusionState.contains(.visible) ? "visible" : "hidden",
            width: Int(window.frame.width.rounded()),
            height: Int(window.frame.height.rounded()),
            level: window.level.rawValue
        )
    }
}

/// The build and machine facts a diagnostic file carries. Injected in tests, so a file can be
/// built without asking the real bundle or the real Mac.
struct MemoryDiagnosticEnvironment: Sendable {
    var appVersion: String
    var appBuild: String
    var macOSVersion: String
    var chipFamily: String

    static var current: MemoryDiagnosticEnvironment {
        let info = Bundle.main.infoDictionary
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return MemoryDiagnosticEnvironment(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            appBuild: info?["CFBundleVersion"] as? String ?? "unknown",
            macOSVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            chipFamily: ChipFamily.current.description
        )
    }
}

/// Everything a diagnostic file says that can only be read on the main actor: the windows, the
/// page on screen and what the session looks like. Plain values, so the slow half of the work —
/// the address-space walk, the encoding and the write — can run off the main thread.
struct MemorySessionCapture: Sendable {
    var date: Date
    var trigger: MemoryGrowthTrigger
    var footprint: ProcessFootprint
    /// Seconds since boot, not counting sleep: the clock the growth window uses.
    var systemUptimeSeconds: Double
    /// Seconds since this app launched, on the same clock.
    var processUptimeSeconds: Double
    var windows: [MemoryWindowCapture]
    /// The `AppSection.rawValue` of the page the main window is on.
    var page: String
    var screensAsleep: Bool
    var screenLocked: Bool
    var lowPowerMode: Bool
    var reduceMotion: Bool
}

/// The JSON document written next to the operation log. Every field is a number, a flag or a name
/// macOS gave us: no path, no user, no host, no window title, no process list.
struct MemoryDiagnostic: Codable, Sendable {
    var schemaVersion: Int
    /// ISO 8601 in UTC.
    var generatedAt: String
    /// `sustainedGrowth` or `highWater`.
    var trigger: String
    var appVersion: String
    var appBuild: String
    var macOSVersion: String
    var chipFamily: String
    var processUptimeSeconds: Double
    var systemUptimeSeconds: Double
    var footprint: ProcessFootprint
    /// The most recent readings, oldest first.
    var samples: [MemorySample]
    var vmTags: [VMTagTotal]
    var vmRegionCount: Int
    var vmWalkIncomplete: Bool
    var vmTotalDirtyBytes: UInt64
    var vmTotalResidentBytes: UInt64
    var vmTotalSwappedBytes: UInt64
    var malloc: MallocFootprint
    var windows: [MemoryWindowCapture]
    var page: String
    var screensAsleep: Bool
    var screenLocked: Bool
    var lowPowerMode: Bool
    var reduceMotion: Bool
}

/// Watches this app's own memory footprint once a minute and, when the footprint grows the way it
/// did on 2026-12-17, writes a diagnostic file that says where the memory went.
///
/// This does not fix a leak: it makes sure that the next time the footprint runs away there is a
/// record of which VM tags grew, what the malloc zones held, which windows were open and what the
/// session was doing. Everything is written locally, and nothing here changes what the app shows.
@MainActor
final class MemoryWatch {
    static let shared = MemoryWatch()

    /// The cadence the 45-minute growth window is built on.
    static let sampleInterval: TimeInterval = 60
    /// A dozen seconds of drift, so the timer can share a wakeup with whatever else the system is
    /// doing.
    static let sampleTolerance: TimeInterval = 12
    /// Files kept in the log folder; older ones are deleted as a new one is written.
    nonisolated static let fileLimit = 10
    /// Samples a file carries: the last two hours at one sample a minute.
    nonisolated static let fileSampleLimit = 120

    private var detector = MemoryGrowthDetector()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var isWriting = false
    private var screensAsleep = false
    private var screenLocked = false
    private let launchUptime = MemoryClock.uptimeSeconds()

    private init() {}

    /// Starts the once-a-minute sample. The app delegate calls this only in a normal session.
    func start() {
        guard timer == nil else { return }
        observeSessionState()
        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = Self.sampleTolerance
        // .common, so the minute keeps ticking while a menu or a modal window is tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// One reading. The footprint itself is a single `task_info` call and stays on this thread;
    /// only a recording goes to the background.
    private func sample() {
        guard let footprint = ProcessFootprintReader.read() else { return }
        let uptime = MemoryClock.uptimeSeconds()
        guard let trigger = detector.record(uptimeSeconds: uptime,
                                            footprintBytes: footprint.physicalFootprintBytes) else { return }
        beginSnapshot(trigger: trigger, footprint: footprint, uptime: uptime)
    }

    private func beginSnapshot(trigger: MemoryGrowthTrigger, footprint: ProcessFootprint, uptime: Double) {
        guard !isWriting else { return }
        isWriting = true
        let capture = MemorySessionCapture(
            date: Date(),
            trigger: trigger,
            footprint: footprint,
            systemUptimeSeconds: uptime,
            processUptimeSeconds: uptime - launchUptime,
            windows: NSApp.windows.map { MemoryWindowCapture($0) },
            page: AppModel.shared.section.rawValue,
            screensAsleep: screensAsleep,
            screenLocked: screenLocked,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        let samples = Array(detector.samples.suffix(Self.fileSampleLimit))
        let directory = Self.diagnosticDirectory
        Task.detached(priority: .utility) { [weak self] in
            let document = MemoryWatch.makeDocument(
                capture: capture, samples: samples,
                vm: VMAddressSpaceSampler.sample(), malloc: MallocFootprintReader.read(),
                environment: .current
            )
            MemoryWatch.write(document, dated: capture.date, into: directory)
            await MainActor.run { self?.isWriting = false }
        }
    }

    /// Screen sleep and screen lock are only announced by notification, so the state is kept as it
    /// arrives. A file written while the screens are asleep names something no user did.
    private func observeSessionState() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = false }
        })
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLocked = true }
        })
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLocked = false }
        })
    }

    // MARK: - The file

    /// `~/Library/Logs/MacHelper`, the folder the operation log already writes to.
    nonisolated static var diagnosticDirectory: URL { MacHelperPaths.logDirectory }

    /// Builds the document. The address-space walk and the malloc statistics are handed in because
    /// they were read off the main thread.
    nonisolated static func makeDocument(capture: MemorySessionCapture, samples: [MemorySample],
                                         vm: VMAddressSpaceSummary, malloc: MallocFootprint,
                                         environment: MemoryDiagnosticEnvironment) -> MemoryDiagnostic {
        MemoryDiagnostic(
            schemaVersion: 1,
            generatedAt: capture.date.formatted(.iso8601),
            trigger: capture.trigger.rawValue,
            appVersion: environment.appVersion,
            appBuild: environment.appBuild,
            macOSVersion: environment.macOSVersion,
            chipFamily: environment.chipFamily,
            processUptimeSeconds: capture.processUptimeSeconds,
            systemUptimeSeconds: capture.systemUptimeSeconds,
            footprint: capture.footprint,
            samples: samples,
            vmTags: vm.tags,
            vmRegionCount: vm.regionCount,
            vmWalkIncomplete: vm.incomplete,
            vmTotalDirtyBytes: vm.totalDirtyBytes,
            vmTotalResidentBytes: vm.totalResidentBytes,
            vmTotalSwappedBytes: vm.totalSwappedBytes,
            malloc: malloc,
            windows: capture.windows,
            page: capture.page,
            screensAsleep: capture.screensAsleep,
            screenLocked: capture.screenLocked,
            lowPowerMode: capture.lowPowerMode,
            reduceMotion: capture.reduceMotion
        )
    }

    /// `memory-20261222T103000Z.json`: the UTC time of the recording. The name sorts by time, so
    /// keeping the newest files never has to read anything but the directory listing.
    nonisolated static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return "memory-\(formatter.string(from: date)).json"
    }

    /// True for a name this feature wrote. Anything else in the folder — the operation log, a file
    /// the person put there — is never a candidate for the prune.
    nonisolated static func isDiagnosticFileName(_ name: String) -> Bool {
        let prefix = "memory-"
        let suffix = ".json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let stamp = Array(name.dropFirst(prefix.count).dropLast(suffix.count))
        // Eight digits, a T, six digits, a Z.
        guard stamp.count == 16, stamp[8] == "T", stamp[15] == "Z" else { return false }
        return stamp.enumerated().allSatisfy { index, character in
            index == 8 || index == 15 || (character.isASCII && character.isNumber)
        }
    }

    /// Encodes the document, writes it atomically, prunes what is left over and logs one line.
    @discardableResult
    nonisolated static func write(_ document: MemoryDiagnostic, dated date: Date, into directory: URL,
                                  fileManager: FileManager = .default) -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(document) else { return nil }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: Self.fileName(for: date))
        // .atomic writes a temporary file and renames it over the target, so a reader never sees
        // half a document and a crash mid-write leaves the previous file intact.
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            memoryWatchLogger.notice("memory diagnostic not written: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        Self.prune(in: directory, keeping: Self.fileLimit, fileManager: fileManager)
        let megabytes = Double(document.footprint.physicalFootprintBytes) / 1_048_576.0
        memoryWatchLogger.notice("memory diagnostic written: \(url.lastPathComponent, privacy: .public) reason \(document.trigger, privacy: .public) footprint MB \(megabytes, privacy: .public)")
        return url
    }

    /// Keeps the newest `limit` diagnostic files and deletes the rest. Only regular files whose
    /// name this feature wrote are candidates.
    nonisolated static func prune(in directory: URL, keeping limit: Int, fileManager: FileManager = .default) {
        let contents = (try? fileManager.contentsOfDirectory(at: directory,
                                                             includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        let mine = contents.filter { url in
            guard Self.isDiagnosticFileName(url.lastPathComponent) else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard mine.count > limit else { return }
        // The name carries the UTC time, so sorting by name is sorting by time.
        let newestFirst = mine.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for url in newestFirst.dropFirst(max(limit, 0)) {
            try? fileManager.removeItem(at: url)
        }
    }
}
