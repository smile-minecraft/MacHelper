import CleanEngine
import Foundation
import Testing
@testable import CleanEngine
@testable import MacHelper

private enum BrewUninstallAppFixtures {
    static var root: URL {
        let file = URL(fileURLWithPath: #filePath)
        let worktree = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return worktree.appending(path: "tmp/BrewUninstallAppTests")
    }

    static func temp() throws -> URL {
        let url = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func app(in caskroom: URL) throws -> InstalledApp {
        let artifact = caskroom.appending(path: "brew-fixture/1.0/Brew Fixture.app")
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
        return InstalledApp(name: "Brew Fixture", bundleID: "com.example.brewfixture", version: "1.0",
                            path: artifact.path, size: 100, isAppStore: false, lastUsed: nil,
                            isRunning: false, teamID: nil, protectedReason: nil)
    }

    static func plan(for app: InstalledApp) -> UninstallPlan {
        UninstallPlan(schemaVersion: 1, app: app, items: [
            UninstallItem(path: app.path, kind: .appBundle, size: app.size, selected: true, evidence: .homebrew)
        ], systemItems: [], kept: [])
    }

    static func client(caskroom: URL) -> HomebrewCaskClient {
        HomebrewCaskClient(brew: "/nonexistent/brew", caskroomRoot: caskroom)
    }
}

private final class BrewUninstallExecutorRecorder: @unchecked Sendable {
    struct Call: Equatable {
        let usedHomebrew: Bool
        let zap: Bool
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(usedHomebrew: Bool, zap: Bool) {
        lock.lock()
        recorded.append(Call(usedHomebrew: usedHomebrew, zap: zap))
        lock.unlock()
    }
}

@Suite(.serialized) @MainActor struct BrewUninstallModelTests {
    @Test func selectedAppShowsItsHomebrewCask() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let model = UninstallModel(
            installedAppsLoader: { [app] },
            planLoader: { app, _, _ in BrewUninstallAppFixtures.plan(for: app) },
            helperStatusProvider: { false },
            homebrew: BrewUninstallAppFixtures.client(caskroom: t.appending(path: "Caskroom"))
        )

        await model.loadApps()
        model.selectedAppID = app.id

        #expect(await eventually { !model.loadingPlan && model.homebrewCask != nil })
        #expect(model.homebrewCask?.token == "brew-fixture")
        #expect(model.homebrewCask?.version == "1.0")
    }

    @Test func homebrewFailureKeepsThePlanAndOffersPlainRemoval() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let recorder = BrewUninstallExecutorRecorder()
        let appPath = app.path
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?, Bool) throws -> CleanReport = { plan, client, zap in
            recorder.record(usedHomebrew: client != nil, zap: zap)
            if recorder.calls.count == 1 {
                throw UninstallError.homebrew("Error: Cask 'brew-fixture' is not installed.")
            }
            return CleanReport(schemaVersion: 1, dryRun: false, items: [
                ItemOutcome(path: plan.app.path, source: "homebrew.brew-fixture", bytes: plan.app.size,
                            result: .trashed, message: nil)
            ])
        }
        let model = UninstallModel(
            installedAppsLoader: { [app] },
            planLoader: { app, _, _ in BrewUninstallAppFixtures.plan(for: app) },
            helperStatusProvider: { false },
            homebrew: BrewUninstallAppFixtures.client(caskroom: t.appending(path: "Caskroom")),
            executor: executor
        )

        await model.loadApps()
        model.selectedAppID = app.id
        model.includeUserData = true
        #expect(await eventually { !model.loadingPlan && model.plan != nil })

        await model.uninstall()

        #expect(model.homebrewCask?.token == "brew-fixture")
        #expect(model.homebrewFailure != nil)
        #expect(model.homebrewFailure?.contains("Cask 'brew-fixture' is not installed.") == true)
        #expect(model.plan?.app.path == appPath, "a failed cask removal must leave the plan in place")
        #expect(recorder.calls == [.init(usedHomebrew: true, zap: true)])

        await model.removeWithoutHomebrew()

        #expect(recorder.calls == [.init(usedHomebrew: true, zap: true),
                                   .init(usedHomebrew: false, zap: true)],
                "the fallback runs the same plan without asking Homebrew again")
        #expect(model.homebrewFailure == nil)
        #expect(model.selectedAppID == nil, "a successful fallback uninstalls the app")
    }
}
