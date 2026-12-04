import Darwin
import Foundation

/// A cask that installed an app bundle. The version is the directory under Caskroom, and the
/// artifact is the staged bundle whose resolved path matches the installed app (usually through a
/// symlink in an Applications folder).
public struct HomebrewCask: Codable, Sendable, Equatable {
    public let token: String
    public let version: String
    public let artifactPath: String
    /// Every app bundle staged in this version directory. A cask can install more than one, and
    /// `brew uninstall --cask` removes all of them, so the confirmation has to say so.
    public let stagedApps: [String]

    public init(token: String, version: String, artifactPath: String, stagedApps: [String] = []) {
        self.token = token
        self.version = version
        self.artifactPath = artifactPath
        self.stagedApps = stagedApps
    }

    private enum CodingKeys: String, CodingKey { case token, version, artifactPath, stagedApps }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decode(String.self, forKey: .token)
        version = try container.decode(String.self, forKey: .version)
        artifactPath = try container.decode(String.self, forKey: .artifactPath)
        // A report written before staged apps were listed still decodes.
        stagedApps = try container.decodeIfPresent([String].self, forKey: .stagedApps) ?? []
    }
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
/// executable, the Caskroom root and the timeouts, so no test can reach the person's Homebrew.
///
/// Removal never passes `--zap`: Homebrew would delete cached data the person did not choose, and
/// would do it outside MacHelper's own safety rules. Leftovers stay in place and the caller moves
/// the ones the person selected to the Trash.
public struct HomebrewCaskClient: Sendable {
    public let brew: String?
    public let caskroomRoot: URL?
    public let timeout: TimeInterval
    /// How long a command that ignores SIGTERM gets before it is killed outright.
    public let killGrace: TimeInterval

    public static let system = HomebrewCaskClient()

    init(brew: String? = nil, caskroomRoot: URL? = nil, timeout: TimeInterval = 900,
         killGrace: TimeInterval = 5) {
        let resolved = brew ?? HomebrewUpdates.brew
        self.brew = resolved
        self.caskroomRoot = caskroomRoot ?? Self.caskroomRoot(for: resolved)
        self.timeout = timeout
        self.killGrace = killGrace
    }

    /// Caskroom sits next to the Homebrew executable in both standard prefixes. `brew` may itself
    /// be a symlink, so the resolved path decides. An override that points somewhere else (a fake
    /// brew in a test) must name its Caskroom explicitly.
    static func caskroomRoot(for brew: String?) -> URL? {
        guard let brew else { return nil }
        let candidates = [URL(filePath: brew).resolvingSymlinksInPath().path, brew]
        for path in candidates {
            if path.hasPrefix("/opt/homebrew/") { return URL(filePath: "/opt/homebrew/Caskroom") }
            if path.hasPrefix("/usr/local/") { return URL(filePath: "/usr/local/Caskroom") }
        }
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
        for token in Self.entries(in: root).sorted() where Self.isValidToken(token) {
            let tokenDir = root.appending(path: token)
            for version in Self.entries(in: tokenDir).sorted() where !version.hasPrefix(".") {
                let versionDir = tokenDir.appending(path: version)
                guard Self.isDirectory(versionDir.path) else { continue }
                let apps = Self.appBundles(in: versionDir)
                guard let match = apps.first(where: { Self.resolved($0.path) == wanted }) else { continue }
                return HomebrewCask(token: token, version: version, artifactPath: match.path,
                                    stagedApps: apps.map { ($0.path as NSString).lastPathComponent })
            }
        }
        return nil
    }

