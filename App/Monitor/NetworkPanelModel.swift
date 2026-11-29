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

    private static let initialRateWarmup: Duration = .milliseconds(450)
    private static let steadyTrafficInterval: Duration = .seconds(2)

    func start() {
        guard tasks.isEmpty else { return }
        let detailsSampler = detailsSampler
        let trafficSampler = trafficSampler
        trafficSampler.reset()
        tasks = [
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.wifi == nil ? .userInitiated : .utility
                    let reading = await Task.detached(priority: priority) { WiFiSampler.sample() }.value
                    guard !Task.isCancelled else { return }
                    self?.wifi = reading
                    try? await Task.sleep(for: .seconds(3))
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.details == nil ? .userInitiated : .utility
                    let snapshot = await Task.detached(priority: priority) { detailsSampler.snapshot() }.value
                    guard !Task.isCancelled else { return }
                    self?.details = snapshot
                    try? await Task.sleep(for: .seconds(30))
                }
            },
            // With `-n` (no reverse DNS), each nettop snapshot finishes in tens of milliseconds.
            // Take the second sample after a brief warmup so rates appear quickly, then settle into
            // a calm steady-state cadence.
            Task { [weak self] in
                while !Task.isCancelled {
                    let priority: TaskPriority = self?.traffic == nil ? .userInitiated : .utility
                    let snapshot = await Task.detached(priority: priority) { trafficSampler.sample() }.value
                    guard !Task.isCancelled else { return }
                    if let snapshot { self?.traffic = snapshot }
                    let sleepDuration = (snapshot?.hasRates == false) ? Self.initialRateWarmup : Self.steadyTrafficInterval
                    try? await Task.sleep(for: sleepDuration)
                }
            },
        ]
    }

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
