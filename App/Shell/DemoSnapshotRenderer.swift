#if DEBUG
import AppKit
import DiskScan
import SwiftUI

/// Debug aid: `MacHelper --snapshot-demo DIR -AppleLanguages '(en)'` (or `make screenshots`)
/// writes the README screenshots — overview.png, monitor.png, health.png, disk.png, cable.png,
/// panel-cpu.png, panel-power.png and menubar.png — from the synthetic Mac in `DemoData`, then quits.
///
/// Nothing on them comes from the Mac it runs on: there is no sampler, process list, saved scan,
/// history database, Helper call, fan driver or update check in this run (`DemoData.snapshot`
/// switches each of them off), and the app's settings are read but never written. The pages are
/// the production views, drawn into off-screen windows at 2× and the menu bar at 4×.
@MainActor
enum DemoSnapshotRenderer {
    /// The main window's detail column, title bar included (points). Monitor and Health sit side
    /// by side in the README, so they share one taller size that fits all eight monitor charts
    /// and the free space chart.
    private static let pages: [(section: AppSection, file: String, size: CGSize)] = [
        (.overview, "overview", CGSize(width: 860, height: 800)),
        (.monitor, "monitor", CGSize(width: 860, height: 960)),
        (.health, "health", CGSize(width: 860, height: 960)),
        (.disk, "disk", CGSize(width: 860, height: 700)),
        (.cable, "cable", CGSize(width: 860, height: 1570)),
    ]

    /// Menu bar panel pages that read only the synthetic store. The disk and network pages start
    /// their own real samplers (per-process I/O and interface details), so they are not drawn here.
    /// The full page is rendered: in the popover it scrolls, and the README shows the whole page.
    private static let panelSnapshots: [(tab: PanelPage, file: String)] = [
        (.cpu, "panel-cpu"),
        (.power, "panel-power"),
    ]

    /// The panel's footer reads the Helper and update state; a snapshot run must not touch either.
    private static let panelActions = PanelActions(
        openSettings: {}, openDiagnostics: {}, openFanControl: {}, openDiskAnalysis: {},
        openOptimize: {}, openUninstall: {}, openStartup: {}, openHistory: {}, quit: {})

