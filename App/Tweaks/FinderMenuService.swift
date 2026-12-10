import AppKit
import Foundation
import Tweaks

/// Performs what the Finder extension's menu items ask for. The extension itself never writes a
/// file, changes the clipboard or starts a process: it sends paths, and every action here is
/// re-validated against the file system first.
@MainActor
enum FinderMenuService {
    /// Actions the extension offers; the one it may not show (or the person disabled) is ignored.
    static func perform(_ request: FinderMenuRequest, settings: TweakSettings) {
        guard settings.isEnabled(.finderContextMenu) else { return }
        guard let valid = FinderMenuRequestRules.validate(request, environment) else {
            FinderHUD.show(String(localized: "The Finder selection is no longer available."))
            return
        }
        switch valid.action {
        case .newFile:
            let newFile = FinderNewFileSettings(settings: settings)
            FinderFileActions.createAndReveal(in: URL(fileURLWithPath: valid.paths[0]), settings: newFile,
                                              template: valid.template)
        case .newFolder:
            let newFile = FinderNewFileSettings(settings: settings)
            FinderFileActions.createFolderAndReveal(in: URL(fileURLWithPath: valid.paths[0]), settings: newFile)
        case .copyPath:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(valid.paths.joined(separator: "\n"), forType: .string)
        case .openTerminal:
            openTerminal(with: valid.paths, settings: settings)
        case .cut:
            cut(valid.paths, moves: settings.isEnabled(.finderCutPaste) && AccessibilityAuthority.isGranted)
        }
    }

    /// The disk checks behind validation. Injected into the pure rules so both use one definition
    /// of "exists", "is a folder" and "can be written to".
    static var environment: FinderMenuRequestRules.Environment {
        FinderMenuRequestRules.Environment(
            exists: { path in FileManager.default.fileExists(atPath: path) },
            isDirectory: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            isWritableDirectory: { path in
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return false }
                return FileManager.default.isWritableFile(atPath: path)
            },
            // Symlinks are resolved here so a link a person created inside their own folder cannot
            // stand in for the system folder it points at. `resolvingSymlinksInPath` also rewrites
            // /var into /private/var, which the textual alias table already handles.
            canonical: { path in URL(fileURLWithPath: path).resolvingSymlinksInPath().path })
    }

    private static func openTerminal(with paths: [String], settings: TweakSettings) {
        let bundleID = settings.string("terminalBundleID", for: .finderContextMenu)
        let terminal = bundleID.isEmpty ? "com.apple.Terminal" : bundleID
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal) else {
            FinderHUD.show(String(localized: "The terminal app could not be found."))
            return
        }
        let folders = paths.prefix(8).map {
            URL(fileURLWithPath: FinderMenuRequestRules.terminalDirectory(for: $0, isDirectory: isDirectory($0)),
                isDirectory: true)
        }
        NSWorkspace.shared.open(Array(folders), withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Without the keyboard tweak nothing turns the next ⌘V into a move, so the hint says so
    /// instead of promising one.
    private static func cut(_ paths: [String], moves: Bool) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        guard moves else {
            FinderHUD.show(String(localized: "Copied. Turn on Cut and paste files in Finder to move items instead."))
            return
        }
        // The keyboard tweak owns the cut state: arming it is what turns the next ⌘V into ⌥⌘V.
        // The validated paths are exactly what was written to the clipboard, so the badge shows
        // the same items the next paste would move. The persistent hint flows via the display sink.
        TweakEngine.shared.armFinderCut(changeCount: pasteboard.changeCount, paths: paths)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// How the extension's request reaches the app: a `machelper://finder/…` URL.
///
/// The handler is installed while the app is still launching, because a click in Finder's menu is
/// often what launched MacHelper: AppKit hands that URL over before `applicationDidFinishLaunching`,
/// and a handler installed later never sees it. Requests are only acted on once the tweak engine
/// runs (`activate()`); until then they wait, and a diagnostic instance that never starts the engine
/// never answers one.
@MainActor
final class FinderMenuChannel: NSObject {
    static let shared = FinderMenuChannel()

    private var active = false
    /// Requests that arrived before the engine started. Only a few clicks can happen during a launch.
    private var pending: [FinderMenuRequest] = []
    private static let pendingLimit = 8
    /// Requests are identified by the id the extension put in the URL: a second delivery of the same
    /// click (for example when macOS reopens the URL) must not create a second file.
    private var seen: [String: Date] = [:]
    private let duplicateWindow: TimeInterval = 5

    /// Idempotent. Called again when the engine starts, in case anything installed its own URL
    /// handler during launch.
    func install() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handle(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    /// The tweak engine is running: act on what arrived during launch, and on everything after.
    func activate() {
        guard !active else { return }
        active = true
        let waiting = pending
        pending.removeAll()
        for request in waiting { deliver(request) }
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text),
              let request = FinderMenuURL.parse(url) else { return }
        deliver(request)
    }

    func deliver(_ request: FinderMenuRequest) {
        guard active else {
            if pending.count < Self.pendingLimit, !pending.contains(where: { $0.id == request.id }) {
                pending.append(request)
            }
            return
        }
        let now = Date()
        seen = seen.filter { now.timeIntervalSince($0.value) < duplicateWindow }
        guard seen[request.id] == nil else { return }
        seen[request.id] = now
        FinderMenuService.perform(request, settings: TweakStore().load())
    }
}

/// Whether macOS has the Finder extension registered and switched on. Asked from `pluginkit` once
/// in a while: the answer changes only when the person changes it in System Settings.
enum FinderExtensionStatus {
    /// The extension lives inside this app, so its identifier follows the app's.
    static var bundleID: String { (Bundle.main.bundleIdentifier ?? "com.machelper.MacHelper") + ".FinderExtension" }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: (value: Bool?, at: Date)?
    private static let cacheLifetime: TimeInterval = 5

    static func isEnabled() -> Bool? {
        if let cached = lock.withLock({ cache }), Date().timeIntervalSince(cached.at) < cacheLifetime {
            return cached.value
        }
        let value = query()
        lock.withLock { cache = (value, Date()) }
        return value
    }

    private static func query() -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-i", bundleID]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else { return nil }
        for line in output.split(whereSeparator: \.isNewline) where line.contains(bundleID) {
            return line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        }
        // PlugInKit answered and does not know the extension: this build's appex is not registered
        // on this Mac (an older MacHelper without the extension is installed, or it was never
        // opened from the folder it lives in).
        return false
    }
}
