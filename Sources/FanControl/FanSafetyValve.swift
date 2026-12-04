import Foundation

/// The over-temperature valve that guards every fan speed the Helper commands.
///
/// It lives here, next to `CurveController`, so the Helper's tick and its tests share one rule
/// instead of two copies that can drift apart.
public enum FanSafetyValve {
    /// Whether the fans must go back to the firmware this tick, with the usual hysteresis: a trip
    /// holds until the hottest sensor is back below `limits.resumeBelowCelsius`.
    ///
    /// A missing or non-finite hottest reading counts as a trip. Every sensor can fail at once
    /// (the HID service refuses, the SMC keys are gone, a bus hiccup), and a fixed speed or a curve
    /// must not keep running with no thermometer: the firmware's own protection is the safe pair of
    /// hands, exactly as it is above the release point.
    ///
    /// - Parameters:
    ///   - latched: whether an earlier tick already tripped the valve.
    ///   - hottest: the hottest of every sensor, `nil` when none answered.
    ///   - limits: the trip and resume points for this Mac's silicon.
    public static func isTripped(latched: Bool, hottest: Double?, limits: SafetyLimits) -> Bool {
        guard let hottest, hottest.isFinite else { return true }
        if latched { return hottest >= limits.resumeBelowCelsius }
        return hottest >= limits.releaseAboveCelsius
    }
}
