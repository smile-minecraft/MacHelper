import Foundation
import Observation
import ServiceManagement
import Storage

/// Bridges the user's "record history when MacHelper quits" toggle to the user-level
/// background agent. The agent is registered only on an explicit toggle; it is never
/// registered at launch or in the background. The app remains the live writer while
/// background recording is off, exactly as before.
///
/// App-scope object (owned by AppModel), so closing the settings window never loses the
/// wiring. The persisted intent is restored from the profile snapshot at launch, and the
/// snapshot is re-published whenever the monitor configuration changes while enabled.
///
/// The recorder loop itself runs from the embedded CLI (`machelper monitor --record`); this
/// model only registers the agent, publishes its profile, and reads the heartbeat.
@MainActor
@Observable
final class BackgroundRecordingModel {
    static let agentPlistName = "com.machelper.MacHelper.MonitorAgent.plist"
    private static let approvalMessage = String(localized: "Allow MacHelper to run in the background in System Settings → General → Login Items.")

    private(set) var state: BackgroundRecordingState = .notEnabled
    private(set) var enabledIntent = false
    private(set) var message: String?

    @ObservationIgnored private let agent = SMAppService.agent(plistName: BackgroundRecordingModel.agentPlistName)
    @ObservationIgnored private let settings: MonitorSettingsStore
    @ObservationIgnored private let availableModules: Set<MonitorModule>
    @ObservationIgnored private let profileURL: URL
    @ObservationIgnored private let heartbeatURL: URL
    @ObservationIgnored private let handoffURL: URL
    /// Identifies the message `writeProfileSnapshot` set, so a later successful save clears
    /// only that failure and never an approval or registration message.
    @ObservationIgnored private var saveErrorMessage: String?
    @ObservationIgnored nonisolated(unsafe) private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var historyStore: HistoryStore?
    /// Mirrors the monitor module switch. The user's saved intent stays separate and untouched.
    @ObservationIgnored private var moduleEnabled = FeatureStore.shared.isEnabled(.monitor)
    @ObservationIgnored private var moduleReconciling = false
    @ObservationIgnored private var moduleReconcilePending = false
    /// Names the enabled recording session written into the profile. A new value on every
    /// enable or disable makes a capacity sample from before the change obsolete.
    @ObservationIgnored private var capacityGeneration: String

