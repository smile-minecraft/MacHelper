import Foundation
import Testing
@testable import PrivilegedOps

/// Property checks for deep-clean authorization, background-task filtering and launchd job validation.
/// The generator stays in this file.
@Suite struct EngineStateMachinePrivilegeTests {
    @Test func plantedAuthorizationRightIsRejected() {
        let failure = EngineStateMachinePrivilegeProbe.plantedRights()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func backgroundDumpDropsOtherUsers() {
        let failure = EngineStateMachinePrivilegeProbe.dumpSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }

    @Test func jobControlRejectsProtectedAndEscapingPlists() throws {
        let failure = try EngineStateMachinePrivilegeProbe.jobSequences()
        #expect(failure == nil, "\(failure ?? "")")
    }
}

private enum EngineStateMachinePrivilegeProbe {
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func iterations() -> Int {
        if let raw = ProcessInfo.processInfo.environment["ENGINE_STATE_MACHINE_ITERATIONS"], let n = Int(raw), n > 0 {
            return min(n, 40)
        }
        return 8
    }

    static func plantedRights() -> String? {
        let base = DeepCleanAuthorization.definition
        let prompt = base["default-prompt"] as? [String: String] ?? [:]
        var mutations: [(String, Any)] = [
            ("shared", true),
            ("timeout", 86_400),
            ("allow-root", true),
            ("k-of-n", 1),
            ("group", "admin"),
            ("authenticate-user", false),
            ("mechanisms", ["allow"]),
        ]
        mutations.append(("timeout", NSNumber(value: 300)))
        for (key, value) in mutations {
            var planted = base
            planted[key] = value
            planted["default-prompt"] = prompt
            if DeepCleanAuthorization.isExpected(planted) {
                return "seed=auth key=\(key) planted definition was accepted events=[\(key)]"
            }
        }
        if !DeepCleanAuthorization.isExpected(base) {
            return "seed=auth the definition this process writes was rejected"
        }
        return nil
    }

    static func dumpSequences() -> String? {
        var rng = SplitMix(state: 0xD0A4_0001)
        let caller = 501
        for index in 0..<iterations() {
            var lines = ["preamble \(index)"]
            var keepTokens: [String] = []
            var dropTokens: [String] = []
            let uids = [caller, 0, -2, 502, Int.random(in: 1...400, using: &rng)]
            for uid in uids {
                let token = "token-\(uid)-\(index)-\(Int.random(in: 0...999, using: &rng))"
                lines.append("Records for UID \(uid):")
                lines.append("    \(token)")
                if uid == caller || BackgroundTaskDump.sharedUIDs.contains(uid) {
                    keepTokens.append(token)
                } else {
                    dropTokens.append(token)
                }
            }
            let filtered = BackgroundTaskDump.filter(lines.joined(separator: "\n"), uid: caller)
            for token in dropTokens where filtered.contains(token) {
                let shrunk = dropTokens.filter { filtered.contains($0) }
                return "seed=\(index) leaked \(token) shrunk=[\(shrunk.joined(separator: ", "))]"
            }
            for token in keepTokens where !filtered.contains(token) {
                return "seed=\(index) dropped own record \(token)"
            }
        }
        return nil
    }

    static func jobSequences() throws -> String? {
        let root = FileManager.default.temporaryDirectory.appending(path: "engine-jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var rng = SplitMix(state: 0x10B5_0001)
        for index in 0..<iterations() {
            let label = "dev.example.job\(Int.random(in: 0...50, using: &rng))"
            let url = root.appending(path: "\(label).plist")
            try write(label: label, to: url)
            let got = try SystemJobControl.validate(
                plistPath: url.path, kind: .agent, directory: root.path, requireRootOwner: false)
            if got != label { return "seed=\(index) label \(got) != \(label)" }

            let apple = root.appending(path: "apple-\(index).plist")
            try write(label: "com.apple.internal\(index)", to: apple)
            do {
                _ = try SystemJobControl.validate(plistPath: apple.path, kind: .agent, directory: root.path, requireRootOwner: false)
                return "seed=\(index) protected label was accepted"
            } catch SystemJobControl.ValidationError.protectedLabel { } catch {
                return "seed=\(index) protected label failed as \(error)"
            }

            let link = root.appending(path: "link-\(index).plist")
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            do {
                _ = try SystemJobControl.validate(plistPath: link.path, kind: .agent, directory: root.path, requireRootOwner: false)
                return "seed=\(index) symlink plist was accepted"
            } catch SystemJobControl.ValidationError.notRegularFile { } catch {
                return "seed=\(index) symlink failed as \(error)"
            }

            let escape = root.deletingLastPathComponent().appending(path: url.lastPathComponent).path
            do {
                _ = try SystemJobControl.validate(plistPath: escape, kind: .agent, directory: root.path, requireRootOwner: false)
                return "seed=\(index) path outside the directory was accepted events=[\(escape)]"
            } catch SystemJobControl.ValidationError.notInDirectory { } catch {
                return "seed=\(index) escaping path failed as \(error)"
            }
        }
        return nil
    }

    static func write(label: String, to url: URL) throws {
        let object: [String: Any] = ["Label": label]
        let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        try data.write(to: url)
    }
}
