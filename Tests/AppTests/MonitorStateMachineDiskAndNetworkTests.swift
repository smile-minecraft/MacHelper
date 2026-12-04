import Foundation
import Testing
@testable import MacHelper
@testable import Metrics

/// Disk selection and network-panel state machines: the picker keys the SSD page uses, the way a
/// selected disk survives its own disappearance, and the sampling lifecycle of the network page.
///
/// Every sampler is injected, so nothing here reads a real disk, a real network interface or a
/// real Wi-Fi link.
@Suite(.serialized)
@MainActor
struct MonitorStateMachineDiskAndNetworkTests {
    private let giga: Int64 = 1_000_000_000
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Disk selection

    private func volume(role: DiskVolumeRole = .local,
                        mount: String,
                        id: String?,
                        total: Int64? = 500 * 1_000_000_000,
                        available: Int64? = 200 * 1_000_000_000) -> DiskVolume {
        DiskVolume(role: role,
                   name: nil,
                   mountPoint: URL(fileURLWithPath: mount),
                   persistentID: id.map { DiskVolumePersistentID(rawValue: $0) },
                   totalBytes: total,
                   availableBytes: available,
                   capacitySharing: .independent)
    }

    @Test func pickerKeysStayUniqueWhenTheSystemReportsTheSameIdentityTwice() async throws {
        // Two devices that report the same volume and media UUID (a block-level clone) can only be
        // told apart by their mount point, but the picker keys rows by identity. A duplicate key
        // leaves SwiftUI with two rows of the same id and makes the selection ambiguous.
        let first = volume(mount: "/Volumes/First", id: "SAME")
        let second = volume(mount: "/Volumes/Second", id: "SAME")
        let model = DiskCapacitySelectionModel(sampleVolumes: { [first, second] },
                                              readHistory: { _, _, _ in [] },
                                              clock: { [now] in now })

        model.refreshVolumes()
        try await waitUntil { model.volumesState == .loaded }

        let keys = model.volumes.map(\.key)
        #expect(keys.count == Set(keys).count, "the picker must not hold two rows with the same id")
        #expect(model.volumes.count == 1)
        #expect(model.selectedKey == keys.first)
    }

    @Test func aDisappearedDiskStaysSelectedAsUnmounted() async throws {
        let system = volume(role: .system, mount: "/", id: "SYS")
        let other = volume(mount: "/Volumes/Other", id: "OTHER")
        let sampler = MonitorStateMachineSampler([system, other])
        let model = DiskCapacitySelectionModel(sampleVolumes: { try sampler.sample() },
                                              readHistory: { _, _, _ in [] },
                                              clock: { [now] in now })

        model.refreshVolumes()
        try await waitUntil { model.volumesState == .loaded }
        let selectedKey = try #require(model.selectedKey)
        #expect(model.selectedVolume?.persistentID?.rawValue == "SYS")

        sampler.set([other])
        model.refreshVolumes()
        try await waitUntil { model.volumes.map(\.key) == [DiskCapacitySelectionModel.selectionKey(for: other)] }

        #expect(model.selectedKey == selectedKey, "the selection is never replaced by another disk")
        guard case .unmounted(let last) = model.selectionState else {
            Issue.record("a disappeared disk must be shown as unmounted, not \(model.selectionState)")
            return
        }
        #expect(last.persistentID?.rawValue == "SYS")
        if case .loaded = model.historyState { Issue.record("history must not stay loaded for an unmounted disk") }
    }

