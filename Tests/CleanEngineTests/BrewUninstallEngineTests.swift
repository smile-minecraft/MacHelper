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

    /// A path inside the Applications folder bundle safety allows. Nothing is ever created there:
    /// the safety check only reads the path.
    static var installedBundle: String { MacHelperPaths.home.path + "/Applications/Brew Fixture.app" }

    /// A path the bundle safety refuses (Apple keeps this folder protected). Nothing is created there.
    static var protectedBundle: String { "/Applications/Utilities/Brew Fixture.app" }

    static func temp() throws -> URL {
        let url = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A real executable so the test exercises Process, arguments, signals and environment, not a
    /// mock of them.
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
          stubborn)
            trap '' TERM
            echo "==> Uninstalling Cask brew-fixture"
            sleep 30
            ;;
        esac
        exit 0
        """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    static func plan(appAt appPath: String, bundleAt bundlePath: String? = nil, leftovers: [String] = []) -> UninstallPlan {
        // In production the installed path (what bundle safety reads) and the cask artifact
        // (what detection matches) are the same file. The fixture splits them so a test can keep
        // its app inside the temp folder and still be allowed, or point the bundle at a protected
        // folder without writing there.
        let app = InstalledApp(name: "Brew Fixture", bundleID: "com.example.brewfixture", version: "1.0",
                               path: appPath, size: 100, isAppStore: false, lastUsed: nil,
                               isRunning: false, teamID: nil, protectedReason: nil)
        var items = [UninstallItem(path: bundlePath ?? appPath, kind: .appBundle, size: 100, selected: true,
                                   evidence: .homebrew)]
        for leftover in leftovers {
            items.append(UninstallItem(path: leftover, kind: .cache, size: 10, selected: true, evidence: .bundleID))
        }
        return UninstallPlan(schemaVersion: 1, app: app, items: items, systemItems: [], kept: [])
    }

    static func write(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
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

        let report = try AppUninstaller.execute(
            BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.installedBundle),
            dryRun: false, permanent: true, removeBundle: { remover.record($0) }, homebrew: client)

        #expect(BrewUninstallFixtures.logLines(log).contains("uninstall --cask brew-fixture"))
        #expect(BrewUninstallFixtures.logLines(log).contains("NO_AUTO_UPDATE=1"))
        #expect(remover.calls.isEmpty, "Homebrew owns the bundle; MacHelper must not delete it")
        #expect(report.items.last?.result == .deleted, "brew uninstall --cask deletes the app instead of moving it to the Trash")
        #expect(FileManager.default.fileExists(atPath: artifact.path), "the fake brew does not remove files")
    }

    @Test func caskRemovalNeverZapsAndLeavesSelectedLeftoversVisible() throws {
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
            BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.installedBundle,
                                       leftovers: [leftover.path]),
            dryRun: false, permanent: true, removeBundle: { remover.record($0) }, homebrew: client)

        #expect(BrewUninstallFixtures.logLines(log).contains("uninstall --cask brew-fixture"))
        #expect(!BrewUninstallFixtures.logLines(log).contains { $0.contains("--zap") },
                "--zap would delete whatever the cask lists, including items the person unchecked")
        #expect(remover.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: leftover.path),
                "the leftovers stay for MacHelper's own removal")
        #expect(report.items.contains { $0.path == leftover.path && $0.result == .skipped },
                "a leftover outside a cleanup area is reported, not silently dropped")
        #expect(report.items.contains { $0.path == BrewUninstallFixtures.installedBundle && $0.result == .deleted })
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
                BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.installedBundle,
                                           leftovers: [leftover.path]),
                dryRun: false, permanent: true, removeBundle: { remover.record($0) }, homebrew: client)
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

    @Test func brewTimeoutIsReportedAsTimeoutAndTheCommandIsKilled() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let leftover = t.appending(path: "Library/Caches/com.example.brewfixture")
        try BrewUninstallFixtures.write(Data(repeating: 7, count: 64), at: leftover)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        // The fake brew prints a progress line and then ignores SIGTERM, so only a SIGKILL ends it.
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "stubborn", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 1, killGrace: 0.5)
        let remover = BrewUninstallRemover()

        let started = Date()
        do {
            _ = try AppUninstaller.execute(
                BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.installedBundle,
                                           leftovers: [leftover.path]),
                dryRun: false, permanent: true, removeBundle: { remover.record($0) }, homebrew: client)
            Issue.record("a timed-out brew uninstall must throw")
        } catch let error as UninstallError {
            guard case .homebrew(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            // brew prints progress lines, so a message built only from its output would hide the timeout.
            #expect(detail.contains("timed out after 1 s"), "detail: \(detail)")
            #expect(detail.contains("Uninstalling Cask brew-fixture"), "the last line stays readable: \(detail)")
        }
        #expect(Date().timeIntervalSince(started) < 5, "the command is killed after the grace period instead of running on")
        #expect(remover.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: artifact.path))
        #expect(FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func safetyGateKeepsBrewAwayFromAProtectedBundle() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()

        let report = try AppUninstaller.execute(
            BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.protectedBundle),
            dryRun: false, permanent: true, removeBundle: { remover.record($0) }, homebrew: client)

        #expect(BrewUninstallFixtures.logLines(log).isEmpty,
                "a bundle the safety rules refuse is never handed to Homebrew")
        #expect(remover.calls.isEmpty)
        #expect(report.items.allSatisfy { $0.result == .skipped })
        #expect(report.items.first?.message?.hasPrefix("safety") == true)
        #expect(FileManager.default.fileExists(atPath: artifact.path))
    }

    @Test func dryRunPreviewsWithoutRunningBrew() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom, timeout: 5)
        let remover = BrewUninstallRemover()

        let report = try AppUninstaller.execute(
            BrewUninstallFixtures.plan(appAt: artifact.path, bundleAt: BrewUninstallFixtures.installedBundle),
            dryRun: true, removeBundle: { remover.record($0) }, homebrew: client)

        #expect(BrewUninstallFixtures.logLines(log).isEmpty, "a preview never runs brew")
        #expect(remover.calls.isEmpty)
        #expect(!report.items.contains { $0.result == .deleted }, "nothing was deleted")
    }

    @Test func detectionFollowsAnApplicationsSymlinkToTheCaskroom() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let applications = t.appending(path: "Applications")
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let linked = applications.appending(path: "Brew Fixture.app")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: artifact)
        let client = HomebrewCaskClient(brew: "/nonexistent/brew", caskroomRoot: caskroom)

        let cask = try #require(client.managedCask(forAppAt: linked.path))
        #expect(cask.token == "brew-fixture")
        #expect(cask.version == "1.0")
        #expect(cask.artifactPath == artifact.path)

        // A second copy with the same name is a different file, so it must not claim the cask.
        let copy = applications.appending(path: "Copy/Brew Fixture.app")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        #expect(client.managedCask(forAppAt: copy.path) == nil)
    }

    @Test func detectionFindsAnArtifactNestedBelowTheVersion() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let artifact = caskroom.appending(path: "brew-fixture/1.0/apps/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        let client = HomebrewCaskClient(brew: "/nonexistent/brew", caskroomRoot: caskroom)

        let cask = try #require(client.managedCask(forAppAt: artifact.path),
                                "some casks stage their app one folder below the version")
        #expect(cask.token == "brew-fixture")
        #expect(cask.stagedApps == ["Brew Fixture.app"])
    }

    @Test func aCaskStagingSeveralAppsReportsAllOfThem() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let first = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        let second = caskroom.appending(path: "brew-fixture/1.0/Brew Helper.app")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let client = HomebrewCaskClient(brew: "/nonexistent/brew", caskroomRoot: caskroom)

        let cask = try #require(client.managedCask(forAppAt: first.path))
        #expect(cask.stagedApps.sorted() == ["Brew Fixture.app", "Brew Helper.app"],
                "the confirmation says Homebrew removes the other apps too")
    }

    @Test func detectionCoversBothHomebrewPrefixes() {
        #expect(HomebrewCaskClient.caskroomRoot(for: "/opt/homebrew/bin/brew")?.path == "/opt/homebrew/Caskroom")
        #expect(HomebrewCaskClient.caskroomRoot(for: "/usr/local/bin/brew")?.path == "/usr/local/Caskroom")
        #expect(HomebrewCaskClient.caskroomRoot(for: "/tmp/fake/brew") == nil,
                "an unknown prefix needs an explicit Caskroom")
        #expect(HomebrewCaskClient.caskroomRoot(for: nil) == nil)
    }

    @Test func anInvalidTokenIsNeverRun() throws {
        let t = try BrewUninstallFixtures.temp()
        let caskroom = t.appending(path: "Caskroom")
        let dotted = caskroom.appending(path: "../Brew Fixture.app")
        try FileManager.default.createDirectory(at: dotted, withIntermediateDirectories: true)
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "ok", log: log)
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: caskroom)

        #expect(client.managedCask(forAppAt: dotted.path) == nil,
                "a token that would turn into a path is not a cask")
        do {
            try client.uninstall(HomebrewCask(token: "../evil", version: "1.0", artifactPath: dotted.path))
            Issue.record("an invalid token must be refused before brew runs")
        } catch let error as HomebrewCaskError {
            #expect(error == .invalidToken("../evil"))
        }
        #expect(BrewUninstallFixtures.logLines(log).isEmpty)
    }

    @Test func aCommandThatExitsAtOnceIsNotReportedAsATimeout() throws {
        let t = try BrewUninstallFixtures.temp()
        let log = t.appending(path: "brew.log")
        try Data().write(to: log)
        let brew = try BrewUninstallFixtures.brew(at: t.appending(path: "brew"), mode: "fail", log: log)
        // A long limit: only a command that is really waited on can reach it.
        let client = HomebrewCaskClient(brew: brew, caskroomRoot: t.appending(path: "Caskroom"), timeout: 60)
        let cask = HomebrewCask(token: "brew-fixture", version: "1.0", artifactPath: t.path)

        let started = Date()
        do {
            _ = try client.uninstall(cask)
            Issue.record("an immediately failing brew must throw")
        } catch let error as HomebrewCaskError {
            guard case .failed(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(Date().timeIntervalSince(started) < 2,
                    "the exit ends the wait; it must not run to the 60 s limit")
            #expect(!detail.contains("timed out"), "detail: \(detail)")
            #expect(!detail.contains("signal"), "detail: \(detail)")
            #expect(detail.contains("Cask 'brew-fixture' is not installed."), "detail: \(detail)")
        }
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
        let appPath = MacHelperPaths.home.path + "/Applications/Brew Fixture.app"

        _ = try AppUninstaller.execute(BrewUninstallFixtures.plan(appAt: appPath),
                                       dryRun: false, removeBundle: { remover.record($0) },
                                       homebrew: client)

        #expect(remover.calls == [appPath])
        #expect(BrewUninstallFixtures.logLines(log).isEmpty, "a plain app never runs brew")
    }
}