    /// The same pages at another size, for checking a layout at one window width:
    /// `--snapshot-demo DIR --snapshot-size 520x428`. Without the argument the README sizes above
    /// are used, so `make screenshots` writes exactly what it always did.
    private static var requestedSize: CGSize? {
        let arguments = CommandLine.arguments
        guard let i = arguments.firstIndex(of: "--snapshot-size"), i + 1 < arguments.count else { return nil }
        let parts = arguments[i + 1].lowercased().split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] >= 320, parts[1] >= 240 else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }

    /// `--snapshot-saved-scan` draws the Disk Analysis page as the restored scan it shows on the
    /// next launch: with the "saved scan" strip and the actions that scan disables. The strip and
    /// the notes that come with it are what a short window has to survive.
    private static var savedScan: Bool {
        CommandLine.arguments.contains("--snapshot-saved-scan")
    }

    static func run(app: AppModel, to dir: URL) {
        Task { @MainActor in
            let pages = requestedSize.map { size in Self.pages.map { (section: $0.section, file: $0.file, size: size) } } ?? Self.pages
            pinDisplayChoices()
            // The README look decides light or dark; a single-variant theme carries its own polarity.
            NSApp.appearance = NSAppearance(named: (ThemeStore.shared.forcedDark ?? true) ? .darkAqua : .aqua)
            for window in NSApp.windows { window.orderOut(nil) }
            if Bundle.main.preferredLocalizations.first != "en" {
                warn("the app is not running in English; pass -AppleLanguages '(en)'.")
            }
            app.hasVisibleMainWindow = true
            app.healthModel.showDemo(report: DemoData.healthReport(), diskPoints: DemoData.diskPoints(),
                                     security: DemoData.security)
            app.diskModel.showDemo(root: DemoData.homeTree().makeDemoLiveTree(rootPath: DemoData.homePath),
                                   volume: DemoData.volume, files: DemoData.scanFiles, elapsed: DemoData.scanElapsed,
                                   restoredAt: savedScan ? Date().addingTimeInterval(-4 * 3_600) : nil)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for page in pages {
                    try await capture(page.section, size: page.size, app: app, to: dir.appending(path: "\(page.file).png"))
                }
                try await renderPanels(app: app, to: dir)
                try renderMenuBar(app: app, to: dir.appending(path: "menubar.png"))
            } catch {
                warn("\(error)")
            }
            NSApp.terminate(nil)
        }
    }

    /// Choices the pages keep in `@AppStorage` (Monitor range, chart fill, the score in the menu
    /// bar) are pinned for this process through the argument domain, so the user's own choices
    /// neither show up nor change.
    private static func pinDisplayChoices() {
        let defaults = UserDefaults.standard
        var pinned = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        pinned["monitor.range"] = MonitorView.Range.live.rawValue
        pinned["monitor.fill"] = true
        pinned[HealthScoreMenuBar.key] = false
        // The panel pages fall back to the short live range; a longer range has no stored minute
        // history in a synthetic run and would draw an empty chart.
        for key in ["panel.power.range", "panel.fan.range", "panel.network.range", "panel.disk.range"] {
            pinned[key] = PanelRange.live.rawValue
        }
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(pinned, forName: UserDefaults.argumentDomain)
    }

    /// Selects one panel page through the argument domain as well, so `make screenshots` does not
    /// leave the person's own page selection changed.
    private static func pinPanel(_ tab: PanelPage) {
        let defaults = UserDefaults.standard
        var pinned = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        pinned["panel.module"] = tab.rawValue
        defaults.setVolatileDomain(pinned, forName: UserDefaults.argumentDomain)
    }

    /// Draws the menu bar panel from the synthetic store. `scrollable: false` makes the panel lay
    /// out its whole page; the popover scrolls the same content in a 600 pt window. The panel is
    /// drawn the same way as the pages: ImageRenderer turned its surfaces into a translucent
    /// 16-bit bitmap that read as a dark smear once GitHub composited it.
    private static func renderPanels(app: AppModel, to dir: URL) async throws {
        for snapshot in panelSnapshots {
            pinPanel(snapshot.tab)
            let panel = MonitorPanel(store: app.store, actions: panelActions, scrollable: false)
                .environment(\.colorScheme, ThemeStore.shared.forcedColorScheme ?? .dark)
            let size = try panelSize(for: panel)
            try await draw(panel, size: size, settle: .seconds(2), to: dir.appending(path: "\(snapshot.file).png"))
        }
    }

    /// The panel's own height: it has a fixed width and grows with the page it shows.
    private static func panelSize<Content: View>(for view: Content) throws -> CGSize {
        let width: CGFloat = 460
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        host.layoutSubtreeIfNeeded()
        let height = host.fittingSize.height
        guard height > 0 else { throw RenderError.bitmap("the panel has no height") }
        return CGSize(width: width, height: ceil(height))
    }

    @ViewBuilder private static func view(for section: AppSection, app: AppModel) -> some View {
        switch section {
        case .overview: OverviewView(app: app)
        case .monitor: MonitorView(store: app.store, app: app)
        case .health: HealthView(app: app, model: app.healthModel)
        case .disk: DiskAnalysisView(model: app.diskModel)
        case .cable: CableView(app: app, model: app.cableModel)
        default: EmptyView()
        }
    }

    /// Hosts the page in a borderless window far off screen, lets it settle, and draws it into a
    /// 2× bitmap whatever the screen's scale.
    private static func capture(_ section: AppSection, size pageSize: CGSize, app: AppModel, to url: URL) async throws {
        // The README look decides light or dark: system controls (.primary, checkboxes) follow the
        // theme's scheme, so a light page never draws white labels on cream.
        // Not named `view`: a local of that name shadows `view(for:app:)` inside its own
        // initializer, and the CI compiler then refuses to resolve the call below.
        let page = DemoPageFrame(title: section.title, size: pageSize) { view(for: section, app: app) }
            .environment(\.colorScheme, ThemeStore.shared.forcedColorScheme ?? .dark)
        // Charts and lists lay out over a few runloop turns; the monitor draws eight charts.
        try await draw(page, size: pageSize, settle: .seconds(section == .monitor ? 3 : 2), to: url)
    }

    private static func draw<Content: View>(_ view: Content, size pageSize: CGSize, settle: Duration, to url: URL) async throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: pageSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSApp.appearance
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: settle)
        host.layoutSubtreeIfNeeded()

        let scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pageSize.width) * scale,
                                         pixelsHigh: Int(pageSize.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { throw RenderError.bitmap(url.lastPathComponent) }
        rep.size = pageSize
        host.cacheDisplay(in: host.bounds, to: rep)
        try write(rep, to: url)
    }

    /// The menu bar item on a dark menu bar strip, at 4× so the README can show it enlarged.
    private static func renderMenuBar(app: AppModel, to url: URL) throws {
        let strip = StatusItemView(store: app.store, health: app.healthModel)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color(red: 0.13, green: 0.14, blue: 0.17))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 4
        guard let image = renderer.cgImage else { throw RenderError.bitmap(url.lastPathComponent) }
        try write(NSBitmapImageRep(cgImage: image), to: url)
    }

    private static func write(_ rep: NSBitmapImageRep, to url: URL) throws {
        guard let png = rep.representation(using: .png, properties: [:]) else { throw RenderError.bitmap(url.lastPathComponent) }
        try png.write(to: url)
        print("wrote \(url.path)")
    }

    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data("snapshot-demo: \(message)\n".utf8))
    }

    private enum RenderError: Error, CustomStringConvertible {
        case bitmap(String)
        var description: String {
            switch self {
            case .bitmap(let name): "could not draw \(name)"
            }
        }
    }
}

/// The detail column as the main window shows it: the page title in the title bar, a hairline,
/// then the page.
private struct DemoPageFrame<Content: View>: View {
    let title: LocalizedStringKey
    let size: CGSize
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 40)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The page picks its narrow layout from the width the split view gives it;
                // this frame stands in for that width when a page is drawn on its own.
                .pageContentWidth()
        }
        .frame(width: size.width, height: size.height)
        .background(Palette.base)
    }
}
#endif
