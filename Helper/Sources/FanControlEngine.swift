import FanControl
import Foundation
import HelperProtocol
import Metrics
import os
import PrivilegedOps
import SMCKit

private let engineLog = Logger(subsystem: HelperConstants.helperBundleIdentifier, category: "fan")

/// Runs the fan policy inside the root Helper. All state lives on one serial queue.
///
/// Safety rules (not configurable from the app):
/// - every target is clamped to the fan's own min/max (FanDriver + CurveController)
/// - hottest sensor ≥ SafetyLimits.releaseAboveCelsius → firmware control until it drops below resumeBelowCelsius
/// - no usable temperature sensor → firmware control until a reading returns (FanSafetyValve)
/// - heartbeat-guarded policies (fixed speed) revert to automatic when the app stops pinging
/// - sleep → firmware control; wake → controllers reset and Ftst re-asserted where needed
/// - SIGTERM / startup after a crash → firmware control (main.swift)
final class FanControlEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.machelper.helper.fan-control")
    private let driver: FanDriver
    private let hid: HIDTemperatureSensors?
    private let smcGPUKeys: [FourCC]
    /// SMC temperature keys, used when HID sensors are unavailable to the daemon.
    private let smcTemperatureKeys: [FourCC]
    private var sensorSource = "none"
    /// Intel Macs never reach the Apple Silicon trip point, so they get their own limits.
    /// Anything that is not a confirmed Intel Mac keeps the Apple Silicon values.
    private let limits = SafetyLimits.for(ChipFamily.current == .intel ? .intel : .appleSilicon)
    private let tickInterval: TimeInterval = 1
    private let automaticTickInterval: TimeInterval = 10

    private var policy: FanPolicy = .automatic
    private var controllers: [Int: CurveController] = [:]
    private var commanded: [Int: Double] = [:]
    private var lastHeartbeat = Date()
    private var lastTick = Date()
    private var safetyTripped = false
    private var asleep = false
    /// Set by `retireForOrphan()`. Once retired the engine never commands a fan again: the policy
    /// loop is stopped and the XPC entry point refuses new policies.
    private var retired = false
    private var lastError: String?
    private var lastControlCelsius: Double?
    private var lastHottest: Double?
    private var timer: DispatchSourceTimer?
    private var nextReleaseRetryAt: Date?
    private var lowPowerTickDueAt: Date?

    /// The one file the Helper persists its policy to. The orphan cleanup deletes exactly this
    /// file and nothing else.
    static let policyURL = URL(fileURLWithPath: "/Library/Application Support/MacHelper/fan-policy.json")

    init(driver: FanDriver) {
        self.driver = driver
        hid = HIDTemperatureSensors()
        let keys = SMCTemperatures.discoverKeys(driver.smc)
        smcTemperatureKeys = keys
        smcGPUKeys = keys.filter { SMCTemperatures.category(for: $0) == .gpu }
        engineLog.notice("Temperature sensors: HID \(self.hid == nil ? "unavailable" : "ok", privacy: .public), SMC keys \(keys.count, privacy: .public)")
    }

    // MARK: Lifecycle

    func start() {
        queue.sync {
            if let saved = Self.loadPolicy() {
                // A fixed speed needs a live app; never resurrect it without one.
                policy = saved.requiresHeartbeat ? .automatic : saved
                engineLog.notice("Loaded persisted policy: \(String(describing: self.policy.mode), privacy: .public)")
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            rescheduleTimerLocked()
        }
    }

    // MARK: XPC entry points

    func apply(_ newPolicy: FanPolicy) throws {
        let validated = try newPolicy.validated()
        try queue.sync {
            guard !retired else {
                throw FanPolicyError.invalid("the helper is shutting down")
            }
            guard driver.strategy.canControl || validated.mode == .automatic else {
                throw FanPolicyError.invalid("this Mac's fans cannot be controlled (\(driver.strategy))")
            }
            policy = validated
            controllers.removeAll()
            lastHeartbeat = Date()
            lastError = nil
            Self.savePolicy(validated)
            lowPowerTickDueAt = nil
            rescheduleTimerLocked()
            engineLog.notice("Applied policy: \(String(describing: validated.mode), privacy: .public)")
            tick()
        }
    }

    func heartbeat() {
        queue.async { self.lastHeartbeat = Date() }
    }

    func status() -> FanControlStatus {
        queue.sync {
            FanControlStatus(
                policy: policy,
                fans: driver.readFans().map { .init(reading: $0, commandedRPM: commanded[$0.id]) },
                controlCelsius: lastControlCelsius,
                hottestCelsius: lastHottest,
                sensorSource: sensorSource,
                safetyTripped: safetyTripped,
                lastError: lastError,
                strategy: driver.strategy.description,
                canControl: driver.strategy.canControl
            )
        }
    }

    func willSleep() {
        // Async on purpose: the power callback must return promptly so IOAllowPowerChange
        // is not blocked while the serial queue drains. All engine state is touched only
        // inside this async block, which runs serialized on the engine queue.
        queue.async {
            self.asleep = true
            self.releaseAll(reason: "system sleep")
            self.rescheduleTimerLocked()
        }
    }

    func didWake() {
        queue.async {
            self.asleep = false
            self.controllers.removeAll()
            self.lastTick = Date()
            engineLog.notice("Wake: resuming policy")
            self.tick()
        }
    }

    // MARK: Control loop (queue only)

    private func tick() {
        // A retired engine has handed the fans back for good; only `retireForOrphan()` touches
        // them from here on, so a wake or a late timer tick cannot take them back.
        guard !retired else { return }
        guard !asleep else { return }
        let now = Date()
        // Automatic mode with nothing commanded needs only occasional liveness checks:
        // the 1s timer still fires, but the expensive sensor/fan reads are throttled to
        // the low-power cadence and pending releases are retried before returning.
        if policy.mode == .automatic, commanded.isEmpty, !safetyTripped {
            if let due = lowPowerTickDueAt, now < due {
                retryPendingReleases(now: now)
                return
            }
            lowPowerTickDueAt = now.addingTimeInterval(automaticTickInterval)
        } else {
            lowPowerTickDueAt = nil
        }
        retryPendingReleases(now: now)
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now

        let temps = readTemperatures()
        let hottest = temps.map(\.celsius).max()
        lastHottest = hottest

        // Safety valve with hysteresis. A sensor set that answers nothing at all counts as a trip
        // as well: without a thermometer a fixed speed or a curve would run blind, so the fans go
        // back to the firmware until a reading is readable again.
        let tripped = FanSafetyValve.isTripped(latched: safetyTripped, hottest: hottest, limits: limits)
        if tripped != safetyTripped {
            safetyTripped = tripped
            if tripped {
                let reading = hottest.map { String(format: "%.1f °C", $0) } ?? "no usable sensor"
                engineLog.notice("Safety valve: \(reading, privacy: .public), handing fans to firmware")
            } else {
                controllers.removeAll()
            }
        }

        // Heartbeat guard. Silence of exactly the timeout already counts: the constant is the
        // longest a fixed speed may stay up without the app.
        let silenced = FanHeartbeatDecision.policy(
            afterSilence: now.timeIntervalSince(lastHeartbeat), current: policy, timeout: HelperTiming.heartbeatTimeout)
        if silenced != policy {
            lastError = "App heartbeat lost; fans returned to automatic"
            engineLog.notice("Heartbeat lost; reverting to automatic")
            policy = silenced
            Self.savePolicy(policy)
        }

        if safetyTripped || policy.mode == .automatic {
            lastControlCelsius = nil
            let pending = commanded.keys.sorted()
            for fan in pending { _ = release(fan: fan) }
            if !commanded.isEmpty {
                // Releases failed; keep them tracked and let retryPendingReleases drive
                // the backoff on later ticks instead of forgetting the fans.
                driver.restoreAllAutomatic()
                if commanded.isEmpty {
                    nextReleaseRetryAt = nil
                    releaseBackoffExponent = 0
                }
            }
            rescheduleTimerLocked()
            return
        }

        let fans = driver.readFans()
        switch policy.mode {
        case .automatic:
            break
        case .fixed(let fraction):
            lastControlCelsius = nil
            for f in fans {
                command(fan: f, rpm: f.minRPM + fraction * (f.maxRPM - f.minRPM))
            }
        case .curve(let settings):
            let source = sourceTemperature(settings.source, temps: temps)
            lastControlCelsius = source
            for f in fans {
                var controller = controllers[f.id] ?? CurveController(settings: settings, limits: limits)
                let cmd = controller.step(FanTickInput(
                    sourceCelsius: source ?? .nan,
                    hottestCelsius: hottest ?? .nan,
                    fanMinRPM: f.minRPM, fanMaxRPM: f.maxRPM,
                    // While we hold the fan, F0Tg is our own value, not the firmware's request.
                    firmwareTargetRPM: commanded[f.id] == nil && f.mode == .automatic ? f.targetRPM : nil,
                    dt: dt))
                controllers[f.id] = controller
                switch cmd {
                case .automatic: _ = release(fan: f.id)
                case .manual(let rpm): command(fan: f, rpm: rpm)
                }
            }
        }
    }

    private func readTemperatures() -> [TemperatureReading] {
        if let h = hid?.read(), !h.isEmpty {
            sensorSource = "hid"
            return h
        }
        let smc = SMCTemperatures.read(driver.smc, keys: smcTemperatureKeys)
        sensorSource = smc.isEmpty ? "none" : "smc"
        return smc
    }

    private func sourceTemperature(_ source: TemperatureSource, temps: [TemperatureReading]) -> Double? {
        let cpu = temps.filter { $0.category == .cpu }.map(\.celsius).max()
        let hottest = temps.map(\.celsius).max()
        switch source {
        case .cpu: return cpu ?? hottest
        case .gpu:
            let gpuHID = temps.filter { $0.category == .gpu }.map(\.celsius).max()
            let gpuSMC = SMCTemperatures.read(driver.smc, keys: smcGPUKeys).map(\.celsius).max()
            return gpuHID ?? gpuSMC ?? hottest
        case .hottest: return hottest
        }
    }

    private func command(fan: FanReading, rpm: Double) {
        // Skip redundant SMC writes; re-write if the firmware took the fan back (e.g. after wake).
        if let last = commanded[fan.id], abs(last - rpm) < 10, fan.mode == .manual { return }
        do {
            try driver.setManual(fan: fan.id, rpm: rpm)
            commanded[fan.id] = rpm
        } catch {
            lastError = "Fan \(fan.id): \(error)"
            engineLog.error("setManual failed: \(String(describing: error), privacy: .public)")
            _ = release(fan: fan.id)
        }
    }

    /// Flips the timer between the normal 1s cadence and the 10s low-power cadence used
    /// while in automatic mode with nothing commanded. Must be called on `queue`.
    private func rescheduleTimerLocked() {
        guard let timer else { return }
        let interval: TimeInterval = (policy.mode == .automatic && commanded.isEmpty && !asleep) ? automaticTickInterval : tickInterval
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
    }

    /// Retries fans still present in `commanded` whose release is pending. Backs off by
    /// doubling the delay (1s, 2s, 4s, … capped at 10s) between attempts. Must be called
    /// on `queue`.
    private func retryPendingReleases(now: Date) {
        guard let due = nextReleaseRetryAt, now >= due, !commanded.isEmpty else { return }
        nextReleaseRetryAt = nil
        var stillPending = false
        for fan in commanded.keys.sorted() {
            if release(fan: fan) {
                // released
            } else {
                stillPending = true
            }
        }
        if stillPending && !commanded.isEmpty {
            nextReleaseRetryAt = now.addingTimeInterval(releaseRetryDelay)
        } else if commanded.isEmpty {
            nextReleaseRetryAt = nil
            releaseBackoffExponent = 0
            rescheduleTimerLocked()
        }
    }

    private var releaseBackoffExponent = 0
    private var releaseRetryDelay: TimeInterval {
        let exponent = min(releaseBackoffExponent, 3)
        releaseBackoffExponent += 1
        return pow(10.0, Double(exponent) / 3.0) // ~1s, 2.15s, 4.6s, 10s…
    }

    private func release(fan: Int) -> Bool {
        guard commanded[fan] != nil else { return true }
        do {
            try driver.setAutomatic(fan: fan)
            commanded[fan] = nil
            if commanded.isEmpty {
                nextReleaseRetryAt = nil
                releaseBackoffExponent = 0
                rescheduleTimerLocked()
            }
            return true
        } catch {
            lastError = "Fan \(fan): \(error)"
            engineLog.error("setAutomatic failed, will retry: \(String(describing: error), privacy: .public)")
            // Keep the fan in `commanded` so a later tick retries the release instead of
            // forgetting a fan that is still under manual control.
            if nextReleaseRetryAt == nil {
                nextReleaseRetryAt = Date().addingTimeInterval(releaseRetryDelay)
            }
            return false
        }
    }

    private func releaseAll(reason: String?) {
        guard !commanded.isEmpty else { return }
        if let reason { engineLog.notice("Releasing fans: \(reason, privacy: .public)") }
        driver.restoreAllAutomatic()
        // A fan still tracked here failed to release. Keep it in `commanded` so the next
        // tick retries instead of treating releaseAll as a no-op on an empty set.
        let pending = commanded.keys.sorted()
        for fan in pending { _ = release(fan: fan) }
        if commanded.isEmpty {
            nextReleaseRetryAt = nil
            releaseBackoffExponent = 0
            controllers.removeAll()
            rescheduleTimerLocked()
        }
    }

    // MARK: Orphan shutdown

    /// Retires the engine for good: stops the policy loop and hands every fan back to the firmware.
    ///
    /// Called by `OrphanMonitor` once it is sure the app is gone. Idempotent and safe to call
    /// again while a release is failing: the retirement is latched, so a retry keeps the engine
    /// from taking the fans back in between. Returns true only when every fan is confirmed out of
    /// manual mode; the caller must not delete anything or exit on false.
    func retireForOrphan() -> Bool {
        queue.sync {
            if !retired {
                retired = true
                policy = .automatic
                controllers.removeAll()
                lowPowerTickDueAt = nil
                timer?.cancel()
                timer = nil
                engineLog.notice("Retiring the fan policy: handing every fan to firmware")
            }
            // Retried on every call, not only the first: a fan whose release failed is still in
            // `commanded`, and `restoreAllAutomatic` is a best-effort sweep that also catches a
            // fan the firmware left in manual mode outside our tracking.
            driver.restoreAllAutomatic()
            for fan in commanded.keys.sorted() { _ = release(fan: fan) }
            return fansAreAutomaticLocked()
        }
    }

    /// True when the Helper holds no fan and the SMC itself reports every fan under firmware
    /// control.
    ///
    /// The raw mode keys are read here instead of going through `FanDriver.readFans()`, because
    /// `readFan` answers `?? .automatic` when the mode key cannot be read: a firmware that ignored
    /// our write plus one transient SMC error would look like a clean handover, and the Helper
    /// would delete its settings and exit with the fans still under manual control. Every read is
    /// throwing here, and anything unreadable keeps the engine in the retry loop.
    private func fansAreAutomaticLocked() -> Bool {
        guard commanded.isEmpty else { return false }
        let strategy = driver.strategy
        switch strategy.modeKeyStyle {
        case .none:
            // This Mac cannot control its fans, so there is nothing to hand back and nothing that
            // could stay manual. Waiting here would keep the Helper alive forever.
            return true
        case .forceBitmask:
            guard let key = strategy.modeKey(fan: 0) else { return false }
            let mask = readModeKey(key, fan: nil)
            return OrphanFanModes.allFirmwareControlled(forceBitmask: mask, fanCount: strategy.fanCount)
        case .perFanUpper, .perFanLower:
            var modes: [Double?] = []
            modes.reserveCapacity(strategy.fanCount)
            for fan in 0..<strategy.fanCount {
                guard let key = strategy.modeKey(fan: fan) else { return false }
                modes.append(readModeKey(key, fan: fan))
            }
            // An empty list is a Mac that reports no fan: nothing left to hand back.
            return OrphanFanModes.allFirmwareControlled(modeValues: modes)
        }
    }

    /// One raw mode read. Nil means the read failed; logged so the reason a retirement keeps
    /// retrying is next to the retry itself. `fan` is nil for the `FS! ` mask, which is machine
    /// wide.
    private func readModeKey(_ key: FourCC, fan: Int?) -> Double? {
        do {
            return try driver.smc.readDouble(key)
        } catch {
            let fanText = fan.map { "\($0)" } ?? "mask"
            engineLog.error(
                "Could not read mode key \(String(describing: key), privacy: .public) of \(fanText, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Persistence

    private static func loadPolicy() -> FanPolicy? {
        guard let data = try? Data(contentsOf: policyURL) else { return nil }
        return try? JSONDecoder().decode(FanPolicy.self, from: data).validated()
    }

    private static func savePolicy(_ policy: FanPolicy) {
        do {
            try FileManager.default.createDirectory(at: policyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(policy).write(to: policyURL, options: .atomic)
        } catch {
            engineLog.error("Could not persist policy: \(String(describing: error), privacy: .public)")
        }
    }
}
