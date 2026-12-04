import Darwin
import Foundation

/// A cask that installed an app bundle. The version is the directory under Caskroom, and the
/// artifact is the staged bundle whose resolved path matches the installed app (usually through a
/// symlink in an Applications folder).
public struct HomebrewCask: Codable, Sendable, Equatable {
    public let token: String
    public let version: String
    public let artifactPath: String
}

public enum HomebrewCaskError: Error, CustomStringConvertible, Equatable, Sendable {
    case brewNotFound
    case invalidToken(String)
    case failed(String)

    public var description: String {
        switch self {
        case .brewNotFound: "Homebrew wasn’t found in /opt/homebrew/bin or /usr/local/bin"
        case .invalidToken(let token): "Refusing to run Homebrew with an invalid cask token \"\(token)\""
        case .failed(let message): message
        }
    }
}

/// Finds the cask behind an installed app and removes it through Homebrew. Detection reads the
/// Caskroom filesystem; removal starts a fixed `brew uninstall --cask` command. Tests inject the
/// executable, the Caskroom root and the runner, so no test can reach the person's Homebrew.
public struct HomebrewCaskClient: Sendable {
    public let brew: String?
    public let caskroomRoot: URL?
    public let timeout: TimeInterval
    private let runner: HomebrewUpdates.HomebrewCommandRunner

    public static let system = HomebrewCaskClient()

    init(brew: String? = nil, caskroomRoot: URL? = nil, timeout: TimeInterval = 900,
         runner: HomebrewUpdates.HomebrewCommandRunner = .system) {
        let resolved = brew ?? HomebrewUpdates.brew
        self.brew = resolved
        self.caskroomRoot = caskroomRoot ?? Self.caskroomRoot(for: resolved)
        self.timeout = timeout
        self.runner = runner
    }

    /// Caskroom sits next to the Homebrew executable in both standard prefixes. An override that
    /// points somewhere else (a fake brew in a test) must name its Caskroom explicitly.
    static func caskroomRoot(for brew: String?) -> URL? {
        guard let brew else { return nil }
        if brew.hasPrefix("/opt/homebrew/") { return URL(filePath: "/opt/homebrew/Caskroom") }
        if brew.hasPrefix("/usr/local/") { return URL(filePath: "/usr/local/Caskroom") }
        return nil
    }

    /// Cask tokens are directory names under Caskroom: lowercase names such as `visual-studio-code`
    /// or `font-sf-pro@2`. A slash or `..` would turn a token into a path, so those are rejected.
    static func isValidToken(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 100, !token.hasPrefix("-"),
              !token.contains("/"), !token.contains("..") else { return false }
        return token.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_.@+").contains($0)
        }
    }

    /// The cask whose staged app bundle is the app at `appPath`, if any. Both paths are resolved
    /// through symlinks so a cask symlink in /Applications and a real staged bundle compare equal;
    /// two distinct copies with the same name never do.
    public func managedCask(forAppAt appPath: String) -> HomebrewCask? {
        guard let root = caskroomRoot, let wanted = Self.resolved(appPath) else { return nil }
        for token in entries(in: root).sorted() where Self.isValidToken(token) {
            let tokenDir = root.appending(path: token)
            for version in entries(in: tokenDir).sorted() where !version.hasPrefix(".") {
                let versionDir = tokenDir.appending(path: version)
                guard Self.isDirectory(versionDir.path) else { continue }
                for artifact in entries(in: versionDir).sorted() where artifact.hasSuffix(".app") {
                    let artifactPath = versionDir.appending(path: artifact).path
                    guard Self.resolved(artifactPath) == wanted else { continue }
                    return HomebrewCask(token: token, version: version, artifactPath: artifactPath)
                }
            }
        }
        return nil
    }

    /// `brew uninstall --cask <token>`, with `--zap` when the user also chose to remove app data.
    /// A non-zero exit, a signal or a timeout throws before the caller has deleted anything.
    @discardableResult
    public func uninstall(_ cask: HomebrewCask, zap: Bool = false) throws -> String {
        guard let brew else { throw HomebrewCaskError.brewNotFound }
        guard Self.isValidToken(cask.token) else { throw HomebrewCaskError.invalidToken(cask.token) }
        var args = ["uninstall", "--cask"]
        if zap { args.append("--zap") }
        args.append(cask.token)
        let result = runner.run(brew, args, timeout, false)
        guard result.status == 0 else {
            throw HomebrewCaskError.failed(result.failureMessage("brew uninstall --cask \(cask.token)"))
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func entries(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private static func resolved(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
