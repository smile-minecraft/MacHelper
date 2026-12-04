import Foundation
import Testing
@testable import CleanEngine

/// Regression tests for the per-scan git lookups used by `ArtifactScanner`.
///
/// `ProjectGitIndex.hasRepository` used to memoise every *intermediate* verdict of its upward walk,
/// so the first project visited inside a monorepo cached "no repository" for each directory on the
/// way up. Sibling projects then resolved through that poisoned entry and their committed `vendor/`
/// folders were offered for cleaning.
@Suite struct ProjectGitIndexCacheTests {
    @Test func siblingProjectsInOneRepositoryKeepTrackedArtifacts() throws {
        let t = try TempDir()
        // Two composer projects side by side inside one repository. The scan visits `a` first,
        // which is what used to poison the cache entry for `packages` before `b` was looked at.
        try t.file("packages/a/composer.json", bytes: 1)
        try t.file("packages/a/vendor/x.js", bytes: 40_000)
        try t.file("packages/b/composer.json", bytes: 1)
        try t.file("packages/b/vendor/y.js", bytes: 40_000)
        try t.setAge("packages/a/vendor", days: 30)
        try t.setAge("packages/b/vendor", days: 30)
        try git(["init", "-q"], at: t.path)
        try git(["add", "-A"], at: t.path)
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"], at: t.path)

        let detector = ArtifactDetector(id: "test", title: "Test", markers: ["composer.json"], artifacts: ["vendor"])
        // The temp dir lives under /private (a protected system path), so use a fixture-scoped policy.
        let safety = PathSafety(protectedPaths: ["/System"], whitelist: [], allowedRoots: [t.path], minimumDepth: 1)
        let result = ArtifactScanner(detectors: [detector]).scan(roots: [t.path], safety: safety)

        let skipped = Dictionary(result.skipped.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
        #expect(skipped[t.path + "/packages/a/vendor"] == "contains git-tracked files")
        #expect(skipped[t.path + "/packages/b/vendor"] == "contains git-tracked files")
        #expect(result.artifacts.isEmpty, "committed vendor folders are never offered for cleaning")
    }
}

@Suite struct PathSafetyNormalizeTests {
    /// The literal fast path in `normalize` must agree with the full URL standardisation for paths
    /// that end in a trailing `.` or `..` component.
    @Test func trailingDotComponentsMatchFullStandardization() {
        let cases = ["/a/b/.", "/a/b/..", "/a/./b/..", "/a/b/c/../..", "/a/b/./"]
        let expected = ["/a/b", "/a", "/a", "/a", "/a/b"]
        for (path, want) in zip(cases, expected) {
            #expect(PathSafety.normalize(path) == want, "\(path)")
            #expect(PathSafety.normalize(path) == URL(fileURLWithPath: path).standardizedFileURL.path, "\(path)")
        }
    }

    @Test func resolveParentOfRootStaysRoot() {
        #expect(PathSafety.resolveParent("/") == "/")
    }
}

private struct GitFailure: Error {
    let command: String
    let status: Int32
}

private func git(_ arguments: [String], at directory: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", directory] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw GitFailure(command: "git " + arguments.joined(separator: " "), status: process.terminationStatus)
    }
}
