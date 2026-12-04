import Foundation
import Storage
import Testing
@testable import Diagnostics
@testable import MacHelper
@testable import Metrics

/// Health and background-recording state machines: the demo report that must survive the load
/// path, the pure background-recording status decision, the update handoff planner, and the
/// synthetic battery cycle.
@Suite(.serialized)
@MainActor
struct MonitorStateMachineHealthAndRecordingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Health

    @Test func aDemoReportIsNotReplacedByTheLoadPath() async {
        let model = HealthModel()
        let report = HealthReport(swapUsedBytes: 1, uptimeSeconds: 2, diskFreeBytes: 3, diskTotalBytes: 4,
                                  activeBackgroundItems: 5)
        model.showDemo(report: report,
                       diskPoints: [DiskSpacePoint(time: now, free: 1, total: 2)],
                       security: [SecurityCheck(id: "gatekeeper", state: .on)])
        await model.load(history: nil, forceRefresh: true)
        #expect(model.report != nil, "the synthetic report must not be cleared")
        #expect(model.error == nil, "the demo run never reports a load failure")
        #expect(model.loading == false)
        #expect(model.updating == false)
        #expect(model.security?.count == 1)
        model.startScoreUpdates(history: { nil })
    }

    // MARK: - Background recording status

    @Test func backgroundRecordingStatusInvariants() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(40) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let step = BackgroundRecordingStep.randomDecision(using: &local)
            if let failure = step.failure() {
                Issue.record("seed \(sampleSeed) root \(root) \(step) :: \(failure)")
                return
            }
        }
    }

    @Test func updateHandoffPlannerInvariants() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(30) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let intent = local.next() % 2 == 0
            let service = BackgroundRecordingStep.services[Int(local.next() % UInt64(BackgroundRecordingStep.services.count)]
            let hasHeartbeat = local.next() % 2 == 0
            let heartbeatAge = Double(local.next() % 400)
            let heartbeat = hasHeartbeat
                ? MonitorAgentHeartbeat(pid: 1,
                                        lastHeartbeatAt: now.addingTimeInterval(-heartbeatAge),
                                        lastSampleAt: now.addingTimeInterval(-Double(local.next() % 400)))
                : nil
            let handoff = UpdateAgentRestorePlanner.snapshot(enabledIntent: intent,
                                                            serviceStatus: service,
                                                            heartbeat: heartbeat,
                                                            now: now)
            if handoff.wasRunning && !handoff.wasEnabled {
                Issue.record("seed \(sampleSeed) wasRunning implies wasEnabled")
                return
            }
            if handoff.wasEnabled != (intent && service == .enabled) {
                Issue.record("seed \(sampleSeed) wasEnabled \(handoff.wasEnabled) for intent \(intent) status \(service)")
                return
            }
            let restore = UpdateAgentRestorePlanner.restore(handoff: handoff, serviceStatus: service)
            let expected: UpdateAgentRestore
            if !handoff.wasEnabled {
                expected = .stayOff
            } else {
                switch service {
                case .enabled: expected = .republish
                case .notRegistered, .notFound: expected = .reregister
                case .requiresApproval: expected = .stayOff
                }
            }
            if restore != expected {
                Issue.record("seed \(sampleSeed) restore \(restore) != \(expected)")
                return
            }
            if UpdateAgentRestorePlanner.restore(handoff: nil, serviceStatus: service) != .stayOff {
                Issue.record("seed \(sampleSeed) a missing handoff must stay off")
                return
            }
        }
    }

    // MARK: - Synthetic battery

    @Test func theSyntheticBatteryCyclesBetweenDischargeAndCharge() {
        let period = 600.0
        let discharge = 420.0
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(40) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let offset = Double(local.next() % 600_000) / 1_000
            let reading = DemoData.batteryReading(at: Date(timeIntervalSinceReferenceDate: offset))
            let charging = offset.truncatingRemainder(dividingBy: period) >= discharge
            if reading.isCharging != charging || reading.externalPower != charging {
                Issue.record("seed \(sampleSeed) offset \(offset) charging \(reading.isCharging)")
                return
            }
            if !(0.62...0.86).contains(reading.charge) {
                Issue.record("seed \(sampleSeed) offset \(offset) charge \(reading.charge) outside the cycle")
                return
            }
            if let watts = reading.watts {
                if charging && watts <= 0 { Issue.record("seed \(sampleSeed) charging at \(watts) W"); return }
                if !charging && watts >= 0 { Issue.record("seed \(sampleSeed) discharging at \(watts) W"); return }
            }
        }
    }
}

private struct BackgroundRecordingStep: CustomStringConvertible {
    static let services: [BackgroundServiceStatus] = [
        .notRegistered, .requiresApproval, .enabled, .notFound,
    ]

