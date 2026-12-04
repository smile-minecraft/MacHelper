import Foundation
import Testing
@testable import Diagnostics

/// Parallel and serial security checks must agree. The generator, seed and shrinker stay in this
/// file so another perf suite can keep its own copy without a shared top-level name.
private enum LaunchPerfAuditHarness {
    struct RNG: Sendable {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func int(_ upper: Int) -> Int {
            precondition(upper > 0)
            return Int(next() % UInt64(upper))
        }

        mutating func bool() -> Bool { next() & 1 == 1 }
    }

    struct Script: Equatable, Sendable, CustomStringConvertible {
        var id: String
        var output: String?
        var failed: Bool
        var duration: TimeInterval

        var description: String {
            "id=\(id) failed=\(failed) duration=\(duration) output=\(output ?? "nil")"
        }
    }

    static let ids = ["gatekeeper", "filevault", "firewall", "sip", "xprotect", "custom"]
    static let outputs = [
        "assessments enabled",
        "assessments disabled",
        "FileVault is On.",
        "FileVault is Off.",
        "Firewall is enabled. (State = 1)",
        "System Integrity Protection status: enabled.",
        "System Integrity Protection status: disabled.",
        "Version: 5347 Installed: 2026-06-18 01:12:21 +0000",
        "",
        "not a reading",
    ]

    static func scripts(_ rng: inout RNG, count: Int) -> [Script] {
        (0..<count).map { index in
            let id = ids[rng.int(ids.count)] + "-\(index)"
            let failed = rng.bool() && rng.bool()
            let timedOut = rng.bool()
            let duration = timedOut ? 2.0 : TimeInterval(rng.int(8)) / 10
            let output: String? = failed || rng.bool() ? nil : outputs[rng.int(outputs.count)]
            return Script(id: id, output: output, failed: failed, duration: duration)
        }
    }

    static func checks(_ scripts: [Script], timeout: TimeInterval) -> [SecurityCheck] {
        let resolved = scripts.map {
            SecurityAudit.resolve(id: $0.id, output: $0.output, failed: $0.failed,
                                  duration: $0.duration, timeout: timeout)
        }
        return SecurityAudit.ordered(resolved, ids: scripts.map(\.id))
    }

    /// Drops scripts from the end and clears outputs until the mismatch disappears, so the
    /// failure log is the smallest case that still disagrees.
    static func shrink(_ scripts: [Script], timeout: TimeInterval) -> [Script] {
        var current = scripts
        func mismatches(_ candidate: [Script]) -> Bool {
            let serial = checks(candidate, timeout: timeout)
            var shuffled = candidate
            shuffled.reverse()
            let parallel = SecurityAudit.ordered(
                shuffled.map {
                    SecurityAudit.resolve(id: $0.id, output: $0.output, failed: $0.failed,
                                           duration: $0.duration, timeout: timeout)
                },
                ids: candidate.map(\.id))
            return serial != parallel
        }
        var index = current.count
        while index > 0 {
            index -= 1
            var dropped = current
            dropped.remove(at: index)
            if !dropped.isEmpty && mismatches(dropped) { current = dropped }
        }
        for index in current.indices {
            var cleared = current
            cleared[index].output = nil
            if mismatches(cleared) { current = cleared }
        }
        return current
    }

    static func caseCount() -> Int {
        if let raw = ProcessInfo.processInfo.environment["LAUNCH_PERF_CASES"], let value = Int(raw), value > 0 {
            return value
        }
        return 24
    }

    static func seed() -> UInt64 {
        if let raw = ProcessInfo.processInfo.environment["LAUNCH_PERF_SEED"], let value = UInt64(raw) {
            return value
        }
        return 0x4C41_554E_4348
    }
}

