import AppKit
import CleanEngine
import Foundation
import Observation

@MainActor
@Observable
final class UninstallModel {
    enum Tab: String, CaseIterable, Identifiable { case apps, orphans; var id: String { rawValue } }
    enum Sort: String, CaseIterable, Identifiable { case name, size, lastUsed; var id: String { rawValue } }

    /// The app list barely changes while the window is open; reuse a recent scan and refresh
    /// it in the background after this age. Reading every bundle's size is the expensive part.
    static let appsMaxAge: TimeInterval = 120

    var tab: Tab = .apps { didSet { dropNotice = nil } }
    var sort: Sort = .name
    var search = "" { didSet { dropNotice = nil } }
    private(set) var apps: [InstalledApp] = []
    /// False until the first installed-app scan finishes, so the list pane can start on the
    /// spinner instead of flashing an empty list for one frame before `.task` runs.
    private(set) var hasLoadedApps = false
    private(set) var loadingApps = false
    /// True while the old list stays on screen and a newer one is being read.
    private(set) var refreshingApps = false
    @ObservationIgnored private var appsLoadedAt: Date?
    @ObservationIgnored private let installedAppsLoader: @Sendable () -> [InstalledApp]
    @ObservationIgnored private let planLoader: @Sendable (InstalledApp, Bool, [InstalledApp]) -> UninstallPlan
    @ObservationIgnored private let helperStatusProvider: @MainActor () -> Bool
    /// Distinguishes plan reads, so a slow read of an app the page has left cannot replace the
    /// plan of the app on screen.
    @ObservationIgnored private var planGeneration = 0
    var selectedAppID: InstalledApp.ID? {
        didSet {
            dropNotice = nil
            guard selectedAppID != oldValue else { return }
            // A plan belongs to one app. Drop the previous one and enter the loading state
            // synchronously as the selection changes, so the app just picked never shows another
            // app's sizes or flashes a blank frame before its own plan task starts.
            planGeneration += 1
            let generation = planGeneration
            message = nil
            homebrewCask = nil
            homebrewFailure = nil
            plan = nil
            guard let app = selectedApp else {
                loadingPlan = false
                return
            }
            loadingPlan = true
            Task { await loadPlan(for: app, generation: generation) }
        }
    }
    private(set) var plan: UninstallPlan?
    private(set) var loadingPlan = false
    /// The cask that installed the selected app, when Homebrew manages it.
    private(set) var homebrewCask: HomebrewCask?
    /// The last Homebrew removal error, kept so the page can offer a normal removal instead.
    private(set) var homebrewFailure: String?
    var includeUserData = false { didSet { applyUserDataChoice() } }
    private(set) var message: String?
    /// System-level leftovers to move with the Helper. Starts with the ones named after the bundle ID.
    var systemSelection: Set<String> = []
    private(set) var helperEnabled = false

    private(set) var orphans: [UninstallItem]?
    private(set) var loadingOrphans = false
    /// Single-flight guard for removing selected orphans: the batch runs detached, so a
    /// second tap must not queue another pass over the same selection.
    private(set) var isRemovingOrphans = false
    /// True while a removal runs. The buttons and the Delete key stay off until it ends, and a
    /// late answer for an app the page has left is dropped instead of landing on another row.
    private(set) var isUninstalling = false
    @ObservationIgnored private let homebrew: HomebrewCaskClient
    @ObservationIgnored private let executor: @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport

    init(
        installedAppsLoader: @escaping @Sendable () -> [InstalledApp] = { AppUninstaller.installedApps() },
        planLoader: @escaping @Sendable (InstalledApp, Bool, [InstalledApp]) -> UninstallPlan = { app, includeUserData, others in
            AppUninstaller.plan(for: app, includeUserData: includeUserData, otherApps: others)
        },
        helperStatusProvider: @escaping @MainActor () -> Bool = { HelperClient.shared.status == .enabled },
        homebrew: HomebrewCaskClient = .system,
        executor: @escaping @Sendable (UninstallPlan, HomebrewCaskClient?) throws -> CleanReport = { plan, homebrew in
            // NSWorkspace.recycle moves the bundle like Finder does, asking for an administrator
            // password when the app is owned by root (App Store apps).
            try AppUninstaller.execute(plan, dryRun: false, removeBundle: { url in
                let sem = DispatchSemaphore(value: 0)
                let box = ErrorBox()
                NSWorkspace.shared.recycle([url]) { _, error in
                    box.error = error
                    sem.signal()
                }
                sem.wait()
                if let error = box.error { throw error }
            }, homebrew: homebrew)
        }
    ) {
        self.installedAppsLoader = installedAppsLoader
        self.planLoader = planLoader
        self.helperStatusProvider = helperStatusProvider
        self.homebrew = homebrew
        self.executor = executor
    }

    var selectedApp: InstalledApp? { apps.first { $0.id == selectedAppID } }

