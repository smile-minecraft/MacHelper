import Foundation
import Testing
@testable import MacHelper
@testable import Metrics

/// Alert state machine: threshold, the two-minute hot window, the per-kind cooldown, the
/// duplicate-notification guard, and the notification permission.
///
/// The recorder replaces the system notification centre, so no notification is delivered and no
/// permission is requested. The alert settings live in a throwaway preference domain.
@Suite(.serialized)
@MainActor
struct MonitorStateMachineAlertCenterTests {
    private static let suiteName = "com.machelper.MacHelper.monitor-state-machine.alerts"

    private func makeCenter() -> (AlertCenter, MonitorStateMachineNotificationRecorder, UserDefaults) {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        let recorder = MonitorStateMachineNotificationRecorder()
        let center = AlertCenter(defaults: defaults) { identifier, title, body, sound in
            recorder.record(identifier: identifier, title: title, body: body, sound: sound)
        }
        return (center, recorder, defaults)
    }

    private func memory(_ pressure: MemoryReading.Pressure) -> MemoryReading {
        MemoryReading(totalBytes: 1_000, usedBytes: 500, appBytes: 100, wiredBytes: 100,
                      compressedBytes: 100, swapUsedBytes: 0, pressure: pressure)
    }

    private func disk(available: Int64) -> DiskReading {
        DiskReading(readBytesPerSecond: 0, writeBytesPerSecond: 0, availableBytes: available, totalBytes: 500_000_000_000)
    }

    // MARK: - The hot window

    @Test func temperatureAlertNeedsTwoMinutesAboveTheThreshold() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 94.9, now: start)
        #expect(recorder.count == 0, "below the threshold never notifies")

        center.check(cpuCelsius: 100, now: start.addingTimeInterval(60))
        #expect(recorder.count == 0, "one minute above the threshold is not enough")

        center.check(cpuCelsius: 100, now: start.addingTimeInterval(119))
        #expect(recorder.count == 0, "119 seconds is not enough")

        center.check(cpuCelsius: 100, now: start.addingTimeInterval(120))
        #expect(recorder.count == 1, "two minutes above the threshold notifies")
        #expect(recorder.identifiers == ["machelper.temperature"])
    }

    @Test func aCoolerReadingRestartsTheHotWindow() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(119))
        center.check(cpuCelsius: 80, now: start.addingTimeInterval(120))
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(240))
        #expect(recorder.count == 0, "the streak restarts when the temperature drops")
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(360))
        #expect(recorder.count == 1)
    }

    @Test func aMissingReadingKeepsTheHotWindow() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        center.check(cpuCelsius: nil, now: start.addingTimeInterval(60))
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(120))
        #expect(recorder.count == 1, "one unreadable sample must not restart the streak")
    }

    @Test func aLongUnreadableGapClearsTheHotWindow() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        // The sensor stops answering for longer than the gap the window tolerates.
        center.check(cpuCelsius: nil, now: start.addingTimeInterval(AlertCenter.temperatureReadingGap))
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(AlertCenter.temperatureReadingGap + 1))
        #expect(recorder.count == 0, "a window measured before the gap must not fire afterwards")
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(AlertCenter.temperatureReadingGap + 1 + 120))
        #expect(recorder.count == 1, "the window restarts once the sensor answers again")
    }

    @Test func aSettingsChangeClearsTheHotWindow() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(119))
        center.settings.temperatureCelsius = 90
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(120))
        #expect(recorder.count == 0, "a changed threshold starts a fresh window")
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(119 + 120))
        #expect(recorder.count == 1)
    }

    @Test func theTestNotificationHasNoSound() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.sendTest()
        #expect(recorder.identifiers == ["machelper.test"])
        #expect(recorder.sounds == [false], "the settings test notification stays silent")
        center.settings.memoryPressureEnabled = true
        center.check(cpuCelsius: nil, memory: memory(.critical), disk: nil, now: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(recorder.sounds == [false, true], "a real alert still plays the default sound")
    }

    @Test func disablingTheTemperatureAlertClearsTheHotWindow() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        center.settings.temperatureEnabled = false
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(60))
        center.settings.temperatureEnabled = true
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(120))
        #expect(recorder.count == 0, "a disabled alert must not accumulate a hot window")
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(240))
        #expect(recorder.count == 1, "the window restarts from the moment the alert came back")
    }

    // MARK: - Cooldown and duplicates

    @Test func theCooldownSuppressesDuplicateNotifications() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.temperatureEnabled = true
        center.settings.temperatureCelsius = 95
        center.settings.cooldownMinutes = 30
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: 100, now: start)
        center.check(cpuCelsius: 100, now: start.addingTimeInterval(120))
        #expect(recorder.count == 1)
        // The cooldown runs from the moment the notification was posted, not from the first hot
        // sample: two minutes of watching have already passed at `start + 120`.
        let firedAt = start.addingTimeInterval(120)
        center.check(cpuCelsius: 100, now: firedAt.addingTimeInterval(30 * 60 - 1))
        #expect(recorder.count == 1, "the cooldown is still running 29 minutes after the notification")
        center.check(cpuCelsius: 100, now: firedAt.addingTimeInterval(30 * 60))
        #expect(recorder.count == 2, "the cooldown ends 30 minutes after the notification")
    }

    @Test func eachAlertKindHasItsOwnCooldown() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.memoryPressureEnabled = true
        center.settings.diskEnabled = true
        center.settings.diskFreeGB = 10
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: nil, memory: memory(.critical), disk: disk(available: 1_000), now: start)
        #expect(recorder.count == 2)
        #expect(Set(recorder.identifiers) == ["machelper.memory", "machelper.disk"])
        center.check(cpuCelsius: nil, memory: memory(.critical), disk: disk(available: 1_000),
                     now: start.addingTimeInterval(10))
        #expect(recorder.count == 2, "both kinds are inside their cooldown")
    }

    @Test func memoryAndDiskAlertsOnlyFireOnTheirOwnCondition() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.memoryPressureEnabled = true
        center.settings.diskEnabled = true
        center.settings.diskFreeGB = 10
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: nil, memory: memory(.normal), disk: disk(available: 20_000_000_000), now: start)
        #expect(recorder.count == 0)
        center.check(cpuCelsius: nil, memory: memory(.warning), disk: disk(available: 9_999_999_999), now: start)
        #expect(recorder.count == 1)
        #expect(recorder.identifiers == ["machelper.disk"])
    }

    // MARK: - Permission

    @Test func aDeniedPermissionDoesNotStartTheCooldown() {
        let (center, recorder, defaults) = makeCenter()
        defer { defaults.removePersistentDomain(forName: Self.suiteName) }
        center.settings.memoryPressureEnabled = true
        center.testing_setNotificationsDenied(true)
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        center.check(cpuCelsius: nil, memory: memory(.critical), disk: nil, now: start)
        #expect(recorder.count == 0, "a denied permission delivers nothing")
        center.testing_setNotificationsDenied(false)
        center.check(cpuCelsius: nil, memory: memory(.critical), disk: nil, now: start.addingTimeInterval(10))
        #expect(recorder.count == 1, "the denied attempt must not consume the cooldown")
    }
}

/// Records what would have been posted to the system notification centre.
private final class MonitorStateMachineNotificationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(identifier: String, title: String, body: String, sound: Bool)] = []

    func record(identifier: String, title: String, body: String, sound: Bool) {
        lock.lock()
        entries.append((identifier, title, body, sound))
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    var identifiers: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map(\.identifier)
    }

    var sounds: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map(\.sound)
    }
}