@Suite struct LaunchPerfSecurityAuditTests {
    @Test func parallelAndSerialResolveTheSameChecks() {
        let seed = LaunchPerfAuditHarness.seed()
        var rng = LaunchPerfAuditHarness.RNG(seed: seed)
        let timeout: TimeInterval = 1
        for _ in 0..<LaunchPerfAuditHarness.caseCount() {
            let caseSeed = rng.next()
            var local = LaunchPerfAuditHarness.RNG(seed: caseSeed)
            let scripts = LaunchPerfAuditHarness.scripts(&local, count: 1 + local.int(6))
            let jobs = scripts.map { script in
                SecurityAudit.Job(id: script.id) {
                    SecurityAudit.resolve(id: script.id, output: script.output, failed: script.failed,
                                           duration: script.duration, timeout: timeout)
                }
            }
            let serial = SecurityAudit.run(jobs: jobs, timeout: 2, parallel: false)
            let parallel = SecurityAudit.run(jobs: jobs, timeout: 2, parallel: true)
            if serial != parallel {
                let shrunk = LaunchPerfAuditHarness.shrink(scripts, timeout: timeout)
                print("LAUNCH_PERF_SEED=\(caseSeed) scripts=\(scripts) shrunk=\(shrunk)")
                Issue.record("parallel and serial audits diverged for seed \(caseSeed): \(shrunk)")
                return
            }
            #expect(serial.map(\.id) == scripts.map(\.id))
        }
    }

    @Test func aTimedOutCheckDoesNotReplaceItsNeighbours() {
        let timeout: TimeInterval = 1
        let scripts = [
            LaunchPerfAuditHarness.Script(id: "gatekeeper", output: "assessments enabled", failed: false, duration: 0.1),
            LaunchPerfAuditHarness.Script(id: "filevault", output: "FileVault is On.", failed: false, duration: 5),
            LaunchPerfAuditHarness.Script(id: "sip", output: nil, failed: true, duration: 0.1),
        ]
        let checks = LaunchPerfAuditHarness.checks(scripts, timeout: timeout)
        #expect(checks.map(\.id) == ["gatekeeper", "filevault", "sip"])
        #expect(checks[0].state == .on)
        #expect(checks[1].state == .unknown)
        #expect(checks[1].detail == "timed out")
        #expect(checks[2].state == .unknown)
        #expect(checks[2].detail == nil)
    }

    @Test func schedulerKeepsJobOrderWhenTheLaterJobFinishesFirst() {
        let jobs = [
            SecurityAudit.Job(id: "gatekeeper") {
                Thread.sleep(forTimeInterval: 0.05)
                return SecurityAudit.gatekeeper("assessments enabled")
            },
            SecurityAudit.Job(id: "filevault") {
                SecurityAudit.fileVault("FileVault is Off.")
            },
        ]
        let parallel = SecurityAudit.run(jobs: jobs, timeout: 2, parallel: true)
        let serial = SecurityAudit.run(jobs: jobs, timeout: 2, parallel: false)
        #expect(parallel == serial)
        #expect(parallel.map(\.id) == ["gatekeeper", "filevault"])
        #expect(parallel.map(\.state) == [.on, .off])
    }

    @Test func oneHungJobTimesOutWithoutDroppingTheOthers() {
        let release = DispatchSemaphore(value: 0)
        defer {
            // One signal for the parallel run and one for the serial run.
            release.signal()
            release.signal()
        }
        let jobs = [
            SecurityAudit.Job(id: "gatekeeper") {
                SecurityAudit.gatekeeper("assessments disabled")
            },
            SecurityAudit.Job(id: "sip") {
                release.wait()
                return SecurityAudit.sip("System Integrity Protection status: enabled.")
            },
        ]
        let parallel = SecurityAudit.run(jobs: jobs, timeout: 0.2, parallel: true)
        let serial = SecurityAudit.run(jobs: jobs, timeout: 0.2, parallel: false)
        #expect(parallel.map(\.id) == ["gatekeeper", "sip"])
        #expect(serial.map(\.id) == parallel.map(\.id))
        #expect(parallel[0].state == .off)
        #expect(serial[0].state == .off)
        #expect(parallel[1].state == .unknown)
        #expect(parallel[1].detail == "timed out")
        #expect(serial[1] == parallel[1])
    }
}
