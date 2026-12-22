import AppKit
import FanControl
import Foundation
import IOKit.ps
import Observation
import ServiceManagement

/// Applies a fan profile while a rule matches (an app is running, on battery, on the power adapter)
/// and returns to the policy chosen by hand when none does.
@MainActor
@Observable
final class FanAutoSwitcher {
    var enabled: Bool { didSet { save(); evaluate() } }
    var rules: [FanAutoRule] { didSet { save(); evaluate() } }
    private(set) var activeRule: FanAutoRule?
    private(set) var lastError: String?

    @ObservationIgnored nonisolated static let rulesKey = "fan.autoRules.v1"
    @ObservationIgnored nonisolated static let enabledKey = "fan.autoEnabled"
    @ObservationIgnored nonisolated static let baseKey = "fan.basePolicy.v1"
    /// The policy the Helper last confirmed. Only a successful `applyFanPolicy` updates it.
    @ObservationIgnored private var applied: FanPolicy?
    /// The policy whose request is in flight; at most one request is sent at a time.
    @ObservationIgnored private var applying: FanPolicy?
    /// The in-flight apply/start tasks, so `stop()` can cancel them instead of
    /// letting a late completion write back into a stopped switcher.
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var moduleEnabled = FeatureStore.shared.isEnabled(.fans)
    /// The opt-in for fan control on this Mac. On a Mac that needs it and does not have it, every
    /// rule resolves to firmware control instead of the profile it asks for.
    private var experimentalConsent: ExperimentalFanConsent { ExperimentalFanConsent.shared }
    /// The switch position the last pass saw, so moving it can forget the confirmed policy.
    @ObservationIgnored private var consentGeneration: Int?

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        rules = UserDefaults.standard.data(forKey: Self.rulesKey).flatMap { try? JSONDecoder().decode([FanAutoRule].self, from: $0) } ?? []
    }

    /// The policy the user applied in the fan window; used when no rule matches.
    static var basePolicy: FanPolicy {
        get { UserDefaults.standard.data(forKey: baseKey).flatMap { try? JSONDecoder().decode(FanPolicy.self, from: $0) } ?? .automatic }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: baseKey) }
    }

    /// Re-reads the stored preferences after settings are imported.
    func reload() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        rules = UserDefaults.standard.data(forKey: Self.rulesKey)
            .flatMap { try? JSONDecoder().decode([FanAutoRule].self, from: $0) } ?? []
    }

    func start() {
        guard moduleEnabled, timer == nil else { return }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            })
        }
        // Power source changes have no workspace notification; a cheap poll covers them.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        startTask = Task {
            // First run: the policy the helper already holds (set before switching existed) is the base.
            if UserDefaults.standard.data(forKey: Self.baseKey) == nil,
               let status = try? await HelperClient.shared.fanControlStatus() {
                Self.basePolicy = status.policy
            }
            // The status above becomes the base on a first run, exactly as before. This asks the Helper
            // afterwards, so that base is untouched: a manual policy this Mac may not keep is handed
            // back to the firmware.
            await handBackUnverifiedPolicy()
            evaluate()
        }
    }

    /// Stops the rule timer and its launch/termination observers. Idempotent, so a repeated
    /// lifecycle pass can never leave a second timer running.
    func stop() {
        timer?.invalidate()
        timer = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        activeRule = nil
        // The module hand-back changes the Helper's policy behind the switcher; forget what it last
        // applied so a matching rule applies again once Fans is back on.
        applied = nil
        applying = nil
        startTask?.cancel()
        startTask = nil
        applyTask?.cancel()
        applyTask = nil
    }

    func applyModuleAvailability(_ available: Bool) {
        moduleEnabled = available
        if available { start() } else { stop() }
    }

    /// The user applied a policy by hand: it becomes the base, and stays unless a rule matches.
    func userApplied(_ policy: FanPolicy) {
        Self.basePolicy = policy
        applied = activeRule == nil ? policy : applied
    }

    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }

    func evaluate() {
        guard moduleEnabled else { return }
        // The switch moving makes the confirmed policy irrelevant: forgetting it means granting the
        // consent applies nothing on its own, and only a rule that actually matches sends again.
        let generation = experimentalConsent.generation
        if consentGeneration != generation {
            if consentGeneration != nil { applied = nil }
            consentGeneration = generation
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let match = enabled ? FanAutoRule.firstMatch(rules, runningBundleIDs: running, onBattery: Self.onBattery) : nil
        let previous = activeRule
        if match != activeRule { activeRule = match }
        // What a rule asks for becomes firmware control on a Mac that may not run it, so a blocked
        // rule ends any manual policy instead of leaving it running.
        let policy = experimentalConsent.effectivePolicy(for: match?.target.policy ?? Self.basePolicy)
        guard FanAutoSwitchDecision.shouldApply(
            policy: policy,
            applied: applied,
            applying: applying,
            helperEnabled: HelperClient.shared.status == .enabled,
            hasRuleContext: match != nil || previous != nil || experimentalConsent.pendingHandback
        ) else { return }
        applying = policy
        applyTask = Task {
            do {
                try await HelperClient.shared.applyFanPolicy(policy)
                applied = policy
                lastError = nil
                // Firmware control is the hand-back itself; once it lands there is nothing to retry.
                if experimentalConsent.needsHandback, policy.isAutomatic { experimentalConsent.needsHandback = false }
                if applying == policy { applying = nil }
                // A rule may have changed while the request was in flight.
                evaluate()
            } catch {
                lastError = "\(error)"
                if applying == policy { applying = nil }
            }
        }
    }

    /// Hands the fans back when the Helper holds a policy this Mac may not run.
    ///
    /// `evaluate()` stays quiet when no rule matches and nothing was confirmed, so the start pass
    /// asks the Helper itself. A request that cannot be made or read leaves `needsHandback` set,
    /// and the periodic passes retry it until one lands — and then stop, because the confirmed
    /// policy matches again.
    private func handBackUnverifiedPolicy() async {
        guard experimentalConsent.requiresConsent, !experimentalConsent.hasConsented else { return }
        guard HelperClient.shared.status == .enabled else {
            // The Helper is off. The first pass after it comes back asks the same question.
            experimentalConsent.needsHandback = true
            return
        }
        guard let status = try? await HelperClient.shared.fanControlStatus() else {
            // Unreadable: retry on a later pass rather than guess.
            experimentalConsent.needsHandback = true
            return
        }
        experimentalConsent.needsHandback = experimentalConsent.shouldHandBack(current: status.policy)
    }

    private func save() {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: Self.rulesKey)
    }

    func addAppRule() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        rules.append(FanAutoRule(trigger: .appRunning(bundleID: id, name: name), target: .performance))
    }

    func addPowerRule(battery: Bool) {
        rules.append(FanAutoRule(trigger: battery ? .onBattery : .onPowerAdapter, target: battery ? .quiet : .balanced))
    }
}

extension FanAutoRule.Trigger {
    var title: String {
        switch self {
        case .appRunning(_, let name): String(localized: "While \(name) is running")
        case .onBattery: String(localized: "On battery")
        case .onPowerAdapter: String(localized: "On the power adapter")
        }
    }
}

extension FanAutoRule.Target {
    var title: String {
        switch self {
        case .system: String(localized: "System control")
        case .quiet: String(localized: "Quiet")
        case .balanced: String(localized: "Balanced")
        case .performance: String(localized: "Performance")
        }
    }
}
