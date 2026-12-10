import AppKit
import CoreGraphics
import Foundation
import Tweaks

/// Owns the lifecycle of every implemented tweak. It reads settings from the shared file, decides
/// which behaviours need to run, keeps one event tap for the keyboard/mouse tweaks and publishes
/// the status file the CLI reads.
@MainActor
final class TweakEngine {
    static let shared = TweakEngine()

    private let store = TweakStore()
    private var settings = TweakSettings()
    private var granted = false
    /// A new process sees the grant although this one does not (see `AccessibilityGrant`).
    private var probe = AccessibilityProbe()
    private var frontmostBundleID: String?
    private var eventTap: EventTapService?
    private var observers: [NSObjectProtocol] = []
    private var poll: Timer?
    /// Finder automation and extension state change only in System Settings, so they are read in
    /// the background every few seconds while a Finder tweak needs them, never on the main thread
    /// (the extension check runs pluginkit).
    private var automation: FinderAutomation.Permission = .unavailable
    private var extensionEnabled: Bool?
    private var pollTick = 0
    private var refreshingFinderStatus = false
    /// Polls that read System Settings state (Finder automation, the extension, the Accessibility
    /// grant through a new process) run every this many one-second ticks.
    private static let slowCheckEvery = 10

    private let music = MusicLaunchBehavior()
    private let cmdTab = CmdTabRestoreBehavior()
    private let quitGuard = QuitGuardBehavior()
    private let dockClick = DockClickBehavior()
    private let finderCutPaste = FinderCutPasteBehavior()
    private let finderNewFile = FinderNewFileBehavior()
    private let trafficLights = TrafficLightBehavior()
    private let switcher = WindowSwitcherMenu()
    private let missionControl = MissionControlOverlay()

