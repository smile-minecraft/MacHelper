import Foundation
import Metrics
import Observation

/// What the network page reads besides the store's throughput: the Wi-Fi link, the interface
/// details and per-app traffic. Everything here runs only while the page is visible; every
/// read is blocking and happens in a detached task.
@MainActor
@Observable
final class NetworkPanelModel {
    private(set) var wifi: WiFiReading?
    private(set) var details: NetworkDetailsSnapshot?
    private(set) var traffic: ProcessNetworkSnapshot?

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private let detailsSampler = NetworkDetailsSampler()
    @ObservationIgnored private let trafficSampler = ProcessNetworkSampler()
    /// Test seams: the samplers and the delay are injected so the panel state machine can be driven
    /// without reading the machine's network or waiting out the real cadence.
    @ObservationIgnored private let wifiSample: (@Sendable () -> WiFiReading?)?
    @ObservationIgnored private let detailsSample: (@Sendable () -> NetworkDetailsSnapshot)?
    @ObservationIgnored private let trafficSample: (@Sendable () -> ProcessNetworkSnapshot?)?
    @ObservationIgnored private let sleep: (@Sendable (Duration) async -> Void)?

    init(wifiSample: (@Sendable () -> WiFiReading?)? = nil,
         detailsSample: (@Sendable () -> NetworkDetailsSnapshot)? = nil,
         trafficSample: (@Sendable () -> ProcessNetworkSnapshot?)? = nil,
         sleep: (@Sendable (Duration) async -> Void)? = nil) {
        self.wifiSample = wifiSample
        self.detailsSample = detailsSample
        self.trafficSample = trafficSample
        self.sleep = sleep
    }

    private static let initialRateWarmup: Duration = .milliseconds(450)
    private static let steadyTrafficInterval: Duration = .seconds(2)

    func start() {
        guard tasks.isEmpty else { return }
        let detailsSampler = detailsSampler
        let trafficSampler = trafficSampler
        let wifiSample = wifiSample
        let detailsSample = detailsSample
        let trafficSample = trafficSample
        let sleep = sleep
        trafficSampler.reset()
        tasks = [
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.wifi == nil ? .userInitiated : .utility
                    let reading = await Task.detached(priority: priority) { () -> WiFiReading? in
                        if let wifiSample { return wifiSample() }
                        return WiFiSampler.sample()
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.wifi = reading
                    await Self.wait(for: .seconds(3), sleep: sleep)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.details == nil ? .userInitiated : .utility
                    let snapshot = await Task.detached(priority: priority) { () -> NetworkDetailsSnapshot in
                        if let detailsSample { return detailsSample() }
                        return detailsSampler.snapshot()
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.details = snapshot
                    await Self.wait(for: .seconds(30), sleep: sleep)
                }
            },
            // With `-n` (no reverse DNS), each nettop snapshot finishes in tens of milliseconds.
            // Take the second sample after a brief warmup so rates appear quickly, then settle into
            // a calm steady-state cadence.
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.traffic == nil ? .userInitiated : .utility
                    let snapshot = await Task.detached(priority: priority) { () -> ProcessNetworkSnapshot? in
                        if let trafficSample { return trafficSample() }
                        return trafficSampler.sample()
                    }.value
                    guard !Task.isCancelled else { return }
                    if let snapshot { self?.traffic = snapshot }
                    let sleepDuration = (snapshot?.hasRates == false) ? Self.initialRateWarmup : Self.steadyTrafficInterval
                    await Self.wait(for: sleepDuration, sleep: sleep)
                }
            },
        ]
    }

    private static func wait(for duration: Duration, sleep: (@Sendable (Duration) async -> Void)?) async {
        if let sleep {
            await sleep(duration)
        } else {
            try? await Task.sleep(for: duration)
        }
    }

    #if DEBUG
    /// Test seam: whether the panel's sampling tasks are running.
    var testing_isRunning: Bool { !tasks.isEmpty }
    #endif

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }

    /// The interface carrying the default IPv4 route, with its details when listed.
    var primary: (name: String, details: NetworkInterfaceDetails?)? {
        guard let details, case .interface(let name) = details.systemPrimaryIPv4 else { return nil }
        return (name, details.interface(named: name))
    }

    var isOffline: Bool {
        guard let details else { return false }
        return details.systemPrimaryIPv4 == .none && details.systemPrimaryIPv6 == .none
    }
}