    /// The condition that enables the Uninstall button for the selected app. The Delete key asks
    /// the same question, so it never opens the confirmation for an app the button would skip.
    var canUninstallSelected: Bool {
        guard !loadingPlan, !isUninstalling, let app = selectedApp, let plan, plan.app.id == app.id else {
            return false
        }
        return app.canUninstall && !app.isRunning && plan.selectedSize > 0
    }

    /// An explanation shown under the tabs when a dropped bundle can't be opened. The next drop,
    /// app or tab choice, search or reload clears it, so it never stays in the way.
    private(set) var dropNotice: String?

    var visibleApps: [InstalledApp] {
        let filtered = search.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search)
        }
        switch sort {
        case .name: return filtered
        case .size: return filtered.sorted { $0.size > $1.size }
        case .lastUsed: return filtered.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    // MARK: Loading

    func loadApps(forceRefresh: Bool = false) async {
        dropNotice = nil
        guard !loadingApps, !refreshingApps else { return }
        if !forceRefresh, !apps.isEmpty {
            PageLoadProbe.mark(.uninstall, "cache")
            PageLoadProbe.mark(.uninstall, "apps")
            if let at = appsLoadedAt, Date().timeIntervalSince(at) < Self.appsMaxAge { return }
            refreshingApps = true
        } else {
            loadingApps = true
        }
        defer {
            loadingApps = false
            refreshingApps = false
        }
        apps = await Task.detached(priority: .userInitiated) { [installedAppsLoader] in
            installedAppsLoader()
        }.value
        hasLoadedApps = true
        appsLoadedAt = Date()
        PageLoadProbe.mark(.uninstall, "apps")
        PageLoadProbe.mark(.uninstall, "refresh")
    }

    /// Opens the app a bundle was dropped for and returns whether the drop was taken. Only a row of
    /// the installed list is selected: a copy of an installed app (the same bundle ID, another
    /// folder) opens the installed app, which owns that bundle and those leftovers. A bundle whose
    /// app isn't installed is not added to the list — everything here is uninstalled from the
    /// Applications folders — and the page says why instead.
    func handleDrop(_ url: URL) -> Bool {
        dropNotice = nil
        guard !apps.isEmpty else {
            // The first read of the app list is still running. Answer once the rows are there, so
            // an installed app dropped right after the page opens isn't turned away.
            Task {
                await loadApps()
                if !apps.isEmpty { takeDrop(url) }
            }
            return true
        }
        return takeDrop(url)
    }

    /// Selects the installed row the bundle stands for, or explains where the bundle has to be.
    @discardableResult
    private func takeDrop(_ url: URL) -> Bool {
        guard let app = AppUninstaller.installedApp(forDroppedBundle: url, in: apps) else {
            let path = url.standardizedFileURL.path
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            dropNotice = String(localized: "MacHelper uninstalls apps from the Applications folders. Move \(name) there first.")
            return false
        }
        selectForDrop(app)
        return true
    }

    private func selectForDrop(_ app: InstalledApp) {
        tab = .apps
        search = ""
        selectedAppID = app.id
    }

    private func loadPlan() async {
        message = nil
        homebrewFailure = nil
        planGeneration += 1
        let generation = planGeneration
        guard let app = selectedApp else {
            plan = nil
            loadingPlan = false
            return
        }
        loadingPlan = true
        await loadPlan(for: app, generation: generation)
    }

    private func loadPlan(for app: InstalledApp, generation: Int) async {
        let others = apps
        let withData = includeUserData
        let loader = planLoader
        let homebrew = self.homebrew
        let (p, cask) = await Task.detached(priority: .userInitiated) {
            (loader(app, withData, others), homebrew.managedCask(forAppAt: app.path))
        }.value
        // Only the newest request owns the plan and the spinner: an older one finishing late would
        // otherwise leave the page spinning for good (or show another app's leftovers).
        guard planGeneration == generation, selectedAppID == app.id else { return }
        plan = p
        homebrewCask = cask
        helperEnabled = helperStatusProvider()
        systemSelection = helperEnabled ? Set(p.systemItems.filter { Self.isStrongSystemMatch($0, bundleID: app.bundleID) }) : []
        loadingPlan = false
    }

    func loadOrphans() async {
        guard !loadingOrphans else { return }
        loadingOrphans = true
        let installed = apps
        orphans = await Task.detached(priority: .userInitiated) {
            AppUninstaller.orphans(installed: installed.isEmpty ? AppUninstaller.installedApps(measureSizes: false) : installed)
        }.value
        loadingOrphans = false
    }

    // MARK: Selection

    func toggle(_ item: UninstallItem) {
        guard let i = plan?.items.firstIndex(of: item) else { return }
        plan!.items[i].selected.toggle()
    }

    func toggleOrphan(_ item: UninstallItem) {
        guard let i = orphans?.firstIndex(of: item) else { return }
        orphans![i].selected.toggle()
    }

    private func applyUserDataChoice() {
        guard plan != nil else { return }
        for i in plan!.items.indices where plan!.items[i].followsUserData {
            plan!.items[i].selected = includeUserData
        }
    }

    /// The bundle ID appears in the item's own name: clearly this app's. Name-only matches stay unchecked.
    nonisolated static func isStrongSystemMatch(_ path: String, bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        return (path as NSString).lastPathComponent.lowercased().contains(bundleID.lowercased())
    }

    func toggleSystem(_ path: String) {
        if systemSelection.contains(path) { systemSelection.remove(path) } else { systemSelection.insert(path) }
    }

    var selectedOrphanBytes: UInt64 { orphans?.filter(\.selected).reduce(0) { $0 + $1.size } ?? 0 }

    // MARK: Actions

    func quitApp() async {
        guard let app = selectedApp else { return }
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) { running.terminate() }
        try? await Task.sleep(for: .seconds(2))
        await loadApps(forceRefresh: true)
        await loadPlan()
    }

    func uninstall(useHomebrew: Bool = true) async {
        guard !isUninstalling, let plan else { return }
        let appID = plan.app.id
        let client = useHomebrew ? homebrew : nil
        isUninstalling = true
        homebrewFailure = nil
        defer { isUninstalling = false }
        let report: CleanReport
        do {
            report = try await Task.detached(priority: .userInitiated) { [executor] in
                try executor(plan, client)
            }.value
        } catch {
            // The page moved to another app while the removal ran: this error belongs to that app.
            guard selectedAppID == appID else { return }
            // Only a Homebrew failure may offer the non-Homebrew removal. A running or protected
            // app failed before brew ran, and sending the user around Homebrew would skip that check.
            if useHomebrew, homebrewCask != nil,
               let uninstallError = error as? UninstallError, case .homebrew(let detail) = uninstallError {
                homebrewFailure = String(localized: "Homebrew removal failed: \(detail)")
            } else {
                message = "\(error)"
            }
            return
        }
        // Everything below describes this app on screen; a late answer for another app is dropped.
        guard selectedAppID == appID else { return }
        var failed = report.items.filter { $0.result == .failed || $0.result == .skipped }.map { $0.message ?? $0.path }
        let systemPaths = plan.systemItems.filter(systemSelection.contains)
        var systemMoved = 0
        if !systemPaths.isEmpty {
            do {
                let result = try await HelperClient.shared.moveSystemLeftovers(systemPaths)
                let source = "uninstall.\(plan.app.bundleID)"
                OperationLog.shared.append(result.items.map {
                    OperationLog.Entry(time: Date(), command: "uninstall", path: $0.path, source: source, bytes: 0,
                                       result: $0.error == nil ? "trashed" : "failed",
                                       message: $0.error ?? $0.trashedAs.map { "Trash: \($0)" })
                })
                systemMoved = result.items.filter { $0.error == nil }.count
                failed += result.items.compactMap(\.error)
            } catch {
                failed.append("\(error)")
            }
        }
        message = failed.isEmpty
            ? String(localized: "Uninstalled \(plan.app.name); \(Fmt.bytes(Int64(clamping: report.trashedBytes))) moved to the Trash.")
                + (systemMoved > 0 ? " " + String(localized: "\(systemMoved) system items moved to the Trash by the Helper.") : "")
            : String(localized: "Some items weren’t processed (\(failed.count)): \(failed.first ?? "")")
        if !report.items.contains(where: { $0.result == .failed && $0.path == plan.app.path }) {
            selectedAppID = nil
            self.plan = nil
            await loadApps(forceRefresh: true)
        }
    }

    /// The fallback offered after a Homebrew failure: the same plan, without asking Homebrew again.
    /// brew may have deleted part of the plan before it failed, so paths that are gone are dropped
    /// instead of being handed to the normal removal and reported as failures.
    func removeWithoutHomebrew() async {
        guard !isUninstalling, let plan else { return }
        var fallback = plan
        fallback.items = plan.items.filter { FileManager.default.fileExists(atPath: $0.path) }
        self.plan = fallback
        await uninstall(useHomebrew: false)
    }

    func removeSelectedOrphans() async {
        guard !isRemovingOrphans, !loadingOrphans, let current = orphans else { return }
        isRemovingOrphans = true
        defer { isRemovingOrphans = false }
        let items = current.filter(\.selected).map { RemovalItem(path: $0.path, source: "orphan", bytes: $0.size, action: .trash) }
        let report = await Task.detached {
            CleanExecutor(safety: AppUninstaller.leftoverSafety).execute(items, dryRun: false, command: "uninstall")
        }.value
        message = String(localized: "Moved to the Trash: \(Fmt.bytes(Int64(clamping: report.trashedBytes)))")
        let removed = Set(report.items.filter { $0.result == .trashed }.map(\.path))
        // Filter the list as it stands now, not the snapshot from when the batch
        // started: orphans loaded or re-selected meanwhile survive the update.
        if let latest = self.orphans {
            self.orphans = latest.filter { !removed.contains($0.path) }
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func icon(for app: InstalledApp) -> NSImage {
        // NSWorkspace keeps its own icon cache; a second one here would grow with every app
        // ever scrolled into view.
        NSWorkspace.shared.icon(forFile: app.path)
    }
}

private final class ErrorBox: @unchecked Sendable {
    var error: Error?
}