    init(settings: MonitorSettingsStore,
         availableModules: Set<MonitorModule>,
         profileURL: URL = MonitorAgentProfileStore.defaultURL(),
         heartbeatURL: URL = MonitorAgentHeartbeatStore.defaultURL(),
         handoffURL: URL? = nil) {
        self.settings = settings
        self.availableModules = availableModules
        self.profileURL = profileURL
        self.heartbeatURL = heartbeatURL
        self.handoffURL = handoffURL
            ?? profileURL.deletingLastPathComponent().appending(path: UpdateAgentHandoffStore.fileName)
        // Restore the persisted intent so a relaunch never silently disables recording;
        // re-publish a fresh snapshot because sampling settings may have changed while away.
        enabledIntent = false
        capacityGeneration = UUID().uuidString
        let initialRawStatus = agent.status
        let initialProfileURL = profileURL
        Task.detached(priority: .utility) { [weak self] in
            let stored = MonitorAgentProfileStore.load(from: initialProfileURL)
            let rawStatus = initialRawStatus
            await MainActor.run { [weak self] in
                guard let self else { return }
                enabledIntent = stored?.backgroundRecordingEnabled ?? false
                capacityGeneration = stored?.capacityGeneration ?? capacityGeneration
                if enabledIntent { writeProfileSnapshotAsync() }
                if stored?.backgroundRecordingEnabled == false,
                   rawStatus == .enabled || rawStatus == .requiresApproval {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            try await agent.unregister()
                        } catch {
                            message = String(localized: "Couldn’t stop background recording: \(error.localizedDescription)")
                        }
                        refresh()
                    }
                }
            }
        }
        observeSettings()
        refresh()
    }

    /// Re-reads service status and heartbeat. Called on appear, periodically while the
    /// settings are visible, and after every toggle.
    func refresh() {
        refreshTask?.cancel()
        let agent = agent
        let heartbeatURL = heartbeatURL
        let profileEnabled = enabledIntent && moduleEnabled
        let enabledModuleCount = enabledModulePlans().count
        let rawStatus = agent.status
        refreshTask = Task.detached(priority: .utility) { [weak self] in
            let heartbeat = MonitorAgentHeartbeatStore.load(from: heartbeatURL)
            let serviceStatus = Self.serviceStatus(rawStatus)
            let processEnabled = await Task.detached(priority: .utility) {
                guard !DemoData.snapshot else { return false }
                guard let localStore = try? HistoryStore(readOnly: true) else { return false }
                return (try? localStore.isProcessCollectionEnabled()) == true
            }.value
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                state = BackgroundRecordingStatus.evaluate(serviceStatus: serviceStatus,
                                                           profileEnabled: profileEnabled,
                                                           enabledModuleCount: enabledModuleCount,
                                                           processCollectionEnabled: processEnabled,
                                                           heartbeat: heartbeat,
                                                           now: Date())
                if state != .pendingApproval, message == Self.approvalMessage {
                    message = nil
                }
            }
        }
    }

    /// User-initiated enable. Registers the agent (or reports that Login Items approval is needed).
    func enable() {
        enabledIntent = true
        capacityGeneration = UUID().uuidString
        let profile = currentProfileSnapshot()
        let profileURL = profileURL
        Task.detached(priority: .utility) { [weak self] in
            do {
                try MonitorAgentProfileStore.save(profile, to: profileURL)
            } catch {
                let onDisk = MonitorAgentProfileStore.load(from: profileURL)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    enabledIntent = false
                    capacityGeneration = onDisk?.capacityGeneration ?? capacityGeneration
                    let text = String(localized: "Couldn’t save the background recording settings: \(error.localizedDescription)")
                    saveErrorMessage = text
                    message = text
                    refresh()
                }
                return
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if message == saveErrorMessage { message = nil }
                saveErrorMessage = nil
                guard moduleEnabled else { refresh(); return }
                do {
                    try registerAgentIfNeeded()
                    message = nil
                } catch {
                    if agent.status == .requiresApproval {
                        message = Self.approvalMessage
                    } else {
                        enabledIntent = false
                        let compensating = currentProfileSnapshot()
                        Task.detached(priority: .utility) {
                            try? MonitorAgentProfileStore.save(compensating, to: profileURL)
                        }
                        message = String(localized: "Couldn’t set up background recording: \(error.localizedDescription)")
                    }
                }
                refresh()
            }
        }
    }

    /// Pause or resume the LaunchAgent when the Monitor module is switched. The profile keeps the
    /// user's intent, so a later enable restores the exact same recording setup.
    func applyModuleAvailability(_ available: Bool) {
        let wasEnabled = moduleEnabled
        moduleEnabled = available
        // Only a real switch changes the service. A launch with the module already on leaves it as
        // it is, so a permission revoked in Login Items stays revoked.
        if available, wasEnabled { refresh(); return }
        reconcileModuleAgent()
        refresh()
    }

    /// One loop owns register and unregister for module switches. A switch that arrives while an
    /// unregister is suspended is folded into the next pass, which reads the latest state, so the
    /// last switch always wins.
    private func reconcileModuleAgent() {
        moduleReconcilePending = true
        guard !moduleReconciling else { return }
        moduleReconciling = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while moduleReconcilePending {
                moduleReconcilePending = false
                do {
                    if moduleEnabled {
                        if enabledIntent { try registerAgentIfNeeded() }
                    } else if agent.status == .enabled || agent.status == .requiresApproval {
                        try await agent.unregister()
                    }
                    message = nil
                } catch {
                    if agent.status == .requiresApproval, moduleEnabled {
                        message = Self.approvalMessage
                    } else if moduleEnabled {
                        message = String(localized: "Couldn’t set up background recording: \(error.localizedDescription)")
                    } else {
                        message = String(localized: "Couldn’t stop background recording: \(error.localizedDescription)")
                    }
                }
            }
            moduleReconciling = false
            refresh()
        }
    }

    private func registerAgentIfNeeded() throws {
        if agent.status != .enabled { try agent.register() }
    }

    /// User-initiated disable. Unregisters the agent; the app keeps recording while it runs.
    func disable() {
        enabledIntent = false
        capacityGeneration = UUID().uuidString
        let profile = currentProfileSnapshot()
        let profileURL = profileURL
        Task.detached(priority: .utility) { [weak self] in
            do {
                try MonitorAgentProfileStore.save(profile, to: profileURL)
            } catch {
                let onDisk = MonitorAgentProfileStore.load(from: profileURL)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    enabledIntent = true
                    capacityGeneration = onDisk?.capacityGeneration ?? capacityGeneration
                    let text = String(localized: "Couldn’t save the background recording settings: \(error.localizedDescription)")
                    saveErrorMessage = text
                    message = text
                    refresh()
                }
                return
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if message == saveErrorMessage { message = nil }
                saveErrorMessage = nil
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        if agent.status == .enabled || agent.status == .requiresApproval {
                            try await agent.unregister()
                        }
                        message = nil
                    } catch {
                        message = String(localized: "Couldn’t stop background recording: \(error.localizedDescription)")
                    }
                    refresh()
                }
                refresh()
            }
        }
    }

    /// Registers the agent again while recording is switched on, for when the registration went
    /// missing (removed in System Settings or by a cleanup tool). It never turns recording on: with
    /// the switch or the Monitor module off it only reads the state again.
    func setUpAgain() {
        guard enabledIntent, moduleEnabled else { refresh(); return }
        let profile = currentProfileSnapshot()
        let profileURL = profileURL
        Task.detached(priority: .utility) { [weak self] in
            do {
                try MonitorAgentProfileStore.save(profile, to: profileURL)
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let text = String(localized: "Couldn’t save the background recording settings: \(error.localizedDescription)")
                    saveErrorMessage = text
                    message = text
                    refresh()
                }
                return
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if message == saveErrorMessage { message = nil }
                saveErrorMessage = nil
                do {
                    try registerAgentIfNeeded()
                    message = nil
                } catch {
                    message = agent.status == .requiresApproval
                        ? Self.approvalMessage
                        : String(localized: "Couldn’t set up background recording: \(error.localizedDescription)")
                }
                refresh()
            }
        }
    }

    // MARK: - App update

    /// Stops the agent before Sparkle replaces the bundle. The user's intent stays enabled;
    /// `resumeAfterUpdateIfNeeded()` restores it on the next launch only if the permission is
    /// still present. Called from the updater's relaunch-postponement callback.
    func suspendForUpdate() async {
        let enabledIntent = enabledIntent
        let rawStatus = agent.status
        let heartbeatURL = heartbeatURL
        let handoffURL = handoffURL
        let handoff = await Task.detached(priority: .utility) {
            UpdateAgentRestorePlanner.snapshot(
                enabledIntent: enabledIntent,
                serviceStatus: Self.serviceStatus(rawStatus),
                heartbeat: MonitorAgentHeartbeatStore.load(from: heartbeatURL),
                now: Date()
            )
        }.value
        do {
            try await Task.detached(priority: .utility) {
                try UpdateAgentHandoffStore.save(handoff, to: handoffURL)
            }.value
        } catch {
            message = String(localized: "Couldn’t prepare background recording for the update: \(error.localizedDescription)")
            return
        }
        guard handoff.wasEnabled,
              agent.status == .enabled || agent.status == .requiresApproval else {
            return
        }
        do {
            try await agent.unregister()
            for _ in 0..<50 where agent.status != .notRegistered {
                try? await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            message = String(localized: "Couldn’t stop background recording before the update: \(error.localizedDescription)")
        }
        refresh()
    }

    /// Restores background recording after an update. The handoff records only a service that
    /// was enabled and registered before the install; a revoked permission, a disabled intent,
    /// or a pending approval stays off.
    func resumeAfterUpdateIfNeeded() {
        // While Monitor is off the lifecycle owns the agent; leave the handoff untouched for now.
        guard moduleEnabled else { return }
        guard let handoff = UpdateAgentHandoffStore.load(from: handoffURL) else { return }
        switch UpdateAgentRestorePlanner.restore(handoff: handoff,
                                                 serviceStatus: Self.serviceStatus(agent.status)) {
        case .stayOff:
            UpdateAgentHandoffStore.clear(from: handoffURL)
            if agent.status == .requiresApproval { message = Self.approvalMessage }
        case .republish:
            writeProfileSnapshotAsync()
            UpdateAgentHandoffStore.clear(from: handoffURL)
            message = nil
        case .reregister:
            let profile = currentProfileSnapshot()
            let profileURL = profileURL
            let handoffURL = handoffURL
            Task.detached(priority: .utility) { [weak self] in
                do {
                    try MonitorAgentProfileStore.save(profile, to: profileURL)
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        let text = String(localized: "Couldn’t save the background recording settings: \(error.localizedDescription)")
                        saveErrorMessage = text
                        message = text
                        refresh()
                    }
                    return
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if message == saveErrorMessage { message = nil }
                    saveErrorMessage = nil
                    do {
                        try agent.register()
                        UpdateAgentHandoffStore.clear(from: handoffURL)
                        message = agent.status == .requiresApproval ? Self.approvalMessage : nil
                    } catch {
                        if agent.status == .requiresApproval { message = Self.approvalMessage }
                    }
                    refresh()
                }
            }
            return
        }
        refresh()
    }

    // MARK: - Snapshot publishing

    private func observeSettings() {
        withObservationTracking {
            _ = settings.configuration
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.syncProfileSnapshotIfEnabled()
                self.observeSettings()
            }
        }
    }

    /// Re-publishes the agent profile after any monitor configuration change; no-op while disabled.
    private func syncProfileSnapshotIfEnabled() {
        guard enabledIntent else { return }
        writeProfileSnapshotAsync()
    }

    private func currentProfileSnapshot() -> MonitorAgentProfile {
        MonitorAgentProfile(backgroundRecordingEnabled: enabledIntent,
                            modules: enabledModulePlans(),
                            capacityGeneration: capacityGeneration)
    }

    /// Fire-and-forget snapshot publish for settings sync: writes off the main actor.
    private func writeProfileSnapshotAsync() {
        let profile = currentProfileSnapshot()
        let profileURL = profileURL
        let previousMessage = saveErrorMessage
        Task.detached(priority: .utility) { [weak self] in
            do {
                try MonitorAgentProfileStore.save(profile, to: profileURL)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if message == previousMessage, message == saveErrorMessage { message = nil }
                    if saveErrorMessage == previousMessage { saveErrorMessage = nil }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let text = String(localized: "Couldn’t save the background recording settings: \(error.localizedDescription)")
                    saveErrorMessage = text
                    message = text
                }
            }
        }
    }

    /// Snapshot of the monitor modules the app can sample and the user enabled, with their intervals.
    // (Profile construction is in `currentProfileSnapshot()`.)
    /// 配件電量只有即時讀數，沒有持久化歷史，所以不送進背景記錄。
    private func enabledModulePlans() -> [ModulePlan] {
        MonitorModule.allCases
            .filter { availableModules.contains($0) && settings[$0].enabled && $0 != .accessories }
            .map { ModulePlan(module: $0.rawValue, interval: settings[$0].interval) }
    }

    nonisolated private static func serviceStatus(_ status: SMAppService.Status) -> BackgroundServiceStatus {
        switch status {
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .enabled: .enabled
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }
}
