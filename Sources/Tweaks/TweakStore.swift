import Foundation

/// Reads and writes the file shared by the CLI and the app. The CLI's UserDefaults domain differs
/// from the app's, so a file is the only reliable common store.
public struct TweakStore: Sendable {
    public static let changeNotification = "com.machelper.MacHelper.tweaks.changed"

    /// `load()` cache keyed by (mtime, size) of `tweaks.json`. The engine polls `load()` every
    /// second on the main thread; without this each poll re-reads and re-decodes the whole file.
    /// The lock keeps it safe from any thread; a miss always re-reads from disk.
    private static let loadCache = CacheBox()

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (url: URL, modified: Date, size: Int, settings: TweakSettings)?

        func cached(url: URL, modified: Date, size: Int) -> TweakSettings? {
            lock.withLock {
                guard let entry, entry.url == url, entry.modified == modified, entry.size == size else { return nil }
                return entry.settings
            }
        }

        func store(url: URL, modified: Date, size: Int, settings: TweakSettings) {
            lock.withLock { entry = (url, modified, size, settings) }
        }

        func invalidate() { lock.withLock { entry = nil } }
    }

    public let directory: URL
    public var settingsURL: URL { directory.appending(path: "tweaks.json") }
    public var statusURL: URL { directory.appending(path: "tweaks-status.json") }

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else if let override = ProcessInfo.processInfo.environment["MACHELPER_TWEAKS_DIR"], !override.isEmpty {
            // Isolated test instances (and snapshots) can point at a scratch folder instead of the
            // user's real settings file.
            self.directory = URL(fileURLWithPath: override)
        } else {
            self.directory = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Application Support/MacHelper")
        }
    }

    public func load() -> TweakSettings {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: settingsURL.path),
              let modified = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.intValue else { return TweakSettings() }
        if let cached = Self.loadCache.cached(url: settingsURL, modified: modified, size: size) { return cached }
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(TweakSettings.self, from: data) else { return TweakSettings() }
        // Re-stat before caching under the first stamp: a write between the stat and the read
        // must not be remembered as the settings of a newer file state.
        if let now = try? fm.attributesOfItem(atPath: settingsURL.path),
           let nowModified = now[.modificationDate] as? Date,
           let nowSize = (now[.size] as? NSNumber)?.intValue,
           nowModified == modified, nowSize == size {
            Self.loadCache.store(url: settingsURL, modified: modified, size: size, settings: settings)
        }
        return settings
    }

    public func save(_ settings: TweakSettings) throws {
        try Self.writeAtomic(try JSONEncoder().encode(settings), to: settingsURL)
        Self.loadCache.invalidate()
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(Self.changeNotification), object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Callers write their own value with the same atomic replace; used by the app for status.
    /// `Data.write(.atomic)` already replaces the destination atomically (temp file + rename in
    /// the same directory), so the previous write-temp-then-replaceItemAt dance added nothing
    /// but a second failure point and a leftover-temp cleanup path.
    public static func writeAtomic(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if url.lastPathComponent == "tweaks.json" { loadCache.invalidate() }
    }
}
