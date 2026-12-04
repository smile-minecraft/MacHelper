import Foundation
import Metrics
import Observation
import UserNotifications

struct AlertSettings: Codable, Equatable {
    var temperatureEnabled = false
    var temperatureCelsius: Double = 95
    var memoryPressureEnabled = false
    var diskEnabled = false
    var diskFreeGB: Double = 10
    /// Minimum time between two notifications of the same kind.
    var cooldownMinutes: Double = 30
}

/// Posts a notification when a reading stays past its threshold (temperature for 2 minutes, memory
/// pressure critical, free disk space low), at most once per cooldown per kind.
@MainActor
@Observable
final class AlertCenter {
    enum Kind: String { case temperature, memory, disk }

    /// Posts one notification. The last argument asks for the default sound. Injected so the
    /// alert state machine can be exercised without the system notification centre.
    typealias Poster = @Sendable (String, String, String, Bool) -> Void

    /// A temperature alert that has had no readable sample for this long drops its hot window;
    /// a sensor that stops answering must not keep a stale "hot since" date alive.
    nonisolated static let temperatureReadingGap: TimeInterval = 120

    var settings: AlertSettings {
        didSet {
            // Any settings change starts a fresh hot window: the threshold, the switch and the
            // cooldown all change what "already too hot for two minutes" means.
            hotSince = nil
            if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
        }
    }
    /// macOS refused MacHelper's notifications. Read, never requested, here: asking goes through
    /// `PermissionFlow`, which explains first and only when the user turns an alert on.
    private(set) var authorizationDenied = false

    @ObservationIgnored nonisolated static let key = "alerts.settings"
    /// The domain the settings live in. The test host uses its own throwaway domain.
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let post: Poster
    @ObservationIgnored private var lastSent: [Kind: Date] = [:]
    @ObservationIgnored private var hotSince: Date?
    @ObservationIgnored private var lastTemperatureReading: Date?

    init(defaults: UserDefaults = .standard, post: @escaping Poster = AlertCenter.systemPoster) {
        self.defaults = defaults
        self.post = post
        settings = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AlertSettings.self, from: $0) }
            ?? AlertSettings()
    }

    /// Re-reads the stored settings after settings are imported.
    func reload() {
        settings = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(AlertSettings.self, from: $0) } ?? AlertSettings()
    }

    func check(cpuCelsius: Double?, memory: MemoryReading? = nil, disk: DiskReading? = nil, now: Date = Date()) {
        let s = settings
        if s.temperatureEnabled {
            if let t = cpuCelsius {
                lastTemperatureReading = now
                if t >= s.temperatureCelsius {
                    if hotSince == nil { hotSince = now }
                    if let since = hotSince, now.timeIntervalSince(since) >= 120 {
                        send(.temperature, title: String(localized: "Mac is running hot"),
                             body: String(localized: "CPU temperature has been \(Fmt.celsius(t)) for over 2 minutes."), now: now)
                    }
                } else {
                    hotSince = nil
                }
            } else if let last = lastTemperatureReading,
                      now.timeIntervalSince(last) >= Self.temperatureReadingGap {
                // The sensor stopped answering: the window measured a reading that no longer
                // exists, so it must not fire when the reading comes back.
                hotSince = nil
            }
        } else {
            // The temperature alert is off. The window must not survive it, or turning the alert
            // back on would fire at once because the old streak is already two minutes old.
            hotSince = nil
            lastTemperatureReading = nil
        }
        if s.memoryPressureEnabled, let m = memory, m.pressure == .critical {
            send(.memory, title: String(localized: "Memory pressure is critical"),
                 body: String(localized: "Apps may slow down. Quit apps you don’t need, or check the top processes in MacHelper."), now: now)
        }
        if s.diskEnabled, let d = disk, Double(d.availableBytes) < s.diskFreeGB * 1_000_000_000 {
            send(.disk, title: String(localized: "Startup disk is almost full"),
                 body: String(localized: "Only \(Fmt.bytes(d.availableBytes)) free. Open Optimize to free up space."), now: now)
        }
    }

    private func send(_ kind: Kind, title: String, body: String, now: Date) {
        // A denied permission means no notification was delivered. The cooldown must not start,
        // or a later permission grant would stay silent for the rest of the cooldown window.
        guard !authorizationDenied else { return }
        if let last = lastSent[kind], now.timeIntervalSince(last) < settings.cooldownMinutes * 60 { return }
        lastSent[kind] = now
        post("machelper.\(kind.rawValue)", title, body, true)
    }

    /// The notification permission as macOS has it now, without asking.
    func authorizationStatus() async -> UNAuthorizationStatus {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        authorizationDenied = status == .denied
        return status
    }

    /// Sends one sample notification right away (Settings → Test). The caller asks for permission
    /// first when macOS has not been asked yet.
    func sendTest() {
        post("machelper.test",
             String(localized: "MacHelper alerts are on"),
             String(localized: "You’ll be notified like this when a threshold is crossed."),
             false)
    }

    /// The notification as the system delivers it.
    private static let systemPoster: Poster = { identifier, title, body, sound in
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    #if DEBUG
    /// Test seam: the system permission status cannot be faked, so the denied state is injected.
    func testing_setNotificationsDenied(_ denied: Bool) {
        authorizationDenied = denied
    }
    #endif
}

extension AlertSettings {
    var anyEnabled: Bool { temperatureEnabled || memoryPressureEnabled || diskEnabled }
}
