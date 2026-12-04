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

    static func plan(for app: InstalledApp, extra: [UninstallItem] = []) -> UninstallPlan {
        var items = [UninstallItem(path: app.path, kind: .appBundle, size: app.size, selected: true, evidence: .homebrew)]
        items += extra
        return UninstallPlan(schemaVersion: 1, app: app, items: items, systemItems: [], kept: [])
    }

    static func client(caskroom: URL) -> HomebrewCaskClient {
        HomebrewCaskClient(brew: "/nonexistent/brew", caskroomRoot: caskroom)
    }

    static func report(_ plan: UninstallPlan, result: ItemOutcome.Result = .deleted) -> CleanReport {
        CleanReport(schemaVersion: 1, dryRun: false, items: [
            ItemOutcome(path: plan.app.path, source: "homebrew.brew-fixture", bytes: plan.app.size,
                        result: result, message: nil)
        ])
    }

    static func leftover(_ name: String, in root: URL) throws -> UninstallItem {
        let url = root.appending(path: "Library/Caches/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: 32).write(to: url)
        return UninstallItem(path: url.path, kind: .cache, size: 32, selected: true, evidence: .bundleID)
    }
}

private final class BrewUninstallExecutorRecorder: @unchecked Sendable {
    struct Call: Equatable {
        let usedHomebrew: Bool
        let paths: [String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(usedHomebrew: Bool, paths: [String]) {
        lock.lock()
        recorded.append(Call(usedHomebrew: usedHomebrew, paths: paths))
        lock.unlock()
    }
}

/// Holds one removal inside the executor so a test can act while it is still running.
private final class BrewUninstallGate: @unchecked Sendable {
    private let release = DispatchSemaphore(value: 0)
    func waitForRelease() { release.wait() }
    func allowToFinish() { release.signal() }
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
        #expect(model.isUninstalling == false)
    }

    @Test func homebrewFailureKeepsThePlanAndOffersPlainRemoval() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let recorder = BrewUninstallExecutorRecorder()
        let appPath = app.path
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { plan, client in
            recorder.record(usedHomebrew: client != nil, paths: plan.items.map(\.path))
            if recorder.calls.count == 1 {
                throw UninstallError.homebrew("Error: Cask 'brew-fixture' is not installed.")
            }
            return BrewUninstallAppFixtures.report(plan)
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
        #expect(model.message == nil, "a Homebrew failure is the fallback, not the generic message")
        #expect(model.plan?.app.path == appPath, "a failed cask removal must leave the plan in place")
        #expect(recorder.calls == [.init(usedHomebrew: true, paths: [appPath])])
        #expect(model.isUninstalling == false)

        await model.removeWithoutHomebrew()

        #expect(recorder.calls == [.init(usedHomebrew: true, paths: [appPath]),
                                   .init(usedHomebrew: false, paths: [appPath])],
                "the fallback runs the same plan without asking Homebrew again")
        #expect(model.homebrewFailure == nil)
        #expect(model.selectedAppID == nil, "a successful fallback uninstalls the app")
    }

    @Test func runningErrorStaysANormalMessageWithoutHomebrewFallback() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { _, _ in
            throw UninstallError.running("Brew Fixture")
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
        #expect(await eventually { !model.loadingPlan && model.plan != nil && model.homebrewCask != nil })

        await model.uninstall()

        #expect(model.homebrewFailure == nil)
        #expect(model.message?.isEmpty == false)
        #expect(model.message?.contains("running") == true)
        #expect(model.plan != nil, "a running app stays on screen; the page must not offer a Homebrew bypass")
    }

    @Test func aSecondUninstallWhileOneRunsIsIgnored() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let recorder = BrewUninstallExecutorRecorder()
        let gate = BrewUninstallGate()
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { plan, client in
            recorder.record(usedHomebrew: client != nil, paths: plan.items.map(\.path))
            gate.waitForRelease()
            return BrewUninstallAppFixtures.report(plan)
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
        #expect(await eventually { !model.loadingPlan && model.plan != nil })

        let running = Task { await model.uninstall() }
        #expect(await eventually { model.isUninstalling && recorder.calls.count == 1 })
        #expect(model.canUninstallSelected == false, "the buttons and the Delete key stay off while it runs")

        await model.uninstall()

        #expect(recorder.calls.count == 1, "a second click cannot start another removal")
        gate.allowToFinish()
        await running.value
        #expect(model.isUninstalling == false)
    }

    @Test func aLateAnswerForAnotherAppIsDropped() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let first = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let second = try BrewUninstallAppFixtures.app(in: t.appending(path: "OtherCaskroom"))
        let recorder = BrewUninstallExecutorRecorder()
        let gate = BrewUninstallGate()
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { plan, client in
            recorder.record(usedHomebrew: client != nil, paths: plan.items.map(\.path))
            gate.waitForRelease()
            return BrewUninstallAppFixtures.report(plan)
        }
        let model = UninstallModel(
            installedAppsLoader: { [first, second] },
            planLoader: { app, _, _ in BrewUninstallAppFixtures.plan(for: app) },
            helperStatusProvider: { false },
            homebrew: BrewUninstallAppFixtures.client(caskroom: t.appending(path: "Caskroom")),
            executor: executor
        )

        await model.loadApps()
        model.selectedAppID = first.id
        #expect(await eventually { !model.loadingPlan && model.plan != nil })

        let running = Task { await model.uninstall() }
        #expect(await eventually { model.isUninstalling && recorder.calls.count == 1 })

        model.selectedAppID = second.id
        gate.allowToFinish()
        await running.value

        #expect(model.message == nil, "a late result for the first app must not be shown on the second")
        #expect(model.selectedAppID == second.id)

        // The second app is untouched: no removal was ever started for it.
        #expect(model.isUninstalling == false)
    }

    @Test func theFallbackDropsPathsThatAreAlreadyGone() async throws {
        let t = try BrewUninstallAppFixtures.temp()
        let app = try BrewUninstallAppFixtures.app(in: t.appending(path: "Caskroom"))
        let kept = try BrewUninstallAppFixtures.leftover("kept", in: t)
        let gone = try BrewUninstallAppFixtures.leftover("gone", in: t)
        let recorder = BrewUninstallExecutorRecorder()
        let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { plan, client in
            recorder.record(usedHomebrew: client != nil, paths: plan.items.map(\.path))
            if recorder.calls.count == 1 {
                // brew deleted part of the plan before it failed.
                throw UninstallError.homebrew("Error: brew uninstall --cask brew-fixture failed halfway.")
            }
            return BrewUninstallAppFixtures.report(plan)
        }
        let model = UninstallModel(
            installedAppsLoader: { [app] },
            planLoader: { app, _, _ in BrewUninstallAppFixtures.plan(for: app, extra: [kept, gone]) },
            helperStatusProvider: { false },
            homebrew: BrewUninstallAppFixtures.client(caskroom: t.appending(path: "Caskroom")),
            executor: executor
        )

        await model.loadApps()
        model.selectedAppID = app.id
        #expect(await eventually { !model.loadingPlan && model.plan != nil })

        await model.uninstall()
        #expect(model.homebrewFailure != nil)

        try FileManager.default.removeItem(atPath: gone.path)
        await model.removeWithoutHomebrew()

        let fallback = recorder.calls.last
        #expect(fallback?.usedHomebrew == false)
        #expect(fallback?.paths.contains(gone.path) == false,
                "a path brew already deleted is not handed to the normal removal")
        #expect(fallback?.paths.contains(kept.path) == true)
        #expect(model.homebrewFailure == nil)
    }
}
