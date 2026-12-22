import FanControl
import Foundation
import Observation
import SMCKit

/// The opt-in for fan control on Macs where MacHelper has never verified it (Intel).
///
/// Every manual policy ends up writing fan speeds to the SMC, so an Intel Mac stays on firmware
/// control until the user has read the warning and switched this on. Apple Silicon needs nothing:
/// `ExperimentalFanGate.requiresConsent` is false there, the switch is not drawn, and every policy
/// behaves exactly as before.
///
/// The answer lives in the app's own defaults and is deliberately missing from
/// `FanSettingsPayload`: agreeing on one Mac says nothing about another, so it must not travel with
/// a settings backup.
@MainActor
@Observable
final class ExperimentalFanConsent {
    static let shared = ExperimentalFanConsent()

    nonisolated static let consentKey = "fan.experimentalConsent.v1"

    /// Whether this Mac needs the user's agreement before any policy other than firmware control.
    let requiresConsent: Bool

    /// The user's answer. Only `FanControlModel.setExperimentalConsent` writes it, so withdrawing
    /// the consent can hand the fans back in the same pass.
    var hasConsented: Bool {
        didSet {
            guard hasConsented != oldValue else { return }
            defaults.set(hasConsented, forKey: Self.consentKey)
            generation += 1
        }
    }

    /// Bumped on every change of the answer. Automatic switching forgets the policy it last
    /// confirmed when this moves, so granting the consent applies nothing by itself.
    private(set) var generation = 0

    /// Set when the Helper may be running a policy this Mac may no longer send. Automatic switching
    /// retries the hand-back on its next pass until one lands, so a failed request is not the end.
    var needsHandback = false

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         chip: ChipFamily = .current,
         isARM64Hardware: Bool = ExperimentalFanConsent.hardwareIsARM64) {
        self.defaults = defaults
        let isIntel = chip == .intel
        requiresConsent = ExperimentalFanGate.requiresConsent(isIntel: isIntel, isARM64Hardware: isARM64Hardware)
        hasConsented = defaults.bool(forKey: Self.consentKey)
    }

    /// `hw.optional.arm64` is 1 only on Apple Silicon, and it answers for a chip whose brand string
    /// MacHelper cannot name yet. A brand string alone is not proof of the hardware.
    nonisolated static var hardwareIsARM64: Bool {
        sysctlInt("hw.optional.arm64") == 1
    }

    /// Whether anything other than firmware control may be sent right now. The UI uses it to lock
    /// its controls; the sends ask `allows` on their own, so a lock that is missed changes nothing.
    var isUnlocked: Bool {
        !requiresConsent || hasConsented
    }

    func allows(_ policy: FanPolicy) -> Bool {
        ExperimentalFanGate.allows(policy, requiresConsent: requiresConsent, hasConsented: hasConsented)
    }

    func effectivePolicy(for policy: FanPolicy) -> FanPolicy {
        ExperimentalFanGate.effectivePolicy(policy, requiresConsent: requiresConsent, hasConsented: hasConsented)
    }

    /// Whether a hand-back still has to be sent: the Helper may be running a policy this Mac may not
    /// keep, and the user has not agreed to it.
    ///
    /// Only the blocked state counts. Once the user agrees, the waiting hand-back is moot, and it must
    /// not give automatic switching a reason to speak up: agreeing applies nothing by itself.
    var pendingHandback: Bool { needsHandback && !isUnlocked }

    func shouldHandBack(current: FanPolicy) -> Bool {
        ExperimentalFanGate.shouldHandBack(current: current, requiresConsent: requiresConsent, hasConsented: hasConsented)
    }
}
