import Foundation
import Telemetry
import Testing
@testable import Cable

/// Wire-order state of `CableVDOParser.decode(vdos:)`.
///
/// Slots are [ID Header, Cert Stat, Product, Cable VDO, optional Active VDO2]. A slot that is
/// too short to be a VDO is undecodable, but it still occupies its index: later words must not
/// slide forward into the cable-VDO field.
@Suite struct MonitorStateMachineCableVDOTests {
    @Test func wireIndexSurvivesUndecodableVDOs() {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(40) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let plan = MonitorStateMachineCablePlan.random(using: &local)
            guard let failure = plan.failure() else { continue }
            let shrunk = support.shrink(plan,
                                        elementCount: { _ in 5 },
                                        failingWithout: { candidate, index in
                                            guard candidate.short[index] else { return nil }
                                            var copy = candidate
                                            copy.short[index] = false
                                            return copy
                                        },
                                        fails: { $0.failure() != nil })
            Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(shrunk.failure() ?? failure)")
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

    static func random(using rng: inout MonitorStateMachinePropertySupport.SplitMix64) -> Self {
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