    func start() {
        guard observers.isEmpty else { return }
        settings = store.load()
        granted = AccessibilityAuthority.isGranted
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // The extension's menu items arrive as URLs. The handler is installed before launch
        // finishes (a click can be what launched MacHelper); requests are only acted on from here
        // on, so a snapshot or measurement instance never answers one.
        FinderMenuChannel.shared.install()
        FinderMenuChannel.shared.activate()
        installCutDisplaySink()

        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(TweakStore.changeNotification), object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.apply() } })
        for name in ["com.apple.accessibility.api", "com.apple.accessibility.API"] {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.apply(force: true)
                    // The notification can arrive before the new grant is readable.
                    try? await Task.sleep(for: .seconds(1))
                    self?.refreshFreshGrant()
                }
            })
        }
        // Coming back from System Settings (or from the Finder alert) is when a grant has most
        // likely just been made.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshFreshGrant()
                if self.needsFinderStatus { self.refreshFinderStatus() }
            }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in self?.music.handleLaunch(app) }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.dock" else { return }
            let pid = app.processIdentifier
            Task { @MainActor in self?.dockClick.updateDock(pid: pid) }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in self?.applicationActivated(app) }
        })
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.apply()
                self?.slowChecksIfDue()
            }
        }
        apply(force: true)
    }

    private func applicationActivated(_ app: NSRunningApplication) {
        frontmostBundleID = app.bundleIdentifier
        quitGuard.updateFrontmost(frontmostBundleID, pid: app.processIdentifier)
        dockClick.updateFrontmost(app)
        cmdTab.handleActivation(app)
        finderCutPaste.updateFrontmost(app)
        finderNewFile.updateFrontmost(app)
    }

    private func apply(force: Bool = false) {
        let latest = store.load()
        let nowGranted = AccessibilityAuthority.isGranted
        if !force, latest == settings, nowGranted == granted { return }
        settings = latest
        granted = nowGranted
        // Probes stop once no enabled tweak needs the grant, so their last answer is dropped too.
        if granted || !needsAccessibility { probe.reset() }

        let activation = currentActivation
        let frontmost = NSWorkspace.shared.frontmostApplication
        // Configure the behaviours before the tap can deliver anything to them.
        music.configure(enabled: latest.isEnabled(.musicBlockAutolaunch), settings: latest)
        cmdTab.configure(enabled: granted && latest.isEnabled(.windowCmdTabRestore))
        quitGuard.configure(enabled: latest.isEnabled(.inputQuitGuard), settings: latest,
                            frontmostBundleID: frontmostBundleID)
        dockClick.configure(enabled: latest.isEnabled(.dockClickAction), settings: latest, frontmost: frontmost)
        finderCutPaste.setBadgeEnabled(latest.bool("showCutBadge", for: .finderCutPaste))
        finderCutPaste.configure(enabled: latest.isEnabled(.finderCutPaste), frontmost: frontmost)
        finderNewFile.configure(enabled: latest.isEnabled(.finderNewFile), settings: latest, frontmost: frontmost)
        trafficLights.configure(enabled: granted && latest.isEnabled(.windowTrafficLights), settings: latest,
                                ownBundleID: Bundle.main.bundleIdentifier ?? "com.machelper.MacHelper")

        if activation.wantsEventTap {
            if eventTap == nil {
                // Runs on the tap's own thread: the behaviours are thread-safe and never wait on
                // the main actor.
                let quitGuard = quitGuard, dockClick = dockClick, trafficLights = trafficLights
                let finderCutPaste = finderCutPaste, finderNewFile = finderNewFile
                eventTap = EventTapService { type, event in
                    trafficLights.handle(type, event)
                        ?? quitGuard.handle(type, event)
                        ?? finderCutPaste.handle(type, event)
                        ?? finderNewFile.handle(type, event)
                        ?? dockClick.handle(type, event)
                        ?? .pass
                }
            }
            eventTap?.install(mask: activation.eventTapMask)
        } else {
            eventTap?.remove()
            eventTap = nil
            quitGuard.reset()
            trafficLights.reset()
            finderCutPaste.reset()
        }
        // These two own what they show (a status item, overlay panels) and only exist while their
        // tweak is on and Accessibility is granted.
        switcher.configure(enabled: granted && latest.isEnabled(.windowSwitcherMenu), settings: latest)
        missionControl.configure(enabled: granted && latest.isEnabled(.missionControlWindowButtons), settings: latest)
        publishStatus()
        // A tweak that was just turned on reports its permission without waiting a cycle.
        if activation.wantsFinderStatus { refreshFinderStatus() }
        refreshFreshGrant()
    }

    /// The one decision of what runs, built from everything the engine has read.
    private var currentActivation: TweakActivation {
        TweakActivation(
            settings: settings,
            permission: TweakActivation.Permission(accessibilityGrant),
            finder: TweakActivation.FinderStatus(
                automationDenied: automation == .denied,
                extensionEnabled: extensionEnabled),
            switcherHotKeyProblem: switcher.hotKeyProblem)
    }

    private var needsAccessibility: Bool { TweakActivation.needsAccessibility(settings) }

    private var accessibilityGrant: AccessibilityGrant {
        // The answer of the last finished probe stays published while a new one runs, so a re-check
        // never makes the state flicker back to "not granted".
        AccessibilityGrant(inProcess: granted, freshProcess: probe.lastAnswer)
    }

    /// Only runs while a tweak waits for Accessibility, since each check starts a process.
    private func refreshFreshGrant() {
        guard let generation = probe.shouldProbe(granted: granted, needed: needsAccessibility) ? probe.begin() : nil else {
            return
        }
        Task { [weak self] in
            let fresh = await AccessibilityAuthority.isGrantedInFreshProcess()
            guard let self else { return }
            guard !self.granted, self.probe.finish(generation: generation, fresh: fresh) else { return }
            self.publishStatus()
        }
    }

    private var needsFinderStatus: Bool { TweakActivation.needsFinderStatus(settings) }

    private func slowChecksIfDue() {
        pollTick += 1
        _ = finderCutPaste.capturePendingCutIfReady()
        _ = finderCutPaste.expireDisplayIfTimedOut()
        guard pollTick % Self.slowCheckEvery == 0 else { return }
        if needsFinderStatus { refreshFinderStatus() }
        refreshFreshGrant()
    }

    private func refreshFinderStatus() {
        guard !refreshingFinderStatus else { return }
        refreshingFinderStatus = true
        Task { [weak self] in
            let (automation, extensionEnabled) = await Task.detached(priority: .utility) {
                (FinderAutomation.permission, FinderExtensionStatus.isEnabled())
            }.value
            guard let self else { return }
            refreshingFinderStatus = false
            guard automation != self.automation || extensionEnabled != self.extensionEnabled else { return }
            self.automation = automation
            self.extensionEnabled = extensionEnabled
            publishStatus()
        }
    }

    /// The extension's Cut item: from here on the next ⌘V in Finder moves what is on the clipboard.
    func armFinderCut(changeCount: Int, paths: [String] = []) { finderCutPaste.armCut(changeCount: changeCount, paths: paths) }

    /// Wires the cut display sink once. Main-actor only: the behavior snapshots display state on
    /// the tap thread and hands it here; this hop publishes the badge and shows/hides the hint.
    func installCutDisplaySink() {
        finderCutPaste.onDisplayChange = { [weak self] display in
            Task { @MainActor in self?.applyCutDisplay(display) }
        }
    }

    private func applyCutDisplay(_ display: FinderCutDisplay) {
        FinderCutBadgeBridge.publish(paths: display.badgePaths)
        if display.isShowing {
            FinderHUD.showPersistent(cutHintText(count: display.itemCount))
        } else {
            FinderHUD.hidePersistent()
        }
    }

    private func cutHintText(count: Int) -> String {
        let format = String(localized: "Cut %lld items · Press Esc to cancel")
        return String(format: format, count)
    }

    private func publishStatus() {
        let activation = currentActivation
        let status = TweakRuntimeStatus(
            appPID: Int32(ProcessInfo.processInfo.processIdentifier),
            accessibilityGranted: granted,
            accessibilityRestartRequired: activation.restartRequired,
            eventTapInstalled: eventTap?.isInstalled ?? false,
            // Nil until it was read: automation is only checked while a Finder tweak needs it.
            automationFinderGranted: automation == .unavailable ? nil : automation == .granted,
            finderExtensionEnabled: extensionEnabled,
            tweaks: activation.states)
        try? status.write(to: store.statusURL)
    }
}
