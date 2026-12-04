import Foundation
import Testing
@testable import FanControl

/// Property checks for the fan state machines: curve control, safety latch, heartbeat, hand-back,
/// and automatic profile switching. The generator, shrinker and seed live in this file so they
/// cannot collide with another target's helpers.
@Suite struct EngineStateMachineFanTests {
    @Test func safetyLatchHoldsUntilTheResumePoint() {
        let failure = EngineStateMachineFanProbe.safetySequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func hysteresisDoesNotOscillateInsideTheDeadBand() {
        let failure = EngineStateMachineFanProbe.hysteresisSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func presetCurvesStayOrdered() {
        let failure = EngineStateMachineFanProbe.presetOrder()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func decodedCurveKeepsPointOrder() throws {
        let original = FanCurve(points: [.init(celsius: 40, fraction: 1), .init(celsius: 100, fraction: 0)])
        let data = try JSONEncoder().encode(original)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var points = try #require(json["points"] as? [[String: Any]])
        points.swapAt(0, 1)
        var swapped = json
        swapped["points"] = points
        let decoded = try JSONDecoder().decode(FanCurve.self, from: JSONSerialization.data(withJSONObject: swapped))
        #expect(decoded.points.map(\.celsius) == [40, 100])
        #expect(decoded.fraction(at: 40) == 1)
        #expect(abs(decoded.fraction(at: 70) - 0.5) < 0.000_001)
    }

    @Test func heartbeatReleasesFixedSpeedAtTheTimeout() {
        let failure = EngineStateMachineFanProbe.heartbeatSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func handbackDraftStaysPutWhenTheSendFails() {
        #expect(!FanHandbackDecision.keepAutomaticDraft(sendSucceeded: false))
        #expect(FanHandbackDecision.keepAutomaticDraft(sendSucceeded: true))
        let failure = EngineStateMachineFanProbe.handbackSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func userApplyIsWhatTheHelperConfirmed() {
        let failure = EngineStateMachineFanProbe.userApplySequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func switchDecisionMatchesTheSingleInFlightRule() {
        let failure = EngineStateMachineFanProbe.switchSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }
}

private enum EngineStateMachineFanProbe {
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
        if let raw = ProcessInfo.processInfo.environment["ENGINE_STATE_MACHINE_ITERATIONS"], let n = Int(raw), n > 0 {
            return min(n, 200)
        }
        return 24
    }

    static func safetySequences() -> String? {
        let base: UInt64 = 0x5AFE_7001
        for index in 0..<iterations() {
            let seed = base &+ UInt64(index)
            var rng = SplitMix(state: seed)
            let silicon: FanSilicon = Bool.random(using: &rng) ? .intel : .appleSilicon
            let limits = SafetyLimits.for(silicon)
            let count = Int.random(in: 8...18, using: &rng)
            var hottest: [Double] = []
            for _ in 0..<count {
                switch Int.random(in: 0...5, using: &rng) {
                case 0: hottest.append(.nan)
                case 1: hottest.append(.infinity)
                case 2: hottest.append(limits.resumeBelowCelsius)
                case 3: hottest.append(limits.releaseAboveCelsius)
                case 4: hottest.append(Double.random(in: (limits.resumeBelowCelsius - 5)...(limits.releaseAboveCelsius + 5), using: &rng))
                default: hottest.append(Double.random(in: 40...90, using: &rng))
                }
            }
            if let failure = safetyFailure(seed: seed, silicon: silicon, hottest: hottest) {
                let shrunk = shrink(hottest) { safetyFailure(seed: seed, silicon: silicon, hottest: $0) != nil }
                let text = shrunk.map { $0.isFinite ? String(format: "%.2f", $0) : String(describing: $0) }.joined(separator: ", ")
                return "\(failure) shrunk=[\(text)] silicon=\(silicon)"
            }
        }
        return nil
    }

    static func safetyFailure(seed: UInt64, silicon: FanSilicon, hottest: [Double]) -> String? {
        let limits = SafetyLimits.for(silicon)
        let curve = FanCurve(points: [.init(celsius: 40, fraction: 0), .init(celsius: 80, fraction: 1)])
        var controller = CurveController(
            settings: CurveSettings(curve: curve, hysteresis: 3, maxSlewRPMPerSecond: 0, onlyIncrease: false),
            limits: limits)
        var latched = false
        for (index, hot) in hottest.enumerated() {
            if latched, hot.isFinite, hot < limits.resumeBelowCelsius { latched = false }
            if !latched, !hot.isFinite || hot >= limits.releaseAboveCelsius { latched = true }
            let source = 60.0
            let command = controller.step(FanTickInput(
                sourceCelsius: source, hottestCelsius: hot, fanMinRPM: 1000, fanMaxRPM: 5000,
                firmwareTargetRPM: nil, dt: 1))
            let expectAutomatic = latched || !source.isFinite
            switch command {
            case .automatic where !expectAutomatic:
                return "seed=\(seed) step=\(index) expected manual, got automatic hot=\(hot)"
            case .manual where expectAutomatic:
                return "seed=\(seed) step=\(index) expected automatic, got manual hot=\(hot) latched=\(latched)"
            case .manual(let rpm):
                if !rpm.isFinite || rpm < 1000 || rpm > 5000 {
                    return "seed=\(seed) step=\(index) rpm \(rpm) outside 1000...5000"
                }
            case .automatic:
                break
            }
        }
        return nil
    }

    static func shrink(_ values: [Double], fails: ([Double]) -> Bool) -> [Double] {
        var current = values
        guard fails(current) else { return current }
        var index = 0
        while index < current.count, current.count > 1 {
            var trial = current
            trial.remove(at: index)
            if fails(trial) { current = trial } else { index += 1 }
        }
        return current
    }

    static func hysteresisSequences() -> String? {
        let curve = FanCurve(points: [.init(celsius: 40, fraction: 0), .init(celsius: 80, fraction: 1)])
        let base: UInt64 = 0x4753_1001
        for index in 0..<iterations() {
            let seed = base &+ UInt64(index)
            var rng = SplitMix(state: seed)
            var controller = CurveController(settings: CurveSettings(
                curve: curve, hysteresis: 3, maxSlewRPMPerSecond: 0, onlyIncrease: false))
            var temperature = Double.random(in: 50...75, using: &rng)
            var peak = temperature
            var lastRPM = rpm(of: controller.step(tick(temperature)))
            var trace = [String(format: "%.2f", temperature)]
            for _ in 0..<16 {
                // Noise stays inside the 3 °C dead band under the highest temperature seen, so a correct
                // hysteresis latch must not walk the commanded speed back down.
                let next = min(100, max(temperature + Double.random(in: -2.5...2.5, using: &rng), peak - 2))
                temperature = next
                peak = max(peak, temperature)
                let command = controller.step(tick(temperature))
                guard case .manual(let value) = command, value + 0.001 >= lastRPM else {
                    return "seed=\(seed) rpm fell inside the dead band events=[\(trace.joined(separator: ", ")), \(String(format: "%.2f", temperature))]"
                }
                lastRPM = value
                trace.append(String(format: "%.2f", temperature))
            }
        }
        return nil
    }

    static func presetOrder() -> String? {
        var rng = SplitMix(state: 0xC0FF_EE01)
        for _ in 0..<80 {
            let celsius = Double.random(in: 0...120, using: &rng)
            let quiet = FanCurve.quiet.fraction(at: celsius)
            let balanced = FanCurve.balanced.fraction(at: celsius)
            let performance = FanCurve.performance.fraction(at: celsius)
            if quiet > balanced + 0.000_001 || balanced > performance + 0.000_001 {
                return "preset order broken at \(celsius): quiet=\(quiet) balanced=\(balanced) performance=\(performance)"
            }
            if quiet < 0 || performance > 1 { return "fraction out of range at \(celsius)" }
        }
        return nil
    }

    static func heartbeatSequences() -> String? {
        let fixed = FanPolicy(mode: .fixed(fraction: 0.4))
        let curve = FanPolicy(mode: .curve(CurveSettings(curve: .quiet)))
        let timeout = 30.0
        if FanHeartbeatDecision.policy(afterSilence: timeout, current: fixed, timeout: timeout) != .automatic {
            return "seed=heartbeat silence=30 fixed speed still held"
        }
        var rng = SplitMix(state: 0xBEA7_0001)
        for _ in 0..<iterations() {
            let silence = Double.random(in: -5...90, using: &rng)
            let current: FanPolicy = Bool.random(using: &rng) ? fixed : (Bool.random(using: &rng) ? .automatic : curve)
            let got = FanHeartbeatDecision.policy(afterSilence: silence, current: current, timeout: timeout)
            let expect = current.requiresHeartbeat && silence.isFinite && silence >= timeout ? FanPolicy.automatic : current
            if got != expect {
                return "seed=heartbeat silence=\(silence) mode=\(current.mode) got=\(got.mode)"
            }
        }
        return nil
    }

    static func handbackSequences() -> String? {
        var bits = SplitMix(state: 0xA11D_8AC0)
        for _ in 0..<iterations() {
            let cancelled = Bool.random(using: &bits)
            let moduleEnabled = Bool.random(using: &bits)
            let helperEnabled = Bool.random(using: &bits)
            let automatic = Bool.random(using: &bits)
            let got = FanHandbackDecision.shouldSendAutomatic(
                cancelled: cancelled, moduleEnabled: moduleEnabled, helperEnabled: helperEnabled, policyIsAutomatic: automatic)
            let expect = !cancelled && !moduleEnabled && helperEnabled && !automatic
            if got != expect {
                return "handback cancelled=\(cancelled) module=\(moduleEnabled) helper=\(helperEnabled) automatic=\(automatic)"
            }
        }
        return nil
    }

    static func userApplySequences() -> String? {
        let rule = FanAutoRule(trigger: .onBattery, target: .quiet)
        let policies: [FanPolicy] = [.automatic, FanPolicy(mode: .fixed(fraction: 0.2)), rule.target.policy]
        var rng = SplitMix(state: 0xA991_0001)
        for index in 0..<iterations() {
            var memory = FanAutoSwitchMemory()
            var trace: [String] = []
            for _ in 0..<10 {
                if Bool.random(using: &rng) {
                    memory.activeRule = memory.activeRule == nil ? rule : nil
                    trace.append(memory.activeRule == nil ? "rule-off" : "rule-on")
                }
                let policy = policies[Int.random(in: 0..<policies.count, using: &rng)]
                memory.userApplied(policy)
                trace.append("apply")
                if memory.applied != policy {
                    return "seed=\(0xA991_0001 &+ UInt64(index)) events=[\(trace.joined(separator: ", "))] confirmed policy was dropped while a rule was \(memory.activeRule == nil ? "off" : "on")"
                }
            }
        }
        return nil
    }

    static func switchSequences() -> String? {
        let performance = FanAutoRule.Target.performance.policy
        let quiet = FanAutoRule.Target.quiet.policy
        let policies: [FanPolicy] = [.automatic, performance, quiet, FanPolicy(mode: .fixed(fraction: 0.5))]
        var rng = SplitMix(state: 0x5A17_0001)
        for _ in 0..<iterations() {
            let policy = policies[Int.random(in: 0..<policies.count, using: &rng)]
            let applied = Bool.random(using: &rng) ? nil : policies[Int.random(in: 0..<policies.count, using: &rng)]
            let applying = Bool.random(using: &rng) ? nil : policies[Int.random(in: 0..<policies.count, using: &rng)]
            let helper = Bool.random(using: &rng)
            let context = Bool.random(using: &rng)
            let got = FanAutoSwitchDecision.shouldApply(
                policy: policy, applied: applied, applying: applying, helperEnabled: helper, hasRuleContext: context)
            let expect = helper && applying == nil && policy != applied && (context || applied != nil)
            if got != expect {
                return "switch policy mismatch helper=\(helper) context=\(context)"
            }
        }
        return nil
    }

    static func tick(_ t: Double) -> FanTickInput {
        FanTickInput(sourceCelsius: t, hottestCelsius: t, fanMinRPM: 1000, fanMaxRPM: 5000, firmwareTargetRPM: nil, dt: 1)
    }

    static func rpm(of command: FanCommand) -> Double {
        if case .manual(let rpm) = command { return rpm }
        return -1
    }
}
