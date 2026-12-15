import Darwin
import Foundation

public enum SafetyVerdict: Equatable, Sendable {
    case allowed
    case protected(String)
    case whitelisted(String)
    case outsideAllowedRoots
    case tooShallow
}

/// Last line of defence before anything is removed. Applied at scan time *and* again right before
/// each removal, on the path with its parent directory resolved (the item itself is never followed,
/// so a symlink is removed as a link, not as its target).
public struct PathSafety: Sendable {
    /// Absolute paths that may never be removed, nor contain a removed item, nor be contained by one.
    public let protectedPaths: [String]
    /// User whitelist globs (from clean-whitelist.txt).
    public let whitelist: [String]
    /// Items must live under one of these.
    public let allowedRoots: [String]
    /// Items must be at least this many components below their allowed root.
    public let minimumDepth: Int
    /// Per-scan memo of parent symlink resolution. A scan checks thousands of paths that share a
    /// handful of parents; `resolvingSymlinksInPath` is a chain of syscalls, so repeating it for
    /// every file is the single largest cost in the rule loop. The memo lives only for one scan.
    var resolutionCache: ParentResolutionCache?

    static let systemPaths = ["/System", "/usr", "/bin", "/sbin", "/Applications", "/Library", "/private", "/etc",
                              "/var", "/opt", "/cores", "/Volumes"]

    /// Personal data and system state under the home folder that no cleaning rule may touch.
    static let protectedInHome = [
        "Library/Keychains", "Library/Preferences", "Library/Mobile Documents", "Library/CloudStorage",
        "Library/Messages", "Library/Mail", "Library/Photos", "Library/Calendars", "Library/Safari",
        "Library/Cookies", "Library/Accounts", "Library/IdentityServices", "Library/HomeKit",
        "Library/Group Containers", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/AddressBook", "Library/Application Support/MacHelper",
        "Library/Logs/MacHelper", "Library/Containers/com.apple.mail/Data/Library/Mail",
        "Library/Daemon Containers", "Library/Autosave Information",
        ".ssh", ".gnupg", ".aws", ".kube", ".config", ".docker", ".netrc",
    ]

    /// Extra protection for cleaning rules (not for project artifacts, which often live in Documents).
    static let personalFolders = ["Documents", "Desktop", "Pictures", "Movies", "Music", "Public"]

    public init(protectedPaths: [String], whitelist: [String], allowedRoots: [String], minimumDepth: Int) {
        self.protectedPaths = protectedPaths.map(Self.normalize)
        // Whitelist entries go through the same absolute-alias normalization as protected paths
        // (/tmp and /var become /private/tmp and /private/var), so an entry written with the
        // shorter alias still matches a candidate the resolver reports under its real prefix.
        // Relative glob patterns pass through untouched (see `normalizeAlias`).
        self.whitelist = whitelist.map { Self.normalizeAlias(expandTilde($0)) }
        self.allowedRoots = allowedRoots.map(Self.normalize)
        self.minimumDepth = minimumDepth
        self.resolutionCache = nil
    }

    /// A copy that remembers parent symlink resolutions for the duration of one scan.
    /// Checks keep the same verdicts; only repeated `realpath`-like lookups are skipped.
    func withResolutionCache() -> PathSafety {
        var copy = self
        copy.resolutionCache = ParentResolutionCache()
        return copy
    }

    /// For declarative cleaning rules: home folder only, personal folders protected.
    public static func forCleaning(whitelist: [String] = loadWhitelist()) -> PathSafety {
        let home = MacHelperPaths.home.path
        let inHome = (protectedInHome + personalFolders).map { home + "/" + $0 }
        return PathSafety(protectedPaths: systemPaths + inHome, whitelist: whitelist, allowedRoots: [home], minimumDepth: 2)
    }

    /// For project build artifacts: under the scan roots, personal folders allowed.
    public static func forArtifacts(roots: [String], whitelist: [String] = loadWhitelist()) -> PathSafety {
        let home = MacHelperPaths.home.path
        // Roots are chosen explicitly by the user, so external volumes are fine; system paths are not.
        let system = systemPaths.filter { $0 != "/Volumes" }
        return PathSafety(protectedPaths: system + protectedInHome.map { home + "/" + $0 },
                          whitelist: whitelist, allowedRoots: roots, minimumDepth: 1)
    }

    /// For items the user picks by hand in the disk analyzer (collector basket): anything inside the
    /// home folder, /Users/Shared or a mounted external volume, except protected data and volume roots.
    public static func forAnalysis(whitelist: [String] = loadWhitelist()) -> PathSafety {
        let home = MacHelperPaths.home.path
        let volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .map(\.path).filter { $0.hasPrefix("/Volumes/") }
        let system = systemPaths.filter { $0 != "/Volumes" }
        return PathSafety(protectedPaths: system + protectedInHome.map { home + "/" + $0 },
                          whitelist: whitelist, allowedRoots: [home, "/Users/Shared"] + volumes, minimumDepth: 1)
    }

