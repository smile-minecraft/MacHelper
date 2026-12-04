import Foundation
import Testing
@testable import CleanEngine

/// Records the `autoUpdate` flag passed to each brew invocation. Nothing is executed.
private final class ReportPerfBrewRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(arguments: [String], autoUpdate: Bool)] = []

    var runner: HomebrewUpdates.HomebrewCommandRunner {
        HomebrewUpdates.HomebrewCommandRunner { [self] _, args, _, autoUpdate in
            self.lock.lock()
            self.calls.append((args, autoUpdate))
            self.lock.unlock()
            if args.first == "--repository" {
                return .init(status: 0, stdout: "/tmp/report-perf-repo\n", stderr: "", signal: nil, timedOut: nil)
            }
            if args.first == "update" {
                return .init(status: 0, stdout: "", stderr: "", signal: nil, timedOut: nil)
            }
            return .init(status: 1, stdout: "", stderr: "stopped", signal: nil, timedOut: nil)
        }
    }

    func snapshot() -> [(arguments: [String], autoUpdate: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

@Suite struct ReportPerfHomebrewCatalogTests {
    @Test func plainListDoesNotAutoUpdateAndRefreshDoes() {
        let plain = ReportPerfBrewRecorder()
        let listed = HomebrewUpdates.outdated(greedy: false, refresh: false,
                                              excludingAppBundleNames: [], excludingTokens: [],
                                              dependency: .installed("/fake/report-perf/brew"),
                                              runner: plain.runner)
        if case .success = listed {
            Issue.record("a failing brew must not look like an empty catalog")
        }
        let plainCalls = plain.snapshot()
        #expect(plainCalls.contains { $0.arguments.first == "update" } == false)
        let outdated = plainCalls.filter { $0.arguments.first == "outdated" }
        #expect(outdated.count == 1)
        #expect(outdated.allSatisfy { $0.autoUpdate == false })

        let refreshed = ReportPerfBrewRecorder()
        _ = HomebrewUpdates.outdated(greedy: true, refresh: true,
                                     excludingAppBundleNames: [], excludingTokens: [],
                                     dependency: .installed("/fake/report-perf/brew"),
                                     runner: refreshed.runner)
        let refreshCalls = refreshed.snapshot()
        #expect(refreshCalls.first?.arguments.first == "update")
        #expect(refreshCalls.first?.autoUpdate == true)
        let after = refreshCalls.filter { $0.arguments.first == "outdated" }
        #expect(after.count == 1)
        #expect(after.allSatisfy { $0.autoUpdate == false })
    }

    @Test func customRepositoryIsAskedOnce() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "report-perf-brew-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let brew = root.appending(path: "brew")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)

        let recorder = ReportPerfBrewRecorder()
        let first = HomebrewUpdates.repositoryPath(for: brew.path, environment: [:], runner: recorder.runner)
        let second = HomebrewUpdates.repositoryPath(for: brew.path, environment: [:], runner: recorder.runner)
        #expect(first?.path == "/tmp/report-perf-repo")
        #expect(second == first)
        #expect(recorder.snapshot().filter { $0.arguments == ["--repository"] }.count == 1)
    }
}
