import AppKit
import Foundation

/// An app that is running right now, reduced to what a folder name can be matched against.
public struct RunningOwner: Sendable, Hashable {
    /// Reverse-DNS identifier, when the app has one. Container folders are named by it.
    public let bundleID: String?
    /// The names the app may be filed under: its localized name and the Info.plist names
    /// (CFBundleName, CFBundleDisplayName, CFBundleExecutable). First entry is the one to show.
    public let names: [String]

    public init(bundleID: String? = nil, names: [String] = []) {
        self.bundleID = bundleID
        self.names = names
    }

    /// The name a skip reason shows to the user.
    public var displayName: String { names.first ?? bundleID ?? "" }
}

/// The apps running right now, indexed for "does an app own this folder?" lookups.
///
/// A cache or log folder is usually filed under the app's name (`~/Library/Application Support/Slack`)
/// or its bundle identifier (`~/Library/Caches/com.tinyspeck.slackmacgap`), while a sandbox container
/// is always filed under the full bundle identifier. Rules that cannot name every app they may match
/// use this to stay away from a running app's data.
public struct RunningOwners: Sendable {
    public let apps: [RunningOwner]
    private let entries: [Entry]

    /// One app with its keys precomputed, so a lookup walks a few small sets instead of re-deriving
    /// names per path.
    private struct Entry: Sendable {
        let app: RunningOwner
        /// Lowercased folder names a cache/log folder of this app may use.
        let nameKeys: Set<String>
        /// Lowercased bundle identifier only: container folders are never named after CFBundleName.
        let bundleIDKeys: Set<String>
    }

    public init(_ apps: [RunningOwner]) {
        self.apps = apps
        self.entries = apps.map { app in
            var names = Set<String>()
            for name in app.names where !name.isEmpty { names.insert(name.lowercased()) }
            var ids = Set<String>()
            if let id = app.bundleID?.lowercased(), !id.isEmpty {
                ids.insert(id)
                names.insert(id)
                if let tail = id.split(separator: ".").last.map(String.init), Self.isDistinctiveTail(tail) {
                    names.insert(tail)
                }
            }
            return Entry(app: app, nameKeys: names, bundleIDKeys: ids)
        }
    }

    /// Words that say what an app is rather than which app it is. The last bundle identifier segment
    /// is a folder name only when it names a product: `com.tinyspeck.slackmacgap` files under
    /// `slackmacgap`, but `com.example.desktop` must not claim every folder called `desktop`, and a
    /// two-letter tail is too short to tell any two apps apart.
    private static let genericTails: Set<String> = [
        "app", "mac", "macos", "desktop", "client", "browser", "helper", "agent", "service",
        "daemon", "launcher", "updater", "main", "core", "ui",
    ]

    static func isDistinctiveTail(_ tail: String) -> Bool {
        tail.count > 2 && !genericTails.contains(tail.lowercased())
    }

    /// Which app owns `path`, or nil when no running app does. `path` and `home` must be in the same
    /// normalized form; the callers normalize both before asking.
    ///
    /// The folder directly below the known area is the owner key; a path deeper than that keeps the
    /// same owner (`~/Library/Application Support/Slack/Code Cache/x.bin` is Slack's), and the folder
    /// itself is owned too (`~/Library/Caches/com.foo.App` is foo's).
    public func owner(of path: String, home: String) -> RunningOwner? {
        // macOS volume names are case-insensitive by default, so a path may reach here in any case:
        // compare the area prefix without regard to case, like the folder name below it.
        let candidate = path.lowercased()
        let base = (home.hasSuffix("/") ? home : home + "/").lowercased()
        for area in Self.areas {
            let prefix = base + area.suffix.lowercased()
            guard candidate.hasPrefix(prefix) else { continue }
            guard let folder = candidate.dropFirst(prefix.count).split(separator: "/").first.map(String.init),
                  !folder.isEmpty else { continue }
            let key = folder
            let entry = area.byBundleID
                ? entries.first { $0.bundleIDKeys.contains(key) }
                : entries.first { $0.nameKeys.contains(key) }
            if let entry { return entry.app }
        }
        return nil
    }

    private struct Area: Sendable {
        let suffix: String
        /// Container folders carry the bundle identifier only; the other areas may carry any name.
        let byBundleID: Bool
    }

    private static let areas = [
        Area(suffix: "Library/Application Support/", byBundleID: false),
        Area(suffix: "Library/Caches/", byBundleID: false),
        Area(suffix: "Library/Logs/", byBundleID: false),
        Area(suffix: "Library/Containers/", byBundleID: true),
    ]

    /// The apps running on this machine. Apps without a bundle (background-only helpers) still
    /// contribute their localized name.
    public static func current() -> RunningOwners {
        RunningOwners(NSWorkspace.shared.runningApplications.map { app in
            var names: [String] = []
            if let name = app.localizedName, !name.isEmpty { names.append(name) }
            if let url = app.bundleURL, let info = Bundle(url: url)?.infoDictionary {
                for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
                    if let value = info[key] as? String, !value.isEmpty, !names.contains(value) { names.append(value) }
                }
            }
            return RunningOwner(bundleID: app.bundleIdentifier, names: names)
        })
    }
}
