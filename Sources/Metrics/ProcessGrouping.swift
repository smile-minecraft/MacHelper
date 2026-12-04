import Foundation

/// Names and grouping shared by the per-process samplers.
enum ProcessGrouping {
    /// The outermost `.app` bundle containing an executable path, or nil for a bare executable.
    static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    static func appName(_ appPath: String) -> String {
        let name = FileManager.default.displayName(atPath: appPath)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// `lastPathComponent` without bridging the string to an `NSString`.
    ///
    /// Same result as `(path as NSString).lastPathComponent`: trailing slashes are ignored, a
    /// path made only of slashes is "/", and an empty path stays empty.
    static func lastPathComponent(_ path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex, path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        guard end > path.startIndex else { return path.isEmpty ? "" : "/" }
        let trimmed = path[..<end]
        guard let slash = trimmed.lastIndex(of: "/") else { return String(trimmed) }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    /// `outermostApp` and `appName` memoized by executable path.
    ///
    /// `appName` asks FileManager for the localized display name, which is far too slow to
    /// repeat for every process in every round. A process keeps the same executable path for
    /// its whole life, so the answer only needs to be computed once per path.
    static func grouping(for path: String) -> (appPath: String?, appName: String?) {
        cacheLock.lock()
        if let cached = cache[path] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let appPath = outermostApp(path)
        let appName = appPath.map(self.appName)
        cacheLock.lock()
        cache[path] = (appPath, appName)
        if cache.count > capacity { cache.removeAll(keepingCapacity: true) }
        cacheLock.unlock()
        return (appPath, appName)
    }

    private static let capacity = 4096
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (appPath: String?, appName: String?)] = [:]
}