    public func check(_ path: String) -> SafetyVerdict {
        let p = Self.resolveParent(path, cache: resolutionCache)
        for pattern in whitelist where fnmatch(pattern, p, 0) == 0 || p.hasPrefix(pattern.hasSuffix("/") ? pattern : pattern + "/") {
            return .whitelisted(pattern)
        }
        for prot in protectedPaths {
            if p == prot || p.hasPrefix(prot + "/") { return .protected(prot) }
            if prot.hasPrefix(p + "/") { return .protected(prot) }   // would contain protected data
        }
        guard let root = allowedRoots.first(where: { p.hasPrefix($0 + "/") }) else { return .outsideAllowedRoots }
        let depth = p.dropFirst(root.count + 1).split(separator: "/").count
        return depth >= minimumDepth ? .allowed : .tooShallow
    }

    public static func loadWhitelist() -> [String] { CleanExclusions().entries() }

    /// Resolves symlinks in the parent directory only; the last component stays as-is.
    static func resolveParent(_ path: String) -> String { resolveParent(path, cache: nil) }

    static func resolveParent(_ path: String, cache: ParentResolutionCache?) -> String {
        let expanded = expandTilde(path)
        // Scan paths are already absolute and free of "."/".." components. Standardizing them again
        // through URL is pure overhead, so take the literal route when the shape is safe.
        if expanded.hasPrefix("/"), expanded.count > 1, !expanded.contains("//"),
           !expanded.contains("/./"), !expanded.contains("/../"),
           !expanded.hasSuffix("/"), !expanded.hasSuffix("/."), !expanded.hasSuffix("/.."),
           let slash = expanded.lastIndex(of: "/") {
            let last = String(expanded[expanded.index(after: slash)...])
            let parentPath = slash == expanded.startIndex ? "/" : String(expanded[..<slash])
            let parent = resolved(parentPath, cache: cache)
            return normalizeAlias(parent == "/" ? "/" + last : parent + "/" + last)
        }

        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        // The root has no parent; joining its last component would produce "//".
        if url.path == "/" { return normalizeAlias(resolved("/", cache: cache)) }
        let parentURL = url.deletingLastPathComponent()
        let parent = resolved(parentURL.path, cache: cache)
        // `resolvingSymlinksInPath` already normalized the parent; only the alias rewrite and the
        // root join remain, so the full `normalize` would re-standardize every candidate URL.
        return normalizeAlias(parent == "/" ? "/" + url.lastPathComponent : parent + "/" + url.lastPathComponent)
    }

    /// The symlink-resolved, normalized form of a parent directory, memoized per scan when asked.
    private static func resolved(_ parent: String, cache: ParentResolutionCache?) -> String {
        if let cache {
            return cache.resolve(parent) { URL(fileURLWithPath: parent).resolvingSymlinksInPath().path }
        }
        return URL(fileURLWithPath: parent).resolvingSymlinksInPath().path
    }

    static func normalize(_ path: String) -> String {
        let expanded = expandTilde(path)
        // Glob output and rule paths are absolute and already free of dot components. Avoid the
        // URL round-trip for them; fall back to standardizing anything with a risky shape.
        if expanded.hasPrefix("/"), !expanded.contains("//"),
           !expanded.contains("/./"), !expanded.contains("/../"),
           !expanded.hasSuffix("/."), !expanded.hasSuffix("/.."),
           !expanded.hasSuffix("/./"), !expanded.hasSuffix("/../") {
            var p = expanded
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            return normalizeAlias(p)
        }
        var p = URL(fileURLWithPath: expanded).standardizedFileURL.path
        p = normalizeAlias(p)
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Only the absolute /var and /tmp alias prefixes are rewritten; anything else passes through
    /// untouched. Use this for user-supplied exclusion patterns, where URL standardization is not
    /// an option: it would prefix a relative glob (e.g. `*/some-tool-*`) with the process's
    /// working directory and break the pattern.
    static func normalizeAlias(_ pattern: String) -> String {
        if pattern.hasPrefix("/var/") { return "/private/var/" + pattern.dropFirst("/var/".count) }
        if pattern.hasPrefix("/tmp/") { return "/private/tmp/" + pattern.dropFirst("/tmp/".count) }
        return pattern
    }
}

public func expandTilde(_ path: String) -> String {
    if path == "~" { return MacHelperPaths.home.path }
    if path.hasPrefix("~/") { return MacHelperPaths.home.path + path.dropFirst(1) }
    return path
}

/// Parent symlink resolutions reused within one scan. Paths are checked thousands of times but
/// share a small set of parent directories, and `resolvingSymlinksInPath` is several syscalls.
final class ParentResolutionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved: [String: String] = [:]

    func resolve(_ parent: String, _ compute: () -> String) -> String {
        lock.lock()
        if let cached = resolved[parent] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        resolved[parent] = value
        lock.unlock()
        return value
    }
}

/// Expands a glob (`*`, `?`, `[...]` per component). Never follows the final component's symlink.
public func expandGlob(_ pattern: String) -> [String] {
    var g = glob_t()
    defer { globfree(&g) }
    guard glob(expandTilde(pattern), 0, nil, &g) == 0 else { return [] }
    return (0..<Int(g.gl_pathc)).compactMap { i in g.gl_pathv[i].map { String(cString: $0) } }
}
