import Foundation
import Testing
@testable import CleanEngine

/// The owner guard: a wildcard rule stays away from the folders of an app that is running.
@Suite struct RunningOwnerTests {
    private let staleDays: Double = 30

    private func safety(_ t: TempDir) -> PathSafety {
        PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
    }

    /// A rule decoded from JSON, so user rules and the shipped rules go through the same decoder.
    private func rule(paths: [String], minAgeDays: Int = 7, skipIfOwnerRunning: Bool) throws -> CleanRule {
        var json: [String: Any] = ["id": "test.owner", "title": "owner", "category": "test", "risk": "medium",
                                   "paths": paths, "exclude": [], "minAgeDays": minAgeDays]
        if skipIfOwnerRunning { json["skipIfOwnerRunning"] = true }
        return try JSONDecoder().decode(CleanRule.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// The app list a scanner sees, without touching this machine's process table.
    private func owners(_ apps: [RunningApp]) -> RunningApplications {
        _ = apps
        return RunningApplications(bundleIDs: { [] }, processNames: { [] })
    }

    @Test func cacheFolderOfARunningAppIsNotOffered() throws {
        let t = try TempDir()
        try t.file("Library/Caches/com.tinyspeck.slackmacgap/Cache.db", bytes: 8_192, ageDays: staleDays)
        let path = t.path + "/Library/Caches/com.tinyspeck.slackmacgap"
        let rule = try rule(paths: [t.path + "/Library/Caches/*"], minAgeDays: 0, skipIfOwnerRunning: true)
        let running = owners([RunningApp(bundleID: "com.tinyspeck.slackmacgap", names: ["Slack"])])

        let result = CleanScanner(rules: [rule], safety: safety(t), running: running).scan().results[0]
        #expect(!result.candidates.contains { path == $0.path || path.hasPrefix($0.path + "/") },
                "a running app's cache folder must not be offered; got \(result.candidates.map(\.path))")
    }
}