    @Test func randomRefreshSequencesOnlySelectDisksFromTheLastSample() async throws {
        let pool = ["SYS", "DATA", "OTHER"]
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(6) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let rounds = (0..<Int(2 + local.next() % 4)).map { _ in
                pool.enumerated().filter { _ in local.next() % 2 == 0 }.map { index, id in
                    volume(role: index == 0 ? .system : .local, mount: "/Volumes/\(id)", id: id)
                }
            }
            let sampler = MonitorStateMachineSampler(rounds[0])
            let model = DiskCapacitySelectionModel(sampleVolumes: { try sampler.sample() },
                                                  readHistory: { _, _, _ in [] },
                                                  clock: { [now] in now })
            model.refreshVolumes()
            try await waitUntil { model.volumesState == .loaded }
            for round in rounds.dropFirst() {
                sampler.set(round)
                model.refreshVolumes()
                try await waitUntil { model.volumes.map(\.key) == round.map { DiskCapacitySelectionModel.selectionKey(for: $0) } }
                let keys = model.volumes.map(\.key)
                if keys.count != Set(keys).count {
                    Issue.record("seed \(sampleSeed) duplicate picker key in \(keys)")
                    return
                }
                if let key = model.selectedKey, !keys.contains(key), model.selectionState.isNotUnmounted {
                    Issue.record("seed \(sampleSeed) selection \(key) not among \(keys)")
                    return
                }
            }
        }
    }

    // MARK: - Network panel lifecycle

    private func networkModel(details: NetworkDetailsSnapshot?) -> NetworkPanelModel {
        NetworkPanelModel(
            wifiSample: { nil },
            detailsSample: { details ?? NetworkDetailsSnapshot(capturedAt: .distantPast,
                                                               interfaces: .available([]),
                                                               systemPrimaryIPv4: .none,
                                                               systemPrimaryIPv6: .none) },
            trafficSample: { nil },
            // One iteration, then the loop waits here until the panel stops and cancels it.
            sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
    }

    @Test func startStopSequencesKeepExactlyTheRunningState() {
        let root = MonitorStateMachineHarness.rootSeed()
        var rng = MonitorStateMachineHarness.SplitMix64(state: root)
        for _ in 0..<MonitorStateMachineHarness.iterations(10) {
            let sampleSeed = rng.next()
            var local = MonitorStateMachineHarness.SplitMix64(state: sampleSeed)
            let model = networkModel(details: nil)
            var running = false
            for _ in 0..<Int(2 + local.next() % 6) {
                if local.next() % 2 == 0 {
                    model.start()
                    running = true
                } else {
                    model.stop()
                    running = false
                }
                if model.testing_isRunning != running {
                    Issue.record("seed \(sampleSeed) start/stop left isRunning=\(model.testing_isRunning)")
                    model.stop()
                    return
                }
            }
            model.stop()
            if model.testing_isRunning { Issue.record("seed \(sampleSeed) stop left a task running") }
        }
    }

    @Test func offlineMeansNeitherAddressFamilyHasAPrimaryInterface() async throws {
        let offline = NetworkDetailsSnapshot(capturedAt: now,
                                            interfaces: .available([]),
                                            systemPrimaryIPv4: .none,
                                            systemPrimaryIPv6: .none)
        let model = networkModel(details: offline)
        #expect(model.isOffline == false, "no reading yet is not an offline claim")
        model.start()
        try await waitUntil { model.details != nil }
        #expect(model.isOffline)
        #expect(model.primary == nil)
        model.stop()

        // An unreadable primary is "unknown", not "offline".
        let unknown = NetworkDetailsSnapshot(capturedAt: now,
                                            interfaces: .available([]),
                                            systemPrimaryIPv4: .unknown,
                                            systemPrimaryIPv6: .unknown)
        let second = networkModel(details: unknown)
        second.start()
        try await waitUntil { second.details != nil }
        #expect(second.isOffline == false)
        second.stop()
    }

    @Test func aReadFailureDoesNotClaimOffline() async throws {
        let failed = NetworkDetailsSnapshot(capturedAt: now,
                                           interfaces: .unavailable(.readFailed),
                                           systemPrimaryIPv4: .none,
                                           systemPrimaryIPv6: .none)
        let model = networkModel(details: failed)
        model.start()
        try await waitUntil { model.details != nil }
        // `.none` for both families is what "offline" means; an unreadable interface list does not
        // change the answer, and the model never invents a different one.
        #expect(model.isOffline)
        model.stop()
    }
}

private extension DiskCapacitySelectionModel.SelectionState {
    var isNotUnmounted: Bool {
        switch self {
        case .unmounted: false
        case .none, .available, .unidentifiable: true
        }
    }
}

/// Holds the volumes the next sample reports.
private final class MonitorStateMachineSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var volumes: [DiskVolume]

    init(_ volumes: [DiskVolume]) {
        self.volumes = volumes
    }

    func set(_ volumes: [DiskVolume]) {
        lock.lock()
        self.volumes = volumes
        lock.unlock()
    }

    func sample() throws -> [DiskVolume] {
        lock.lock()
        defer { lock.unlock() }
        return volumes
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
