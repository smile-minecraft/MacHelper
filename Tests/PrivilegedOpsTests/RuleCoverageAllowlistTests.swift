import Darwin
import Foundation
import Testing
@testable import PrivilegedOps

/// What the root Helper may delete is a fixed allowlist, and this suite pins it.
///
/// The cleaning rules were checked item by item against what a dedicated cleanup tool removes. Two
/// of those items need root access — the system diagnostic log database and the power log — and they
/// are deliberately *not* in the allowlist yet: each needs its own review of what macOS still reads
/// from it while running. The tests below make that a fact instead of a comment: the allowlist is
/// exactly the reviewed set, and a request naming either path is refused.
@Suite struct RuleCoverageAllowlistTests {
    /// The reviewed roots, in allowlist order. Adding a target means adding its root here in the
    /// same change, which is what makes a new privileged path a reviewable decision.
    static let reviewedRoots = [
        "/Library/Logs/DiagnosticReports", "/Library/Logs",
        "/Library/Caches", "/private/var/root/Library/Caches", "/private/var/log",
        "/Library/Logs/DiagnosticReports", "/Library/Logs", "/private/var/tmp", "/private/tmp",
        "/Library/Developer/CoreSimulator/Caches",
    ]

    /// Paths that need root and are removed by other tools but not by MacHelper. Every one is either
    /// a system database that running daemons hold open, or user data.
    static let notAllowed = [
        "/private/var/db/diagnostics",
        "/private/var/db/DiagnosticPipeline",
        "/private/var/db/powerlog",
        "/private/var/db/reportmemoryexception",
        "/private/var/db/uuidtext",
        "/Library/Developer/CoreSimulator/Devices",
        "/Library/Developer/Xcode",
        "/private/var/folders",
        "/Users/smile/Library/Caches/zen",
        "/Library/Preferences",
    ]

    @Test func allowlistIsExactlyTheReviewedSet() {
        #expect(SystemCleanup.allTargets.map(\.root) == Self.reviewedRoots)
        // Nothing new slipped in under a root nobody reviewed.
        let reviewed = Set(Self.reviewedRoots)
        for target in SystemCleanup.allTargets {
            #expect(reviewed.contains(target.root), "\(target.id): \(target.root) is a new root")
        }
        // Standard targets run without a password; everything deeper asks for one.
        #expect(SystemCleanup.targets.allSatisfy { !$0.requiresAuthorization })
        #expect(SystemCleanup.deepTargets.allSatisfy { $0.requiresAuthorization })
    }

    @Test func refusedPathsAreOutsideEveryTargetRoot() {
        for path in Self.notAllowed {
            for target in SystemCleanup.allTargets {
                #expect(path != target.root, "\(path) is a target root")
                #expect(!path.hasPrefix(target.root + "/"), "\(path) falls inside \(target.id)")
                #expect(!target.root.hasPrefix(path + "/"), "\(target.id) would delete inside \(path)")
            }
        }
    }

    @Test func requestingThosePathsIsRefused() {
        for path in Self.notAllowed {
            #expect(throws: SystemCleanupError.self, "\(path) must not resolve") {
                try SystemCleanup.resolve([path])
            }
            #expect(throws: SystemCleanupError.self, "\(path) must reject the whole request") {
                try SystemCleanup.run(SystemCleanupRequest(targetIDs: ["system.logs", path], dryRun: true),
                                      now: Date(timeIntervalSince1970: 0), authorize: { _ in })
            }
        }
    }

    @Test func requestCannotNameATargetByPathOrTraversal() {
        // Only ids resolve; a path, a traversal and a case variant all fail.
        for bad in ["/Library/Caches", "/private/var/log", "../deep.tmp", "DEEP.TMP", "deep.tmp ", ""] {
            #expect(throws: SystemCleanupError.self, "\(bad) must not resolve") {
                try SystemCleanup.resolve([bad])
            }
        }
        #expect((try? SystemCleanup.resolve(["deep.tmp"]))?.count == 1)
    }

    /// Nothing a preview reports may be a path the person's data lives in. The deep targets are the
    /// ones that could reach user data through a loose root, so the check runs over their folds too.
    @Test func noTargetRootReachesUserDataOrSystemState() {
        let forbidden = ["/Users", "/System", "/private/var/db", "/Library/Keychains", "/Library/Preferences",
                         "/private/etc", "/Library/Application Support"]
        for target in SystemCleanup.allTargets {
            for path in forbidden {
                #expect(!target.root.hasPrefix(path + "/") && target.root != path,
                        "\(target.id): \(target.root) reaches \(path)")
            }
        }
    }

    /// The leftover areas are the other place the Helper may touch system folders. They are a fixed
    /// list too, and the system databases above are outside it.
    @Test func leftoverAreasDoNotIncludeSystemDatabases() {
        let areas = Set(SystemLeftovers.areas.map(\.dir))
        for path in ["/private/var/db/diagnostics", "/private/var/db/DiagnosticPipeline",
                     "/private/var/db/powerlog", "/private/var/db/reportmemoryexception",
                     "/private/var/db/uuidtext", "/Library/Developer/CoreSimulator/Devices",
                     "/private/var/folders", "/Library/Keychains", "/System/Library"] {
            #expect(!areas.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") },
                    "\(path) overlaps a leftover area")
        }
        for probed in ["/private/var/db/diagnostics/Special", "/private/var/db/powerlog/Library",
                       "/Library/Developer/CoreSimulator/Devices/abc/data", "/Library/Keychains/login.keychain-db",
                       "/private/var/folders/ab/cd/T/x"] {
            #expect(throws: SystemLeftovers.ValidationError.self, "\(probed)") {
                try SystemLeftovers.validate(probed)
            }
        }
    }

    /// Deep-clean cells the Helper actually walks stay bounded: a root without a trailing component,
    /// an age limit of at least a day and a depth limit are what keep a walk from covering a volume.
    @Test func everyTargetIsBounded() {
        for target in SystemCleanup.allTargets {
            #expect(target.root.hasPrefix("/"))
            #expect(!target.root.hasSuffix("/"))
            #expect(!target.root.split(separator: "/").contains(".."))
            #expect((1...6).contains(target.maxDepth), "\(target.id): \(target.maxDepth)")
            #expect(target.minimumAge >= 86_400, "\(target.id) may not delete anything from the last day")
        }
    }
}
