import Foundation
import Telemetry
import Testing
@testable import MacHelper

/// A build with no receiving endpoint can send nothing, so the settings switch is hidden and no
/// event is queued — even while an older preference still says telemetry is on. Every test uses its
/// own preference suite: the real domain is never touched.
@Suite struct TelemetryAvailabilityTests {
    /// A fresh, empty suite. The name is unique so parallel tests cannot see each other's opt-in.
    private static func makeSuite() -> String {
        let name = "TelemetryAvailabilityTests.\(UUID().uuidString)"
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        return name
    }

    private static func removeSuite(_ name: String) {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
    }

    @Test func aBuildWithoutAnEndpointIsUnavailable() {
        let name = Self.makeSuite()
        defer { Self.removeSuite(name) }
        let preferences = TelemetryPreferences(suiteName: name, infoDictionary: [:])
        #expect(!TelemetryAvailability(preferences: preferences).isAvailable)
    }

    @Test func aBlankEndpointIsTreatedAsNoEndpoint() {
        let name = Self.makeSuite()
        defer { Self.removeSuite(name) }
        // The shipped Info.plist carries the key with an empty value rather than dropping it.
        let preferences = TelemetryPreferences(suiteName: name,
                                              infoDictionary: [TelemetryPreferences.endpointInfoPlistKey: "  "])
        #expect(preferences.configuredEndpoint == nil)
        #expect(!TelemetryAvailability(preferences: preferences).isAvailable)
    }

    @Test func aBuildWithAnEndpointIsAvailable() {
        let name = Self.makeSuite()
        defer { Self.removeSuite(name) }
        let preferences = TelemetryPreferences(suiteName: name,
                                              infoDictionary: [TelemetryPreferences.endpointInfoPlistKey: "https://telemetry.example.invalid/ingest"])
        #expect(preferences.configuredEndpoint != nil)
        #expect(TelemetryAvailability(preferences: preferences).isAvailable)
    }

    @Test func aDeveloperOverrideIsEnough() {
        let name = Self.makeSuite()
        defer { Self.removeSuite(name) }
        let preferences = TelemetryPreferences(suiteName: name, infoDictionary: [:])
        preferences.setEndpointOverride(URL(string: "https://telemetry.example.invalid/ingest"))
        defer { preferences.setEndpointOverride(nil) }
        #expect(TelemetryAvailability(preferences: preferences).isAvailable)
    }

    @Test func anOlderOptInCannotMakeAMissingEndpointAvailable() {
        let name = Self.makeSuite()
        defer { Self.removeSuite(name) }
        let preferences = TelemetryPreferences(suiteName: name, infoDictionary: [:])
        // Exactly what a build that did have an endpoint would have left behind.
        preferences.setEnabled(true)
        #expect(preferences.isEnabled)
        // The section stays hidden and the launch path queues nothing.
        #expect(!TelemetryAvailability(preferences: preferences).isAvailable)
    }
}
