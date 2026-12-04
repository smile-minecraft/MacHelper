import Darwin
import Foundation
import Testing
@testable import CleanEngine

private enum BrewUninstallFixtures {
    /// All test files and scripts stay inside this checkout's ignored `tmp/` folder.
    static var root: URL {
        let file = URL(fileURLWithPath: #filePath)
        let worktree = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return worktree.appending(path: "tmp/BrewUninstallTests")
    }

    static func temp() throws -> URL {
        let url = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A real executable so the test exercises Process, arguments and environment, not a mock of them.
    static func brew(at url: URL, mode: String, log: URL) throws -> String {
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        printf 'NO_AUTO_UPDATE=%s\\n' "${HOMEBREW_NO_AUTO_UPDATE:-}" >> '\(log.path)'
        case '\(mode)' in
          fail)
            echo "Error: Cask 'brew-fixture' is not installed." >&2
            exit 1
            ;;
          timeout)
            sleep 5
            ;;
        esac
        exit 0
        """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    static func plan(appPath: String, leftover: String? = nil) -> UninstallPlan {
        let app = InstalledApp(name: "Brew Fixture", bundleID: "com.example.brewfixture", version: "1.0",
                               path: appPath, size: 100, isAppStore: false, lastUsed: nil,
                               isRunning: false, teamID: nil, protectedReason: nil)
        var items = [UninstallItem(path: appPath, kind: .appBundle, size: 100, selected: true,
                                   evidence: .homebrew)]
        if let leftover {
            items.append(UninstallItem(path: leftover, kind: .cache, size: 10, selected: true,
                                       evidence: .bundleID))
        }
        return UninstallPlan(schemaVersion: 1, app: app, items: items, systemItems: [], kept: [])
    }

    static func write(_ text: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url)
    }

    static func logLines(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }
}

/// Counts direct bundle removals without touching the filesystem.
private final class BrewUninstallRemover: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ url: URL) {
        lock.lock()
        recorded.append(url.path)
        lock.unlock()
    }
}

@Suite(.serialized) struct BrewUninstallEngineTests {
    @Test func homebrewManagedAppRunsCaskUninstallInsteadOfDeletingBundle() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()

        let report = try AppUninstaller.execute(BrewUninstallFixtures.plan(appPath: artifact.path),
                                                dryRun: false, permanent: true,
                                                removeBundle: { remover.record($0) },
                                                homebrew: client)

        #expect(BrewUninstallFixtures.logLines(log).contains("uninstall --cask brew-fixture"))
        #expect(BrewUninstallFixtures.logLines(log).contains("NO_AUTO_UPDATE=1"))
        #expect(remover.calls.isEmpty, "Homebrew owns the bundle; MacHelper must not delete it")
        #expect(report.items.last?.result == .trashed)
        #expect(FileManager.default.fileExists(atPath: artifact.path), "the fake brew does not remove files")
    }

    @Test func deepCleanupAddsZapAndStillRemovesLeftovers() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let leftover = t.appending(path: "Library/Caches/com.example.brewfixture")
        try BrewUninstallFixtures.write(Data(repeating: 7, count: 64), at: leftover)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()

        let report = try AppUninstaller.execute(
            BrewUninstallFixtures.plan(appPath: artifact.path, leftover: leftover.path),
            dryRun: false, permanent: true, removeBundle: { remover.record($0) },
            homebrew: client, zap: true)

        #expect(BrewUninstallFixtures.logLines(log).contains("uninstall --cask --zap brew-fixture"))
        #expect(remover.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: leftover.path),
                "the fake cask left this file for MacHelper's own scan")
        #expect(report.items.contains { $0.path == leftover.path },
                "a leftover the cask did not remove stays in the report; the synthetic test path is outside a real cleanup area")
        #expect(report.items.count == 2)
    }

    @Test func brewFailureThrowsBeforeAnyRemoval() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let leftover = t.appending(path: "Library/Caches/com.example.brewfixture")
        try BrewUninstallFixtures.write(Data(repeating: 7, count: 64), at: leftover)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "fail", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()

        do {
            _ = try AppUninstaller.execute(
                BrewUninstallFixtures.plan(appPath: artifact.path, leftover: leftover.path),
                dryRun: false, permanent: true, removeBundle: { remover.record($0) },
                homebrew: client)
            Issue.record("a failed brew uninstall must throw")
        } catch let error as UninstallError {
            guard case .homebrew(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(detail.contains("Cask 'brew-fixture' is not installed."))
            #expect(error.description.contains("Cask 'brew-fixture' is not installed."))
        }
        #expect(remover.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: artifact.path))
        #expect(FileManager.default.fileExists(atPath: leftover.path), "no half-deleted state on failure")
    }

    @Test func brewTimeoutThrowsBeforeAnyRemoval() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let leftover = t.appending(path: "Library/Caches/com.example.brewfixture")
        try BrewUninstallFixtures.write(Data(repeating: 7, count: 64), at: leftover)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "timeout", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 0.3)
        let remover = BrewUninstallRemover()

        do {
            _ = try AppUninstaller.execute(
                BrewUninstallFixtures.plan(appPath: artifact.path, leftover: leftover.path),
                dryRun: false, permanent: true, removeBundle: { remover.record($0) },
                homebrew: client)
            Issue.record("a timed-out brew uninstall must throw")
        } catch let error as UninstallError {
            guard case .homebrew(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(detail.contains("timed out"))
        }
        #expect(remover.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: artifact.path))
        #expect(FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func nonHomebrewAppStillUsesTheNormalBundleRemoval() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        try FileManager.default.createDirectory(at: caskroom, withIntermediateDirectories: true)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()
        // A path inside ~/Applications passes the existing bundle safety check. No file is created
        // there: the injected remover only records the URL it was asked to move.
        let appPath = MacHelperPaths.home.path + "/Applications/Brew Fixture.app"

        _ = try AppUninstaller.execute(BrewUninstallFixtures.plan(appPath: appPath),
                                       dryRun: false, removeBundle: { remover.record($0) },
                                       homebrew: client)

        #expect(remover.calls == [appPath])
        #expect(BrewUninstallFixtures.logLines(log).isEmpty, "a plain app never runs brew")
    }
}
