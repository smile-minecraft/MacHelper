import HelperProtocol
import ServiceManagement
import SwiftUI

struct MainView: View {
    @Bindable var app: AppModel
    @Environment(\.openWindow) private var openWindow
    /// The commands of the page on screen: the Actions menu and the toolbar both act through them.
    @FocusedValue(\.pageCommands) private var pageCommands
    /// The welcome guide: opens by itself on first launch and again from Help → Welcome Guide.
    @Bindable private var onboarding = OnboardingCenter.shared
    /// The Helper setup guide, opened by hand from the sidebar footer.
    /// Last measured height of the Helper warning floating over the detail area. Only used while
    /// the warning shows; once hidden the overlay keeps just its 10 pt top padding.
    @State private var bannerHeight: CGFloat = 0

    /// The window toolbar's own id; every item in it has an id too, which is what makes
    /// View → Customize Toolbar… available.
    private static let toolbarID = "main"

    var body: some View {
        NavigationSplitView {
            Sidebar(app: app, setUpHelper: { PermissionFlow.shared.showInSettings(.helper, start: true) })
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            // The previous page leaves at once and the new one slides in already opaque, so a
            // switch reads as one movement, no frame is empty, and two heavy pages are never
            // blended mid-transition. With Reduce Motion the page changes in one step.
            ZStack {
                detail
                    .id(app.section)
                    .onAppear { PageLoadProbe.mark(app.section, "render") }
                    .transition(Motion.pageIn)
            }
            .animation(Motion.pageSwitch, value: app.section)
            // The incoming page starts 10 pt low and rises: clip it to the detail area so it can
            // never draw over the bar below the page (the panel's QuickBar, the sidebar footer).
            .clipped()
            // The banner view renders nothing once hidden, so its last measured height is ignored then.
            .padding(.top, HelperHealthMonitor.shared.shouldShowBanner ? bannerHeight : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Pages decide between their wide and their narrow layout from this width: four
            // readouts in a row, or a list beside its details, need more than half a screen.
            .pageContentWidth()
            // The Helper warning floats over the top of the detail area and the page moves down by
            // its measured height. Stacked in a VStack (or a safe area inset) above the page, the
            // banner grew the split view past the window instead, pushing every column, sidebar
            // included, up under the title bar.
            .overlay(alignment: .top) {
                HelperRecoveryBanner()
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                    // Read the warning before the page, as when it sat above it.
                    .accessibilitySortPriority(1)
            }
            .background(Palette.base)
            .navigationTitle(Text(app.section.title))
            // The page publishes what it can do; the toolbar and the Actions menu read it. The
            // ids make the items customizable, the page fills in the labels and enablement.
            .toolbar(id: Self.toolbarID) { PageToolbar(commands: pageCommands) }
            .modifier(SteadyTitleBar())
        }
        // Half of a 13-inch MacBook Air's screen, so two windows sit side by side: 720 × 520 on
        // screen, which is 720 × 468 for the content under the 52 pt title bar and toolbar. The
        // sidebar folds away by itself when the split view gets this narrow.
        .frame(minWidth: 720, minHeight: 468)
        // Single-variant themes and the Light / Dark setting force their scheme on the window.
        .themeColorScheme()
        .onAppear {
            app.openMainWindow = { openWindow(id: "main") }
            onboarding.presentIfNeeded()
        }
        .onChange(of: app.section) { _, section in
            // The timing probe is inert unless `--measure-pages` is running.
            guard PageLoadProbe.active else { return }
            DispatchQueue.main.async { PageLoadProbe.mark(section, "render") }
        }
        .sheet(isPresented: $onboarding.isPresented, onDismiss: { OnboardingLifecycle.markCompleted() }) {
            OnboardingFlowView(finish: { onboarding.dismissed() })
        }
        // Switching to simple mode while on an advanced page goes back to the overview.
        .onChange(of: ThemeStore.shared.settings.mode) { if !app.section.isVisible { app.section = .overview } }
        // Turning off the module of the open page does the same, from a toggle or a settings import.
        .onChange(of: FeatureStore.shared.features) { if !app.section.isVisible { app.section = .overview } }
    }

    @ViewBuilder private var detail: some View {
        switch app.section {
        case .overview: OverviewView(app: app)
        case .monitor: MonitorView(store: app.store, app: app)
        case .health: HealthView(app: app, model: app.healthModel)
        case .fans:
            ScrollView {
                FanControlView(model: app.fanModel, switcher: app.fanSwitcher, openHelperDiagnostics: { app.showSettings() })
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .focusedSceneValue(\.pageCommands, PageCommands())
        case .optimize: OptimizeView(model: app.optimizeModel, autoClean: app.autoCleanModel)
        case .disk: DiskAnalysisView(model: app.diskModel)
        case .uninstall: UninstallView(model: app.uninstallModel)
        case .updates: UpdatesView(model: app.updatesModel)
        case .startup: StartupView(model: app.startupModel)
        case .tweaks: TweaksView(model: app.tweaks)
        case .cable: CableView(app: app, model: app.cableModel)
        }
    }
}

/// On macOS 26 the title bar's background follows whatever scroll view sits under it. During a
/// page switch the old page leaves before the new one has faded in, so for a frame or two there is
/// none and the bar flashed off and on. Hiding the bar's own background keeps it the same on every
/// page and in between; scrolled content still fades under the title with the system edge effect.
private struct SteadyTitleBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

private struct Sidebar: View {
    @Bindable var app: AppModel
    var setUpHelper: () -> Void

    var body: some View {
        List(selection: Binding(get: { app.section }, set: { if let s = $0 { app.section = s } })) {
            ForEach(Array(AppSection.groups.enumerated()), id: \.offset) { _, group in
                Section(group.0) {
                    ForEach(group.1) { s in
                        Label { Text(s.title) } icon: { PixelIcon(name: s.icon, size: 16) }
                            .tag(s)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarFooter(app: app, setUpHelper: setUpHelper) }
    }
}

private struct SidebarFooter: View {
    let app: AppModel
    var setUpHelper: () -> Void
    /// The verified health state, not the raw Login Items registration: a job can be
    /// marked enabled in BTM while the Helper behind it is gone or answers an old protocol.
    @Bindable private var health = HelperHealthMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            UpdateAvailableButton()
                .padding(.horizontal, 12)
            HStack(spacing: 8) {
                helperStatus
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    /// One branch, always a Button: the status dot keeps its identity while the Helper state
    /// changes, so its colour cross-fade actually runs instead of the row being rebuilt.
    @ViewBuilder private var helperStatus: some View {
        Button(action: setUpHelper) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                    .animation(Motion.hover, value: health.footerTone)
                Text(health.summaryLabel).font(.mhCaption).foregroundStyle(Palette.text)
            }
        }
        .buttonStyle(.plain)
        // Healthy is a status, not an action: it only becomes a button when there is something
        // to fix. Hit testing rather than `.disabled` keeps the label at full strength.
        .allowsHitTesting(!health.isHealthy)
        .help(health.isHealthy ? "Helper running" : "Open the Helper in Settings → Permissions")
    }

    private var dotColor: Color {
        switch health.footerTone {
        case .healthy: Theme.mint
        case .warning: Theme.amber
        case .alert: Theme.rose
        case .neutral: Palette.textMuted
        }
    }
}