    /// `brew uninstall --cask <token>`: Homebrew deletes the app bundle and the Caskroom
    /// registration, and nothing else. A non-zero exit, a signal or a timeout throws before the
    /// caller has deleted anything.
    @discardableResult
    public func uninstall(_ cask: HomebrewCask) throws -> String {
        guard let brew else { throw HomebrewCaskError.brewNotFound }
        guard Self.isValidToken(cask.token) else { throw HomebrewCaskError.invalidToken(cask.token) }
        let command = "brew uninstall --cask \(cask.token)"
        let result = Self.run(brew, ["uninstall", "--cask", cask.token],
                              timeout: timeout, killGrace: killGrace)
        guard result.status == 0, result.signal == nil, result.timedOut == nil else {
            throw HomebrewCaskError.failed(Self.failureText(command, result))
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Reading the Caskroom

    private static func entries(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    /// `.app` bundles staged in this directory. Casks normally put them at the top level, and some
    /// nest them one folder deeper (`<version>/apps/X.app`); two levels covers every layout in the
    /// Homebrew repository without walking a deep tree on each preview.
    private static func appBundles(in directory: URL, depth: Int = 0) -> [URL] {
        var found: [URL] = []
        for name in entries(in: directory).sorted() where !name.hasPrefix(".") {
            let path = directory.appending(path: name)
            if name.hasSuffix(".app") {
                found.append(path)
            } else if depth < 1, isDirectory(path.path) {
                found += appBundles(in: path, depth: depth + 1)
            }
        }
        return found
    }

    private static func resolved(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: Running brew

    struct RunResult: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
        /// The signal that killed the command, when it did not exit on its own.
        let signal: Int32?
        /// The timeout that expired and ended the command, when one did.
        let timedOut: TimeInterval?

        /// The last line the command printed, kept whole: brew reports the reason on its last line.
        var lastLine: String {
            let text = stderr.isEmpty ? stdout : stderr
            return text.split(whereSeparator: \.isNewline)
                .last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        }
    }

    /// Why the command failed. A timeout is reported first: brew prints progress lines while it
    /// works, so reading only its output would turn a timeout into an ordinary failure and hide
    /// that MacHelper gave up on it.
    static func failureText(_ command: String, _ result: RunResult) -> String {
        let detail = result.lastLine
        if let timedOut = result.timedOut {
            let head = "\(command) timed out after \(Int(timedOut.rounded())) s"
            return detail.isEmpty ? head : "\(head): \(detail)"
        }
        if let signal = result.signal {
            let head = "\(command) was terminated by signal \(signal)"
            return detail.isEmpty ? head : "\(head): \(detail)"
        }
        return detail.isEmpty ? "\(command) exited with status \(result.status) and printed nothing" : detail
    }

    /// Collects a child's output from both pipes without blocking on an EOF a helper of the child
    /// may hold open for its whole lifetime.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()

        func appendOut(_ data: Data) {
            lock.lock()
            out.append(data)
            lock.unlock()
        }

        func appendErr(_ data: Data) {
            lock.lock()
            err.append(data)
            lock.unlock()
        }

        var stdout: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: out, as: UTF8.self)
        }

        var stderr: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: err, as: UTF8.self)
        }
    }

    /// Runs one cask command. A command past its timeout is asked to stop with SIGTERM, and killed
    /// outright when it still ignores that after `killGrace`: a stuck `brew` must not keep running
    /// once the window has already given up on it.
    static func run(_ tool: String, _ args: [String], timeout: TimeInterval,
                    killGrace: TimeInterval) -> RunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_COLOR"] = "1"
        environment["NONINTERACTIVE"] = "1"
        // The app has no PATH of a login shell; Homebrew and the tools casks call need these.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let output = Output()
        let outClosed = DispatchSemaphore(value: 0)
        let errClosed = DispatchSemaphore(value: 0)
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                outClosed.signal()
            } else {
                output.appendOut(data)
            }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                errClosed.signal()
            } else {
                output.appendErr(data)
            }
        }

        // Set before the process starts: a command that exits at once can otherwise miss the
        // handler and keep the caller waiting for the whole timeout.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else {
            process.terminationHandler = nil
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            return RunResult(status: -1, stdout: "", stderr: "Couldn’t start \(tool)", signal: nil, timedOut: nil)
        }

        var timedOut: TimeInterval?
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = timeout
            // The command may have exited between the wait and this check, and signalling a pid
            // that is already gone could reach an unrelated process that reused it.
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + killGrace) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                // Bounded: a child that survives even SIGKILL must not hang the caller forever.
                if exited.wait(timeout: .now() + 5) == .timedOut {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    return RunResult(status: -1, stdout: output.stdout, stderr: output.stderr,
                                     signal: nil, timedOut: timedOut)
                }
            }
        }
        process.terminationHandler = nil
        // Give each reader a bounded moment to finish; a helper that inherited the pipe may never
        // close it, and the output collected so far is still worth reporting.
        _ = outClosed.wait(timeout: .now() + 0.5)
        _ = errClosed.wait(timeout: .now() + 0.5)
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil

        return RunResult(status: process.terminationStatus, stdout: output.stdout, stderr: output.stderr,
                         signal: process.terminationReason == .uncaughtSignal ? process.terminationStatus : nil,
                         timedOut: timedOut)
    }
}
