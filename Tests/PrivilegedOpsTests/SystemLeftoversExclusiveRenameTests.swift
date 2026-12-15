import Darwin
import Foundation
import Testing
@testable import PrivilegedOps

/// The Trash move must claim its name atomically (RENAME_EXCL): a same-named item that appears
/// in the Trash between the free-name check and the rename must never be overwritten.
@Suite struct SystemLeftoversExclusiveRenameTests {
    private func tempDir(_ tag: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: tag + "-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath().path
    }

    private func exists(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 }

    @Test func sameNamedTrashItemIsNeverOverwritten() throws {
        let area = try tempDir("excl-area"), trash = try tempDir("excl-trash")
        defer {
            try? FileManager.default.removeItem(atPath: area)
            try? FileManager.default.removeItem(atPath: trash)
        }
        try FileManager.default.createDirectory(atPath: area + "/com.vendor.app", withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: URL(fileURLWithPath: trash + "/com.vendor.app"))

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let result = SystemLeftovers.moveToTrash(area + "/com.vendor.app", trash: trash, owner: nil,
                                                  areas: [SystemLeftovers.Area(area)], now: now)
        #expect(result.error == nil)
        let name = try #require(result.trashedAs)
        #expect(name != "com.vendor.app")
        #expect((try? Data(contentsOf: URL(fileURLWithPath: trash + "/com.vendor.app"))) == Data("precious".utf8),
                "the pre-existing Trash item keeps its bytes")
        #expect(!exists(area + "/com.vendor.app"))
        #expect(exists(trash + "/" + name))
    }

    @Test func racingNameGainedDuringBeforeMoveIsNotClobbered() throws {
        let area = try tempDir("race-area"), trash = try tempDir("race-trash")
        defer {
            try? FileManager.default.removeItem(atPath: area)
            try? FileManager.default.removeItem(atPath: trash)
        }
        try FileManager.default.createDirectory(atPath: area + "/thing", withIntermediateDirectories: true)
        // Another process claims the plain name while our pre-move hook runs (the window a
        // plain renameat would have lost silently).
        let result = SystemLeftovers.moveToTrash(area + "/thing", trash: trash, owner: nil,
                                                  areas: [SystemLeftovers.Area(area)]) { _ in
            try? FileManager.default.createDirectory(atPath: trash + "/thing", withIntermediateDirectories: true)
        }
        #expect(result.error == nil)
        #expect(result.trashedAs != nil && result.trashedAs != "thing")
        #expect(exists(trash + "/thing"), "the racer's item stays")
        let landed = try #require(result.trashedAs)
        #expect(exists(trash + "/" + landed))
        #expect(!exists(area + "/thing"))
    }

    @Test func candidateNamesWalkTheTimestampLadder() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = SystemLeftovers.nextCandidate("Foo.app", after: "Foo.app", now: now)
        #expect(first.hasPrefix("Foo ") && first.hasSuffix(".app") && first != "Foo.app")
        let second = SystemLeftovers.nextCandidate("Foo.app", after: first, now: now)
        #expect(second != first && second.hasSuffix(".app"))
        let plain = SystemLeftovers.nextCandidate("Foo", after: "Foo", now: now)
        #expect(plain.hasPrefix("Foo 2023-") && !plain.hasSuffix("."))
    }

    @Test func bootoutFailureIsReportedInsteadOfSwallowed() throws {
        let area = try tempDir("boot-area"), trash = try tempDir("boot-trash")
        defer {
            try? FileManager.default.removeItem(atPath: area)
            try? FileManager.default.removeItem(atPath: trash)
        }
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: area + "/com.vendor.job.plist"))
        struct BootoutRefused: Error {}
        let result = SystemLeftovers.moveToTrash(area + "/com.vendor.job.plist", trash: trash, owner: nil,
                                                  areas: [SystemLeftovers.Area(area)]) { _ in
            throw BootoutRefused()
        }
        #expect(result.error != nil, "a refused stopJob aborts the move and surfaces in the result")
        #expect(result.trashedAs == nil)
        #expect(exists(area + "/com.vendor.job.plist"), "the plist is left in place")
    }
}
