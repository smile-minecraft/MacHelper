import Foundation

/// Who may write fan speeds at all.
///
/// Fan control on Intel Macs has never been verified on real hardware, and every manual policy ends
/// up writing to the SMC. An Intel Mac therefore stays on firmware control until the user reads the
/// warning and turns the experimental switch on; Apple Silicon behaves exactly as before.
///
/// The App owns the two facts the gate needs (which chip this is, and whether the user agreed);
/// this type only decides, so the rules stay testable without a Mac of each kind.
public enum ExperimentalFanGate {
    /// Whether this Mac needs the user's explicit agreement before any non-automatic policy is sent.
    ///
    /// An unrecognised brand string is not a reason to ask: a new Apple chip that `ChipFamily` cannot
    /// name yet is still Apple Silicon, and the kernel says so on its own.
    public static func requiresConsent(isIntel: Bool, isARM64Hardware: Bool) -> Bool {
        isIntel || !isARM64Hardware
    }

    /// Whether `policy` may be sent. Firmware control is always allowed: it is what the gate falls
    /// back to, and the hand-back has to work before the user has agreed to anything.
    public static func allows(_ policy: FanPolicy, requiresConsent: Bool, hasConsented: Bool) -> Bool {
        guard !policy.isAutomatic else { return true }
        return !requiresConsent || hasConsented
    }

    /// Whether the Helper is running a policy this Mac may not keep and it has to be handed back.
    public static func shouldHandBack(current: FanPolicy, requiresConsent: Bool, hasConsented: Bool) -> Bool {
        !allows(current, requiresConsent: requiresConsent, hasConsented: hasConsented)
    }

    /// The policy a pass may actually send: the asked-for one when it is allowed, firmware control
    /// otherwise. Used by automatic switching, which must not stay quiet while a blocked rule
    /// would otherwise leave a manual policy running.
    public static func effectivePolicy(_ policy: FanPolicy, requiresConsent: Bool, hasConsented: Bool) -> FanPolicy {
        allows(policy, requiresConsent: requiresConsent, hasConsented: hasConsented) ? policy : .automatic
    }
}

extension FanPolicy {
    /// Firmware control: the only mode that needs neither the user's consent nor the app.
    public var isAutomatic: Bool {
        if case .automatic = mode { return true }
        return false
    }
}
