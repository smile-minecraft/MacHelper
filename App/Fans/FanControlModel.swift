import FanControl
import Foundation
import HelperProtocol
import Observation
import ServiceManagement

/// Editable fan settings plus the Helper's live status.
@MainActor
@Observable
final class FanControlModel {
    enum UIMode: String, CaseIterable, Identifiable {
        case automatic, fixed, curve
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: String(localized: "Automatic (System)")
            case .fixed: String(localized: "Fixed Speed")
            case .curve: String(localized: "Temperature Curve")
            }
        }
    }

    // Live
    private(set) var status: FanControlStatus?
    private(set) var helperStatus: SMAppService.Status = HelperClient.shared.status
    private(set) var message: String?
    private(set) var isApplying = false

    // Draft (what the user is editing)
    var mode: UIMode = .automatic
    var fixedFraction: Double = 0.5
    var profile: FanProfile = .balanced { didSet { if let c = profile.presetCurve { points = c.points } } }
    var points: [FanCurve.Point] = defaultPoints
    var source: TemperatureSource = .hottest
    var hysteresis: Double = 3
    var slew: Double = 300
    var onlyIncrease = true

    @ObservationIgnored private var draftLoaded = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var moduleEnabled = FeatureStore.shared.isEnabled(.fans)
    @ObservationIgnored private var moduleTask: Task<Void, Never>?
    @ObservationIgnored private let client = HelperClient.shared
    /// Lets automatic switching know which policy the user picked by hand.
    @ObservationIgnored var onUserApplied: ((FanPolicy) -> Void)?
    /// The opt-in for fan control on this Mac. Shared, so the fan window, the panel and automatic
    /// switching all read the same answer.
    var experimentalConsent: ExperimentalFanConsent { ExperimentalFanConsent.shared }
    /// The curve the model starts with, and the one the editor shows when no custom curve has been
    /// saved yet.
    @ObservationIgnored nonisolated static let defaultPoints = FanCurve.balanced.points
    @ObservationIgnored nonisolated static let customCurveKey = "fan.customCurve.v1"

    /// Fan 0's range, for showing RPM next to fractions.
    var primaryRange: ClosedRange<Double>? {
        guard let f = status?.fans.first?.reading, f.maxRPM > f.minRPM else { return nil }
        return f.minRPM...f.maxRPM
    }

    func rpm(forFraction f: Double) -> Double? {
        primaryRange.map { $0.lowerBound + f * ($0.upperBound - $0.lowerBound) }
    }

    // MARK: Polling

    func startPolling() {
        guard moduleEnabled, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// While Fans is off, no live polling remains and the Helper must not keep a manual curve.
    /// Re-enabling does not reapply a curve: the user's saved `fan.autoEnabled` rules decide later.
    /// Only `FeatureLifecycle` calls this, and only in the real app instance.
    func applyModuleAvailability(_ available: Bool) {
        moduleEnabled = available
        moduleTask?.cancel()
        moduleTask = nil
        guard !available else { return }
        stopPolling()
        moduleTask = Task { [weak self] in await self?.handBackToSystem() }
    }

    /// Reads the Helper's policy (the page may never have polled) and returns the fans to automatic
    /// control. The user's saved base policy is not touched, so it survives the time Fans is off.
    private func handBackToSystem() async {
        // A policy the user sent just before switching Fans off finishes first, then is replaced.
        while isApplying, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, !moduleEnabled, client.status == .enabled else { return }
        do {
            let current = try await client.fanControlStatus()
            status = current
            let policyIsAutomatic: Bool
            if case .automatic = current.policy.mode { policyIsAutomatic = true } else { policyIsAutomatic = false }
            guard FanHandbackDecision.shouldSendAutomatic(
                cancelled: Task.isCancelled, moduleEnabled: moduleEnabled,
                helperEnabled: client.status == .enabled, policyIsAutomatic: policyIsAutomatic
            ) else { return }
            // Leave the draft alone until the Helper accepts. A failed send must not claim the
            // fans are back on system control while the previous policy is still running.
            if await send(.automatic, recordsUserChoice: false) { mode = .automatic }
        } catch {
            message = "\(error)"
        }
    }

    func refresh() async {
        helperStatus = client.status
        guard helperStatus == .enabled else { status = nil; return }
        do {
            let s = try await client.fanControlStatus()
            status = s
            if !draftLoaded { loadDraft(from: s.policy); draftLoaded = true }
        } catch {
            message = "\(error)"
        }
    }

    // MARK: Draft ↔ policy

    private func loadDraft(from policy: FanPolicy) {
        switch policy.mode {
        case .automatic:
            mode = .automatic
        case .fixed(let f):
            mode = .fixed
            fixedFraction = f
        case .curve(let s):
            mode = .curve
            points = s.curve.points
            source = s.source
            hysteresis = s.hysteresis
            slew = s.maxSlewRPMPerSecond
            onlyIncrease = s.onlyIncrease
            profile = FanProfile.matching(s.curve)
            points = s.curve.points
        }
    }

    var draftPolicy: FanPolicy {
        switch mode {
        case .automatic: .automatic
        case .fixed: FanPolicy(mode: .fixed(fraction: fixedFraction))
        case .curve:
            FanPolicy(mode: .curve(CurveSettings(curve: FanCurve(points: points), source: source,
                                                 hysteresis: hysteresis, maxSlewRPMPerSecond: slew,
                                                 onlyIncrease: onlyIncrease)))
        }
    }

    /// Called by the curve editor after the user drags a point.
    func userEditedCurve(_ newPoints: [FanCurve.Point]) {
        points = newPoints
        if profile != .custom {
            // Switch to custom without the didSet overwriting the edit.
            let edited = newPoints
            profile = .custom
            points = edited
        }
        if let data = try? StoredFanCurve.encode(points) {
            UserDefaults.standard.set(data, forKey: Self.customCurveKey)
        }
    }

    /// The saved custom curve, including one written by a build that stored a bare point array.
    private static func savedCurve(_ defaults: UserDefaults) -> [FanCurve.Point]? {
        guard let data = defaults.data(forKey: customCurveKey) else { return nil }
        return StoredFanCurve.decode(data)
    }

    func selectProfile(_ p: FanProfile) {
        if p == .custom, let saved = Self.savedCurve(.standard) {
            profile = .custom
            points = saved
        } else {
            profile = p
        }
    }

    /// Re-reads the saved custom curve after settings are imported, so the open curve editor
    /// shows the imported points. An import without a custom curve removes the saved one; the
    /// editor then shows the same default curve as a fresh model.
    func reload() {
        guard profile == .custom else { return }
        if let saved = Self.savedCurve(.standard) {
            points = saved
        } else {
            points = Self.defaultPoints
        }
    }

    func addPoint() {
        guard points.count < 12 else { return }
        let sorted = points.sorted { $0.celsius < $1.celsius }
        guard let (a, b) = zip(sorted, sorted.dropFirst()).max(by: { ($0.1.celsius - $0.0.celsius) < ($1.1.celsius - $1.0.celsius) })
        else { return }
        userEditedCurve(sorted + [FanCurve.Point(celsius: (a.celsius + b.celsius) / 2, fraction: (a.fraction + b.fraction) / 2)])
    }

    func removePoint() {
        guard points.count > 2 else { return }
        var sorted = points.sorted { $0.celsius < $1.celsius }
        sorted.remove(at: sorted.count / 2)
        userEditedCurve(sorted)
    }

    // MARK: Actions

    func apply() async {
        guard moduleEnabled else { return }
        await send(draftPolicy)
    }

    func restoreAutomatic() async {
        mode = .automatic
        await send(.automatic)
    }

    // MARK: Experimental opt-in

    /// Records the user's answer to the warning on the fan page. Turning it on applies nothing: the
    /// user still presses Apply, and an automatic rule that was already enabled keeps working as it
    /// did. Turning it off hands the fans back to the firmware at once and leaves the saved base
    /// policy alone, so the choice survives if the user turns it on again.
    func setExperimentalConsent(_ granted: Bool) async {
        let consent = experimentalConsent
        guard consent.requiresConsent, granted != consent.hasConsented else { return }
        consent.hasConsented = granted
        // A hand-back that was still waiting is moot once the user agrees, and it must not make
        // automatic switching send the saved base policy: agreeing applies nothing by itself.
        consent.needsHandback = false
        guard !granted else { return }
        consent.needsHandback = true
        await handBackUnverifiedPolicy()
    }

    /// Sends firmware control once, while the Helper holds a policy this Mac may no longer keep.
    /// A request that fails leaves `needsHandback` set, and the automatic switching retries it.
    private func handBackUnverifiedPolicy() async {
        // A policy sent just before the switch moved finishes first, then is replaced.
        while isApplying, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, client.status == .enabled else { return }
        do {
            let current = try await client.fanControlStatus()
            status = current
            guard experimentalConsent.shouldHandBack(current: current.policy) else {
                experimentalConsent.needsHandback = false
                return
            }
            if await send(.automatic, recordsUserChoice: false) {
                mode = .automatic
                experimentalConsent.needsHandback = false
                message = String(localized: "Fans return to automatic system control while this is off.")
            }
        } catch {
            message = "\(error)"
        }
    }

    @discardableResult
    private func send(_ policy: FanPolicy, recordsUserChoice: Bool = true) async -> Bool {
        // Model-level re-entry guard: apply/restore must not stack two in-flight sends
        // that both refresh on completion and overwrite each other's message.
        guard !isApplying else { return false }
        // The gate belongs here rather than on the buttons: the fan window, the panel's preset
        // buttons and automatic switching all send through this method, and a locked control that
        // is somehow reached must still not write the SMC.
        guard experimentalConsent.allows(policy) else {
            message = String(localized: "Experimental fan control is off. Turn it on before changing fan speeds on this Mac.")
            return false
        }
        isApplying = true
        defer { isApplying = false }
        do {
            try await client.applyFanPolicy(policy)
            if recordsUserChoice { onUserApplied?(policy) }
            message = String(localized: "Applied")
            await refresh()
            return true
        } catch {
            message = "\(error)"
            return false
        }
    }
}