    var profileEnabled: Bool
    var serviceStatus: BackgroundServiceStatus
    var enabledModuleCount: Int
    var processCollectionEnabled: Bool
    var heartbeatAge: Double?
    var lastError: String?
    var lastSampleAge: Double?
    var lastCapacitySampleAge: Double?
    var advance: Double

    var description: String {
        "profile=\(profileEnabled) service=\(serviceStatus) modules=\(enabledModuleCount) process=\(processCollectionEnabled) beatAge=\(String(describing: heartbeatAge)) error=\(lastError ?? "-") sampleAge=\(String(describing: lastSampleAge)) capacityAge=\(String(describing: lastCapacitySampleAge)) advance=\(advance)"
    }

    static func randomDecision(using rng: inout MonitorStateMachineHarness.SplitMix64) -> Self {
        Self(profileEnabled: rng.next() % 4 != 0,
             serviceStatus: services[Int(rng.next() % UInt64(services.count))],
             enabledModuleCount: Int(rng.next() % 3),
             processCollectionEnabled: rng.next() % 2 == 0,
             heartbeatAge: rng.next() % 3 == 0 ? nil : Double(rng.next() % 400),
             lastError: rng.next() % 5 == 0 ? "write failed" : nil,
             lastSampleAge: rng.next() % 2 == 0 ? nil : Double(rng.next() % 400),
             lastCapacitySampleAge: rng.next() % 2 == 0 ? nil : Double(rng.next() % 9_000),
             advance: Double(rng.next() % 8_000))
    }

    func failure() -> String? {
        let heartbeat: MonitorAgentHeartbeat? = heartbeatAge.map {
            MonitorAgentHeartbeat(pid: 1,
                                  lastHeartbeatAt: Date(timeIntervalSince1970: 1_800_000_000 - $0),
                                  lastSampleAt: lastSampleAge.map { age in Date(timeIntervalSince1970: 1_800_000_000 - age) },
                                  lastCapacitySampleAt: lastCapacitySampleAge.map { age in Date(timeIntervalSince1970: 1_800_000_000 - age) },
                                  lastError: lastError)
        }
        // The decision is evaluated twice on the same input, once now and once after the clock
        // has moved; a stale heartbeat must not keep claiming "running".
        let first = BackgroundRecordingStatus.evaluate(serviceStatus: serviceStatus,
                                                       profileEnabled: profileEnabled,
                                                       enabledModuleCount: enabledModuleCount,
                                                       processCollectionEnabled: processCollectionEnabled,
                                                       heartbeat: heartbeat,
                                                       now: Date(timeIntervalSince1970: 1_800_000_000))
        let later = BackgroundRecordingStatus.evaluate(serviceStatus: serviceStatus,
                                                      profileEnabled: profileEnabled,
                                                      enabledModuleCount: enabledModuleCount,
                                                      processCollectionEnabled: processCollectionEnabled,
                                                      heartbeat: heartbeat,
                                                      now: Date(timeIntervalSince1970: 1_800_000_000 + advance))

        if !profileEnabled, first != .notEnabled { return "a disabled profile must read notEnabled, got \(first)" }
        if profileEnabled, serviceStatus == .requiresApproval, first != .pendingApproval {
            return "approval needed but got \(first)"
        }
        if profileEnabled, serviceStatus == .notRegistered || serviceStatus == .notFound {
            guard case .failed(let reason) = first, !reason.isEmpty else {
                return "a missing service must read failed, got \(first)"
            }
        }
        if profileEnabled, serviceStatus == .enabled, heartbeat == nil {
            if first != .stopped { return "no heartbeat must read stopped, got \(first)" }
        }
        if profileEnabled, serviceStatus == .enabled, let lastError {
            guard case .failed(let reason) = first, reason == lastError else {
                return "a recorded error must win, got \(first)"
            }
        }
        if case .running = first {
            guard profileEnabled, serviceStatus == .enabled, heartbeat != nil, lastError == nil else {
                return "running without an enabled service and a healthy heartbeat"
            }
            let beatAge = heartbeatAge ?? 0
            guard beatAge <= 120 else { return "running with a stale heartbeat (\(beatAge) s)" }
        }
        if case .running = first, advance > 300, heartbeatAge != nil {
            if case .running = later {
                return "running survived \(advance) s without a new heartbeat"
            }
        }
        return nil
    }
}

private enum MonitorStateMachineHarness {
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func iterations(_ fallback: Int) -> Int {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_ITERATIONS"],
           let value = Int(raw), value > 0 {
            return value
        }
        return fallback
    }

    static func rootSeed() -> UInt64 {
        if let raw = ProcessInfo.processInfo.environment["MONITOR_STATE_MACHINE_SEED"],
           let value = UInt64(raw) {
            return value
        }
        return 0x4D4F4E5354415445
    }
}
