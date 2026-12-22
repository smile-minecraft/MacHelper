import Testing
@testable import FanControl

@Suite struct ExperimentalFanGateTests {
    private let fixed = FanPolicy(mode: .fixed(fraction: 0.5))
    private let curve = FanPolicy(mode: .curve(CurveSettings(
        curve: FanCurve(points: [FanCurve.Point(celsius: 40, fraction: 0.2),
                                 FanCurve.Point(celsius: 80, fraction: 0.9)]),
        source: .hottest, hysteresis: 3, maxSlewRPMPerSecond: 300, onlyIncrease: true)))

    private func requiresConsent(isIntel: Bool, isARM64Hardware: Bool) -> Bool {
        ExperimentalFanGate.requiresConsent(isIntel: isIntel, isARM64Hardware: isARM64Hardware)
    }

    private func allows(_ policy: FanPolicy, requiresConsent: Bool, hasConsented: Bool) -> Bool {
        ExperimentalFanGate.allows(policy, requiresConsent: requiresConsent, hasConsented: hasConsented)
    }

    // MARK: Which Macs need the user's agreement

    @Test func intelNeedsConsent() {
        #expect(requiresConsent(isIntel: true, isARM64Hardware: false))
    }

    @Test func appleSiliconNeverNeedsConsent() {
        #expect(!requiresConsent(isIntel: false, isARM64Hardware: true))
    }

    /// A brand string the chip parser cannot name yet is still Apple Silicon, and stays as it was.
    @Test func anUnrecognisedChipThatIsARM64NeedsNoConsent() {
        #expect(!requiresConsent(isIntel: false, isARM64Hardware: true))
    }

    /// Neither the brand string nor the kernel reports Apple Silicon: nothing here is verified, so ask.
    @Test func hardwareThatIsNotARM64NeedsConsent() {
        #expect(requiresConsent(isIntel: false, isARM64Hardware: false))
    }

    // MARK: Matrix: chip × consent × policy

    @Test func intelWithoutConsentOnlySendsFirmwareControl() {
        #expect(allows(.automatic, requiresConsent: true, hasConsented: false))
        #expect(!allows(fixed, requiresConsent: true, hasConsented: false))
        #expect(!allows(curve, requiresConsent: true, hasConsented: false))
    }

    @Test func intelWithConsentSendsEveryPolicy() {
        #expect(allows(.automatic, requiresConsent: true, hasConsented: true))
        #expect(allows(fixed, requiresConsent: true, hasConsented: true))
        #expect(allows(curve, requiresConsent: true, hasConsented: true))
    }

    @Test func appleSiliconSendsEveryPolicyWithoutConsent() {
        #expect(allows(.automatic, requiresConsent: false, hasConsented: false))
        #expect(allows(fixed, requiresConsent: false, hasConsented: false))
        #expect(allows(curve, requiresConsent: false, hasConsented: false))
    }

    /// The stored agreement is not consulted on a Mac that needs none.
    @Test func appleSiliconIgnoresAStoredConsent() {
        #expect(allows(fixed, requiresConsent: false, hasConsented: true))
        #expect(allows(curve, requiresConsent: false, hasConsented: true))
    }

    // MARK: Hand-back

    @Test func aBlockedManualPolicyIsHandedBack() {
        #expect(ExperimentalFanGate.shouldHandBack(current: fixed, requiresConsent: true, hasConsented: false))
        #expect(ExperimentalFanGate.shouldHandBack(current: curve, requiresConsent: true, hasConsented: false))
    }

    @Test func firmwareControlIsNotHandedBack() {
        #expect(!ExperimentalFanGate.shouldHandBack(current: .automatic, requiresConsent: true, hasConsented: false))
    }

    @Test func anAllowedPolicyIsNeverHandedBack() {
        #expect(!ExperimentalFanGate.shouldHandBack(current: fixed, requiresConsent: true, hasConsented: true))
        #expect(!ExperimentalFanGate.shouldHandBack(current: curve, requiresConsent: false, hasConsented: false))
    }

    // MARK: What automatic switching may send

    @Test func automaticSwitchingFallsBackToFirmwareControl() {
        #expect(ExperimentalFanGate.effectivePolicy(curve, requiresConsent: true, hasConsented: false) == .automatic)
        #expect(ExperimentalFanGate.effectivePolicy(curve, requiresConsent: true, hasConsented: true) == curve)
        #expect(ExperimentalFanGate.effectivePolicy(curve, requiresConsent: false, hasConsented: false) == curve)
        #expect(ExperimentalFanGate.effectivePolicy(.automatic, requiresConsent: true, hasConsented: false) == .automatic)
    }

    @Test func automaticIsRecognisedOnEveryFanPolicy() {
        #expect(FanPolicy.automatic.isAutomatic)
        #expect(!fixed.isAutomatic)
        #expect(!curve.isAutomatic)
    }
}
