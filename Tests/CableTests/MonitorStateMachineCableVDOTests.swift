import Foundation
import Testing
@testable import Cable

/// Wire-order state of `CableVDOParser.decode(vdos:)`.
///
/// Slots are [ID Header, Cert Stat, Product, Cable VDO, optional Active VDO2]. A slot that is
/// too short to be a VDO is undecodable, but it still occupies its index: later words must not
/// slide forward into the cable-VDO field.
@Suite struct MonitorStateMachineCableVDOTests {
    @Test func wireIndexSurvivesUndecodableVDOs() {
        let root = MonitorStateMachineCableHarness.rootSeed()
        var rng = MonitorStateMachineCableHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineCableHarness.iterations(40) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineCableHarness.SplitMix64(state: sampleSeed)
            let plan = MonitorStateMachineCablePlan.random(using: &local)
            guard let failure = plan.failure() else { continue }
            let shrunk = MonitorStateMachineCableHarness.shrink(plan) { $0.failure() != nil }
            Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(failure)")
            return
        }
    }
}

private struct MonitorStateMachineCablePlan: Equatable, CustomStringConvertible {
    var active: Bool
    /// True when that wire slot is shorter than 4 bytes.
    var short: [Bool]
    var cableSpeed: UInt32
    var cableCurrent: UInt32
    var fillerSpeed: UInt32
    var operatingCelsius: UInt32

    var description: String {
        "active=\(active) short=\(short) cableSpeed=\(cableSpeed) cableCurrent=\(cableCurrent) fillerSpeed=\(fillerSpeed) celsius=\(operatingCelsius)"
    }

    static func random(using rng: inout MonitorStateMachineCableHarness.SplitMix64) -> Self {
        var short = (0..<5).map { _ in rng.next() % 3 == 0 }
        if !short[0] && !short[1] && !short[2] && !short[3] {
            short[Int(rng.next() % 3)] = true
        }
        let cableSpeed = UInt32(rng.next() % 5)
        var fillerSpeed = UInt32(rng.next() % 5)
        if fillerSpeed == cableSpeed { fillerSpeed = (fillerSpeed + 1) % 5 }
        let current: UInt32 = rng.next() % 2 == 0 ? 1 : 2
        return Self(active: rng.next() % 2 == 0,
                    short: short,
                    cableSpeed: cableSpeed,
                    cableCurrent: current,
                    fillerSpeed: fillerSpeed,
                    operatingCelsius: 20 + UInt32(rng.next() % 60))
    }

    func failure() -> String? {
        let spec = CableVDOParser.decode(vdos: vdos, kind: active ? .active : .passive, vendorID: 1, productID: 2)
        if short[3] {
            return spec == nil ? nil : "undecodable cable VDO still produced \(spec!.speed)"
        }
        guard let spec else { return "cable VDO at index 3 was dropped" }
        if spec.speed != Self.speed(cableSpeed) {
            return "speed \(spec.speed) != \(Self.speed(cableSpeed)) (index shifted)"
        }
        if spec.current != Self.current(cableCurrent) {
            return "current \(spec.current) != \(Self.current(cableCurrent)) (index shifted)"
        }
        if active {
            if short[4] {
                if spec.active?.maximumOperatingCelsius != nil {
                    return "active VDO2 was read from a different slot"
                }
            } else if spec.active?.maximumOperatingCelsius != Int(operatingCelsius) {
                return "active VDO2 celsius \(String(describing: spec.active?.maximumOperatingCelsius)) != \(operatingCelsius)"
            }
        }
        return nil
    }

    private var vdos: [Data] {
        (0..<5).map { index in
            if short[index] { return Data([0x01]) }
            return Self.littleEndian(word(at: index))
        }
    }

    private func word(at index: Int) -> UInt32 {
        if index == 3 {
            return cableSpeed | (cableCurrent << 5) | (active ? (3 << 21) : 0)
        }
        if index == 4 {
            return (operatingCelsius << 24) | fillerSpeed
        }
        return fillerSpeed | (1 << 5)
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private static func speed(_ code: UInt32) -> CableSpeed {
        switch code {
        case 0: .usb2
        case 1: .gen1
        case 2: .gen2
        case 3: .usb4Gen3
        case 4: .usb4Gen4
        default: .unknown
        }
    }

    private static func current(_ code: UInt32) -> CableCurrent {
        switch code {
        case 1: .amps3
        case 2: .amps5
        default: .unknown
        }
    }
}

private enum MonitorStateMachineCableHarness {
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

    static func shrink(_ plan: MonitorStateMachineCablePlan, fails: (MonitorStateMachineCablePlan) -> Bool) -> MonitorStateMachineCablePlan {
        var current = plan
        var progressed = true
        while progressed {
            progressed = false
            for index in current.short.indices where current.short[index] {
                var candidate = current
                candidate.short[index] = false
                if fails(candidate) {
                    current = candidate
                    progressed = true
                    break
                }
            }
        }
        return current
    }
}
