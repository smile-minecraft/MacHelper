import Foundation
import Testing
@testable import FanControl

/// The Helper reads every sensor through one `max()`. When all of them fail that value is `nil`,
/// and a fixed speed or a curve must not keep running blind: with no thermometer the fans belong
/// to the firmware. These checks pin the fail-closed valve and its agreement with the curve
/// controller's own latch. The generator lives in this file so it cannot collide with another
/// target's helpers.
@Suite struct FanSafetyFailClosedTests {
    @Test func missingSensorsTripTheValve() {
        #expect(FanSafetyValve.isTripped(latched: false, hottest: nil, limits: .standard))
        #expect(FanSafetyValve.isTripped(latched: true, hottest: nil, limits: .standard))
        #expect(FanSafetyValve.isTripped(latched: false, hottest: .nan, limits: .standard))
        #expect(FanSafetyValve.isTripped(latched: false, hottest: .infinity, limits: .standard))
        #expect(FanSafetyValve.isTripped(latched: true, hottest: -.infinity, limits: .standard))
    }

    @Test func valveKeepsItsResumeHysteresis() {
        let limits = SafetyLimits.standard
        #expect(!FanSafetyValve.isTripped(latched: false, hottest: limits.releaseAboveCelsius - 0.5, limits: limits))
        #expect(FanSafetyValve.isTripped(latched: false, hottest: limits.releaseAboveCelsius, limits: limits))
        // A trip holds past the release point until the sensor is back under the resume point.
        #expect(FanSafetyValve.isTripped(latched: true, hottest: limits.resumeBelowCelsius, limits: limits))
        #expect(!FanSafetyValve.isTripped(latched: true, hottest: limits.resumeBelowCelsius - 0.5, limits: limits))
    }

    @Test func valveMatchesTheCurveControllerLatch() {
        let failure = FanSafetyFailClosedProbe.latchSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func nonFiniteSilenceFailsClosedToAutomatic() {
        let fixed = FanPolicy(mode: .fixed(fraction: 0.4))
        // An unreadable silence period cannot prove the app is alive, so the fixed speed ends.
        #expect(FanHeartbeatDecision.policy(afterSilence: .nan, current: fixed, timeout: 30) == .automatic)
        #expect(FanHeartbeatDecision.policy(afterSilence: .infinity, current: fixed, timeout: 30) == .automatic)
        #expect(FanHeartbeatDecision.policy(afterSilence: -.infinity, current: fixed, timeout: 30) == .automatic)
        let failure = FanSafetyFailClosedProbe.silenceSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }
}

private enum FanSafetyFailClosedProbe {
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func iterations() -> Int {
        if let raw = ProcessInfo.processInfo.environment["FAN_SAFETY_ITERATIONS"], let n = Int(raw), n > 0 {
            return min(n, 200)
        }
        return 24
    }

    /// Walks random sensor sequences through both the Helper's valve and the curve controller and
    /// reports the first tick where they disagree about handing the fan back.
    static func latchSequences() -> String? {
        let base: UInt64 = 0xFA17_0001
        for index in 0..<iterations() {
            let seed = base &+ UInt64(index)
            var rng = SplitMix(state: seed)
            let silicon: FanSilicon = Bool.random(using: &rng) ? .intel : .appleSilicon
            let limits = SafetyLimits.for(silicon)
            let curve = FanCurve(points: [.init(celsius: 40, fraction: 0), .init(celsius: 80, fraction: 1)])
            var controller = CurveController(
                settings: CurveSettings(curve: curve, hysteresis: 3, maxSlewRPMPerSecond: 0, onlyIncrease: false),
                limits: limits)
            var tripped = false
            for step in 0..<Int.random(in: 6...14, using: &rng) {
                let hottest: Double?
                switch Int.random(in: 0...6, using: &rng) {
                case 0: hottest = nil
                case 1: hottest = .nan
                case 2: hottest = .infinity
                case 3: hottest = limits.releaseAboveCelsius
                case 4: hottest = limits.resumeBelowCelsius - 0.5
                case 5: hottest = Double.random(in: (limits.resumeBelowCelsius - 8)...(limits.releaseAboveCelsius + 8), using: &rng)
                default: hottest = Double.random(in: 30...60, using: &rng)
                }
                let expect = FanSafetyValve.isTripped(latched: tripped, hottest: hottest, limits: limits)
                let command = controller.step(FanTickInput(
                    sourceCelsius: 60, hottestCelsius: hottest ?? .nan, fanMinRPM: 1000, fanMaxRPM: 5000,
                    firmwareTargetRPM: nil, dt: 1))
                let controllerReleased: Bool
                if case .automatic = command { controllerReleased = true } else { controllerReleased = false }
                if controllerReleased != expect {
                    return "seed=\(seed) step=\(step) hottest=\(String(describing: hottest)) "
                        + "valve=\(expect) controller=\(controllerReleased)"
                }
                tripped = expect
            }
        }
        return nil
    }

    static func silenceSequences() -> String? {
        let fixed = FanPolicy(mode: .fixed(fraction: 0.4))
        let curve = FanPolicy(mode: .curve(CurveSettings(curve: .quiet)))
        let timeout = 30.0
        var rng = SplitMix(state: 0xBEA7_4001)
        for index in 0..<iterations() {
            let silence: TimeInterval
            switch Int.random(in: 0...5, using: &rng) {
            case 0: silence = .nan
            case 1: silence = .infinity
            case 2: silence = -.infinity
            case 3: silence = timeout
            default: silence = Double.random(in: -5...(timeout * 2), using: &rng)
            }
            let current: FanPolicy = Bool.random(using: &rng) ? fixed : (Bool.random(using: &rng) ? .automatic : curve)
            let got = FanHeartbeatDecision.policy(afterSilence: silence, current: current, timeout: timeout)
            // Only a readable silence under the timeout may keep a heartbeat-guarded policy.
            let expect = current.requiresHeartbeat && (!silence.isFinite || silence >= timeout)
                ? FanPolicy.automatic
                : current
            if got != expect {
                return "seed=\(index) silence=\(silence) mode=\(current.mode) got=\(got.mode)"
            }
        }
        return nil
    }
}
